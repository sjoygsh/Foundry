# Design: M48 — Public API v10: what M27–M47 built, by grant and within limits

**Status:** Accepted 2026-12-22 as written (§17). **Complete 2026-12-23, tag `m48`:** all fifteen steps are done, and `FoundryApi_v10` is frozen.
**Date:** 2026-12-22
**Baseline:** `d8a6078`, tag `m47` (not pushed). M0–M47 are complete.
**Decisions:**
- **Constraining it:**
  - I1, I2, I4, I8 and I9;
  - ADR-0004 and ADR-0026 (one public table; `abi` translates, and the host lends its subsystems);
  - ADR-0059 (3D is retained, and a mod changes only what it created);
  - ADR-0061 and ADR-0062 (background work, and assets in two phases);
  - ADR-0063 (runtime geometry is owned by handle), ADR-0070 (agents are values a game ticks),
    ADR-0071 to ADR-0074 (animation), ADR-0087 to ADR-0090 (input), ADR-0096 to ADR-0098 (game UI)
    and ADR-0099 (strings).
- **Accepted with it:**
  - [ADR-0105](../adr/0105-one-table-with-a-policy-per-mod.md): one table, with a policy per mod:
    grants, limits and holds.
  - [ADR-0106](../adr/0106-a-mods-job-is-bytes-in-and-bytes-out.md): a mod's job is bytes in and
    bytes out, and a tick sees a result only on the tick chosen when it started.
  - [ADR-0107](../adr/0107-mods-draw-2d-in-a-frame-callback.md): mods draw 2D and UI in a frame
    callback, and 3D stays retained.
  - [ADR-0108](../adr/0108-what-a-mod-may-learn-about-its-host.md): a mod may learn which game it is
    in, and nothing about whose machine.
  - [ADR-0109](../adr/0109-abi-sees-anim-nav-and-locale.md): `abi` sees `anim`, `nav` and `locale`.

## 1. Purpose and boundary

For twenty milestones each design has ended its section on the public ABI with "nothing yet; M48
publishes it". This is that milestone. A capability a mod cannot reach through the table does not exist
for mods (`CLAUDE.md` §5), and most of what makes Foundry's 3D worth using is currently in that state.

**The runnable result: `tinker`, a consented C99 mod in sandbox3d.** It sees only `foundry.h`. It builds
its own corner of the room and uses every group this milestone publishes:
- a tinker, an animated figure with a state machine, walks between points on a navigation mesh built
  from the mod's own recipe, steps around the room's own figures, keeps its feet on the ground and looks
  at the player;
- its bench is a mesh the mod computes in a background job, with a texture it paints;
- its lamp casts a shadow, and its forge throws particles and sound from where it stands;
- a panel, laid out in the mod's content and worded from its own string table in English and Polish,
  shows what the mod was granted and has buttons for each granted thing: take the camera, change the
  frame's look, play a stinger, rumble the pad, and rebind its own action;
- a cart on a moving platform carries the player.

**The exit:**
- `tinker` runs on Metal and on Windows/Vulkan, clean under validation;
- **with no grants** it still runs: every granted call answers `FOUNDRY_ERR_REFUSED`, and its panel says so;
- **with limits set below its needs** it still runs: creation answers `FOUNDRY_ERR_LIMIT`, and no other
  mod or the host loses anything;
- its simulation gives the same result, tick for tick, whichever order background work finishes in;
- v1 to v9 are byte-identical to their frozen declarations, and the orbiter, a v9 mod, runs beside it
  unchanged;
- a C99 client outside the repository calls every v10 entry point through the installed header;
- the modding guides describe all of it.

**In,** from the roadmap's row: everything listed there, grouped in §§4–12. §13 maps each item to its
section, so that nothing in the row is lost between here and the close.

**Not in, each with its owner (rule 17):**
- **Lua:** M49, whose binding covers v6 to v10. The script host keeps binding 1 and 2 as they are.
- **The screen that asks the player to grant something:** M50, which brings the mod screen to a 3D sample.
  M48 gives it the manifest's `wants` list and the policy to set. sandbox3d takes its grants from the
  environment, as it takes native consent now.
- **Physics with forces, and joints:** M51 onward. Mods get what `physics3d` does today.
- **Mod-authored shaders:** M71. A mod's material names one of the engine's shading models.
- **A component that draws a model:** M103.
- **HDR environments and other content formats:** a mod ships content exactly as the game does.

**Dropped by the owner:** M45's check of a real headphone unplug mid-music (2026-12-22, "headphones stay
dropped"). It had been held for this milestone. What stands in its place is the null backend's scripted
loss and the `sequencedMix` pin, neither of which is a real device disappearing. `input.md`, `audio.md`
and the roadmap's row say so at the close.

**It is one milestone.** ADR-0060 lets a milestone that proves too large be split, paid for by a merge.
This one is wide, but each group is a translation of code that exists and is tested, and the groups share
the policy, the sweep and the sample. Splitting it would mean two frozen tables and two consumers. If a
step in §15 does not fit a session, the step is split, not the milestone.

## 2. What exists

- **The table.** `foundry.h` (8,247 lines) declares v1 to v9, each a full struct that repeats the one
  before and adds a tail. v9 has 293 calls. `api.zig` builds them, `agreement.zig` and `agreement.c` check
  every offset and signature, and nine Wyhash pins hold the frozen declarations.
- **The sweep.** `sweep.zig` walks the newest table with `inline for`, calling every entry with no host,
  with empty hosts and with garbage. A call with no refusal path, or a type the sweep has no value for,
  does not compile or does not pass. It covers v10's calls as they are added.
- **The host** (`host.zig`) holds optional pointers to lent subsystems and fixed arrays of slots: 256 3D
  bodies, 16 characters, 256 render textures, 64 mods, 64 systems. It is process-wide: `Host.current()`
  returns the one bound host.
- **Who is calling.** `Host.enterCaller` marks the calling mod for init, shutdown, systems and component
  hooks, in a thread-local. `Host.caller()` reads it. v6's calls already use it to refuse one mod changing
  another's instance.
- **Grants today** are host-wide: `mods_write` (M14), workspace roots inside `author_service` (M15) and
  `net_grants` (M16).
- **Result codes** already include `REFUSED` (-8) and `LIMIT` (-7). v10 needs no new one.
- **What is to be published,** all of it tested in its own module:

| Where | What |
| --- | --- |
| `core/tasks.zig`, `Engine.tasks` | the background pool's capability, `Graph`, and `Manual` for tests |
| `render3d/renderer.zig`, `uploads.zig` | runtime meshes, textures and materials; uploads from the pool |
| `render3d/particles.zig` | emitters by handle: create, place, play, stop, clear |
| `render3d/instances.zig` | the retained set, 1,024 instances, each naming a content model |
| `render3d/exposure.zig`, `tone.zig` | the measured luminance, and tones named by content ID |
| `physics3d/world.zig` | `moveBody`, `setPush`, `setScale`, `setUp`, `setSurface`, `shapeSweep`, `contacts`, `addHull`, `addMesh`, `report` |
| `nav/` | `Meshes`, `locate`, search, `Crowd`, area costs, `Report` |
| `scene/animation.zig`, `anim/` | `foundry:animator`, its events, `Machine`, `Stack`, blend spaces, `Feet`, `Aim` |
| `audio/mixer.zig`, `music.zig` | the sample clock, scheduled starts, fades, spatial voices, buses, `Music` |
| `render2d/renderer.zig` | `drawFaceText`, wrapping, distance glyphs |
| `ui/` | `Screen` over a layout, focus and `Nav`, popups, modals, tooltips, editing, motion |
| `input/actions.zig`, `app/input_bindings.zig` | enabling contexts, and saving rebindings |
| `platform` | pointer capture, rumble, audio outputs |
| `locale/strings.zig`, `Engine.setLocale` | lookup, formatting, and the language preference |

- **Three gaps that are engine work, not translation:**
  - `render3d.Instances` can draw a content model only. A mod's runtime mesh and an animated instance
    both need it to hold more (§§5, 8).
  - The code that turns a navigation recipe into sources is written twice, in `samples/sandbox3d/nav.zig`
    and `samples/court/nav.zig` (§7).
  - Nothing calls a mod once a frame (§4.3).

## 3. The policy (`abi`, ADR-0105)

### 3.1 Grants

A host sets `Host.policy`, a function from a mod's content ID to its `Policy`. It is read when the mod is
given its identity. A host that sets none grants nothing.

| Grant | What it allows | Held |
| --- | --- | --- |
| `FOUNDRY_GRANT_CAMERA` | placing the frame's 3D camera | yes |
| `FOUNDRY_GRANT_POINTER` | capturing the pointer | yes |
| `FOUNDRY_GRANT_LOOK` | choosing the frame's environment and tone | yes |
| `FOUNDRY_GRANT_MUSIC` | playing and stopping playlists, stingers and the music's gain | yes |
| `FOUNDRY_GRANT_MIX` | the listener, bus gains and effect settings | yes |
| `FOUNDRY_GRANT_SHADOWS` | lights that cast, within a limit | no |
| `FOUNDRY_GRANT_INPUT_CONTEXTS` | enabling and disabling contexts of other packages | no |
| `FOUNDRY_GRANT_BINDINGS` | changing the player's bindings | no |
| `FOUNDRY_GRANT_RUMBLE` | rumbling a pad | no |
| `FOUNDRY_GRANT_AUDIO_OUTPUTS` | reading output names, and choosing one | no |
| `FOUNDRY_GRANT_LANGUAGE` | changing the language | no |

The numbers are written out in the header and only ever appended to.

**What needs no grant** is anything a mod does to itself. That includes its own instances, sounds, crowds
and panels, and also enabling an input context that its own package declares. A mod has always been able to
declare an action; needing the player's permission to listen to it would make the common case the awkward one.

**Five of them are held** (ADR-0105, decision 5). `mod_hold_acquire(self, grant)` succeeds for one mod at a
time, and `mod_hold_release` gives it back. The host's own camera, look, music and mix are what a frame has
when nobody holds them, so a mod that is refused, faults in init or shuts down leaves nothing behind. The
host can end a hold at any time. The next call that needed it answers `REFUSED`, which is how a mod learns.

### 3.2 Limits

`Policy.limits` bounds what one mod owns at once. Where v6 has a shared bound, the default is
half of it, so one mod cannot take everything. A host raises or lowers any of them.

| Limit | Default | Counted |
| --- | --- | --- |
| instances | 512 | v6's and v10's |
| lights, and casting lights | 4, 2 | casting ones also need the grant (4, not the 8 first written: Step 1) |
| bodies, and characters | 128, 8 | v6's and v10's |
| runtime geometry | 32 MiB | mesh, index and texture bytes at full size |
| runtime meshes, textures, materials | 64, 32, 64 | |
| particles, and emitters | 8,192, 32 | each emitter's declared capacity |
| navigation meshes, crowds, agents | 2, 2, 32 | |
| animated instances | 16 | |
| voices | 16 | the sounds it is playing |
| UI screens | 8 | |
| jobs in flight, and their bytes | 4, 16 MiB | input and output together |

`mod_limits` answers both columns, the limit and the use. What v1 to v9 create counts toward the use but is
bounded only as it always was, since a frozen call may not start refusing what it accepted.

**A limit is not a budget of time.** Nothing here stops a mod from being slow. The profiler names the mod
(§4.3), and the player decides.

### 3.3 The manifest's `wants`

`foundry:mod` gains an optional list, `wants`, of grant names such as `"camera"` and `"rumble"`. It is
read by `mod` and carried in the entry, so a host can show it before any code runs. An unknown name is a
warning and not an error, because a manifest written for a later Foundry should still load. It grants nothing.

### 3.4 What a mod learns (ADR-0108)

- `host_info` fills a `FoundryHostInfo`: the application package's ID and version, Foundry's version, the
  operating system's and renderer's kind, and whether there is a window.
- `mod_granted(self, grant, *out)` and `mod_limits(self, *out)`.
- `render3d_stats` publishes the last frame's counts: instances, draws, triangles, lights, shadow tiles
  granted and dropped, and particles.

## 4. Jobs, frames, the camera and the pointer (`abi`)

### 4.1 Jobs (ADR-0106)

```c
typedef FoundryResult (*FoundryJobFn)(const void *input, uint64_t input_size,
                                      void *output, uint64_t output_size);
```

- `job_start(self, desc, *out)`: the function, its input (copied), the output's size and `after_ticks`.
- `job_poll(job, *status)`: pending, succeeded or failed, with a borrowed view of the output.
- `job_release(job)`: frees the output, or abandons a job that has not finished.

**`after_ticks` is what keeps a tick honest.** Zero means the result is for presentation: `job_poll` from a
system is `REFUSED`. A value N means a system sees it from the start of tick now + N and never earlier,
even if it finished long before. If it is not done by then, `Host.pump` waits. The wait is counted per mod
and logged with the mod's name.

`Host.pump()` is one new thing a host calls, before each fixed step (it takes no tick number: Step 2). The bound host is process-wide, so
the pool thread sets a thread-local that makes `Host.current()` return null. Every call in every version
then answers `UNAVAILABLE` from a job, through the check it already has.

### 4.2 Asynchronous acquisition

`asset_acquire_start(self, id, after_ticks, *out)`, `asset_acquire_poll` and `asset_acquire_release`, over
`asset.Registry.request`. A finished request yields an ordinary `FoundryAsset`, which the caller owns as if
`asset_acquire` had returned it. `asset_acquire` stays synchronous, as `background.md` §6.6 promised.

### 4.3 The frame callback (ADR-0107)

`frame_callback_register(self, ctx, fn)` and `_unregister`. The host calls `Host.frame(view)` once a frame.
Each callback runs inside its own profiler scope, `mod.frame:<package>`, and receives:

```c
typedef struct FoundryFrame {
    FoundryVec2 size;       /* the frame, in the units v1's drawing calls use */
    float delta;            /* seconds since the last frame: for motion, never for simulation */
    float alpha;            /* how far between the last tick and the next */
    uint64_t index;
} FoundryFrame;
```

- **It may** draw sprites and text, describe UI, write its instances' transforms, start and stop its own
  sounds and particles, and poll jobs meant for presentation.
- **It may not** spawn, destroy or write entities, step a crowd, or move a body or a character. Those calls
  answer `REFUSED` there. This is a check on a new state, so no v1 to v9 mod can meet it without asking for
  a frame callback.
- **The UI is already open.** `ui_begin` and `ui_end` are refused inside the callback. The mod's widgets sit
  in an identity scope seeded with its package's ID, so two mods that both name a button "ok" do not collide.
- **Input** answers the frame's view, as it does everywhere outside a system (ADR-0090).

### 4.4 The camera and the pointer

- `render3d_camera_set(self, camera)`, under the camera hold. The host reads the held camera when it builds
  its next `FrameView`. Validation is `render3d`'s own.
- `pointer_capture_set(self, on)`, under the pointer hold. Losing window focus releases the capture and not
  the hold, as it does for the game.

## 5. Making things to see (`render3d`, `abi`)

**Runtime geometry.** Meshes, textures and materials that a mod computes, named by handle and never by
content ID (ADR-0063):
- `runtime_mesh_create`, `_update` and `_destroy`, from a `FoundryMeshDesc` of attribute pointers in
  ADR-0054's slots, an index array and sub-meshes. The bytes are copied on the call and uploaded from the
  pool, so a call costs a copy and not an upload.
- `runtime_texture_create`, `_write` (a region) and `_destroy`.
- `runtime_material_create`, `_set` and `_destroy`: a shading model by content ID, its fields by name, and
  textures by content ID or handle.
- `runtime_upload_state(handle, *out)`: whether the new contents are what draws yet.

A write inside the frame's submission window is refused, as it is for a game. A mod's callbacks all run
outside it, so a mod meets this only if a host calls it from the wrong place.

**`render3d.Instances` grows.** An instance's source becomes a content model or a runtime mesh with its
materials. `render3d_instance_create_mesh` makes the second kind. The submission order stays slot order.

**Moving many at once.** `render3d_instances_set_worlds(self, instances, worlds, count)` validates all of
them, then writes all of them or none. It is ADR-0107's answer to thousands of objects in 3D, with runtime
meshes and particles.

**Particles:** `particles_create` from a `foundry:particle_emitter` ID, then `_set_transform`, `_play`,
`_stop`, `_clear`, `_count` and `_destroy`. The host steps every emitter at its tick, so a mod's are as
deterministic as the game's.

## 6. Lights and the frame's look (`render3d`, `abi`)

- **`render3d_light_create_ex` and `_set_ex`** take a new `FoundryLight3DDesc` with `source_radius` and
  `casts_shadow`. Casting needs the grant and counts against its limit. A caster still competes for atlas
  tiles by distance and coverage like any other (ADR-0080), so a grant does not promise a shadow.
- **Cones are ignored for a light that has none.** A point or directional light with zero cones is accepted,
  the relaxation `public3d.md` §14 set aside. v6's calls keep refusing it, since they are frozen.
- **`render3d_model_lights_create`** makes one owned light for each light a `foundry:model` places, at an
  instance's transform (ADR-0085).
- **`frame_environment_set`** and **`frame_tone_set`**, by content ID, under the look hold. Zero asks for
  the host's own.
- **`frame_exposure`** reads the exposure in force, in EV100. It is presentation, so it is refused in a
  system: a simulation that read the picture would depend on the renderer.

## 7. Bodies, and finding a way (`physics3d`, `nav`, `app`, `abi`)

**Bodies.** v6 made spheres, capsules and boxes. v10 adds:
- **shapes:** `physics3d_body_create_ex`, whose shape may also be a `foundry:collision_hull` or
  `foundry:collision_mesh` by content ID, a hull from at most 64 points, or a triangle mesh from bytes that
  count toward runtime geometry. A body has a scale and a surface;
- **movement:** `physics3d_body_move`, which carries whoever stands on it and pushes whoever is in its way
  (ADR-0075), reporting who was crushed, and `physics3d_body_set_push`;
- **answers:** `physics3d_raycast_ex` and `_shape_cast_ex`, whose hits carry the surface's content ID and
  whether the face is one-sided; `physics3d_shape_sweep`; `physics3d_contacts`; `physics3d_world_up`;
  `physics3d_report`.

A mod still moves only its own bodies. It can read and push the player's character through the controller,
as any platform does. The world's up is read-only.

**Navigation.**
- **`nav_mesh_build(self, recipe, extra, count, after_ticks, *out)`** names a `foundry:nav_mesh` and may add
  boxes of its own. It is a background build, under §4.1's rule. The recipe is gathered by one new piece in
  `app`, `nav_recipe.zig`, which replaces the two samples' copies (ADR-0109).
- **Asking:** `nav_locate`, `nav_path` (into a caller's buffer, with the total), `nav_mesh_state`.
- **Crowds:** `nav_crowd_create` over a mesh, `_destroy`, `_set_mesh`, `_add`, `_remove`, `_set_target`,
  `_clear_target`, `_set_speed`, `_set_area_cost`, `_step`, `_wish`, `_place` and `_report`.

A crowd is the mod's, stepped by the mod in its own system, and it moves the bodies itself. That is
ADR-0070's shape, unchanged. A mod's agents avoid each other, and it can add the host's figures as moving
obstacles with `_add` and `_place`. Two owners' crowds do not see each other, as two crowds in a game do not.

## 8. Animation (`scene`, `render3d`, `abi`)

**The animator is a component, and a mod works on entities.** `foundry:animator` is a value that a world
saves (ADR-0071), so a mod's figure survives a save with no work:
- `animator_add(entity, set, machine)`, `_play`, `_seek`, `_stop` and `_state`;
- `animator_param_get` and `_set`, by name, for the machine's parameters; blend spaces are placed through
  them, as the machine's `axes` say (ADR-0074);
- `animator_events(entity, buffer, capacity, *count)`: the events that fired on this tick, for a system to
  read. Reading is chosen over a callback because an event is already a value the tick reports, and a second
  way into native code would need its own rules;
- `animator_root_motion`, the wish the mod's own movement carries out.

**An animated instance.** `render3d_instance_follow(self, instance, entity)` draws an instance in the pose of
an entity's animator. Evaluating an animator into a palette is written per sample today and becomes one
function in `scene`. Before `submit`, `Host.prepareFrame` evaluates each following instance, interpolated by
the frame's alpha, and gives `render3d.Instances` the palette. `render3d` never learns what an entity is.

**Feet and aims** correct the pose and are never state (ADR-0073). The mod finds the targets with its own
queries, as the design intended: `render3d_instance_foot(instance, leg, point, normal)` and
`render3d_instance_aim(instance, chain, point)`, set at each tick, with a clear for both.

## 9. Sound (`audio`, `abi`)

- **The clock and scheduled starts.** `audio_clock` answers the sample clock and rate.
  `audio_play_ex(self, desc, *out)` takes a `FoundryPlayDesc` with a start time on that clock, an offset into
  the sound, a loop, an envelope, a bus, a priority, and a position with an attenuation record.
- **The voice afterwards:** `audio_voice_set_position`, `_set_occlusion` and `_fade`. A mod may change only
  the voices it started.
- **The mix, under its hold:** `audio_listener_set`, `audio_bus_set_gain` (ramped) and
  `audio_effect_set`, by the bus's content ID and slot.
- **Music, under its hold:** `music_play`, `music_stop`, `music_stinger`, `music_set_gain` and
  `music_current`, over the host's one `audio.Music`.

The clock is refused in a system, since it advances with a device and not with ticks. A sound may be started
from either.

## 10. Words and panels (`render2d`, `ui`, `locale`, `abi`)

**Scalable text.** `render_draw_face_text` and `render_measure_face_text`, taking a `FoundryTextStyle`: a
`foundry:font` by ID, a pixel size, a wrap width, an alignment and a flag for distance glyphs. The locale's
fallback fonts follow the named face, as they do for the game (ADR-0100).

**Strings.** `string_format(domain, key, args, count, buffer, capacity, *length)` formats a message in the
chosen language, with typed arguments. `locale_current` answers its tag, `locale_next` walks the languages
the content offers, and `locale_choose` changes it under the grant. A mod's own tables are content, so its
words need no call to register.

**Screens.** A mod's panel is a `foundry:ui_layout` in its package, run by `ui.Screen` (ADR-0096):
- `ui_screen_open(self, layout, *out)` and `_close`;
- `ui_screen_begin(screen)`, then values by node name: `_text`, `_value`, `_checked`, `_choice`, `_field`,
  `_visible`, `_enabled` and `_count`;
- `ui_screen_run(screen)`, then answers by node name: `_clicked`, `_changed` and `_item`.

Node names and not numbers, because the layout is content that another mod can override, and a name is what
survives that.

**The kernel's later parts,** for a mod that builds its panel in code:
- wrapped, aligned and distance text (`ui_text_ex`);
- the multi-line field (`ui_text_area`), the drop-down, radio and progress widgets that M44 added;
- popups, modals and tooltips, as open, begin and end;
- `ui_focus_set` and `ui_focus_get`, and `ui_animate`, which eases a value by the frame's delta.

**Navigation intents belong to the host.** It already turns a pad into `Nav` for the one UI a frame has, and
a mod's widgets join that focus order. A mod does not feed intents in, or two of them would fight over focus.

## 11. Input that changes something (`input`, `app`, `platform`, `abi`)

- **`input_context_set(self, context, on)`:** free for a context from the mod's own package, granted for others.
- **`input_binding_set(self, action, bindings, count)`** and **`input_binding_clear`:** replace an action's
  bindings whole, as a rebinding does (ADR-0088), and save them to the player's file through
  `Engine.saveBindings`. The same conflicts are refused. A mod's own action also needs the grant, because the
  file is the player's.
- **`input_rumble(self, pad, low, high, milliseconds)`.** The mod's rumble stops when the mod shuts down.
- **`audio_output_count`, `_name` and `_choose`,** under one grant. The engine never logs a name, and the
  guide asks a mod not to.

## 12. The header and the versions

- `FoundryApi_v10` is v9 unchanged, followed by about 140 calls: about 430 in all, frozen at the close. *(152 and 445 as built.)*
  The count is settled by the steps, as M47's was. What is fixed here is the groups, their names and rules.
- `get_api(10)` and the native loader's `offered_api_versions` gain 10. v1 to v9 are untouched.
- **New structs carry their size.** Each `FoundryXDesc` that v10 introduces begins with `uint32_t size`. A
  later version can then add a field without an `_ex` call, which v10 needs wherever an
  older struct cannot grow. A size the table does not know is `INVALID_ARGUMENT`.
- **Names:** `_ex` marks a v10 call that supersedes an older one with the same job. The header says at each
  older call which one to prefer.

## 13. Every item in the roadmap's row

| The row's item | Section |
| --- | --- |
| A granted camera write; pointer capture by grant | §4.4 |
| Per-mod quotas; per-mod tables and policy | §3 |
| Jobs for native mods; asynchronous acquisition (M27) | §4.1, §4.2 |
| Frame-callback drawing | §4.3 |
| `render3d_stats`; what a mod may learn about its host | §3.4 |
| Runtime geometry (M28); particles (M29) | §5 |
| Hull and mesh shapes and contacts; M37's bodies, hits, sweeps, scale and up; M38's hulls and `Report` | §7 |
| The zero-cone relaxation; casting lights and source radius (M40); environments and model lights (M41); tone and exposure (M42) | §6 |
| Music (M30); the mix (M31) | §9 |
| Navigation (M32); paths, crowds, areas and `Report` (M33) | §7 |
| The animator, events and skinned instances (M34); machines (M35); blend spaces, feet and aims (M36) | §8 |
| Scalable text (M43); layouts, navigation, layers, widgets, editing, wrapping, distance text and motion (M44) | §10 |
| Input's writes and audio outputs (M45) | §11 |
| String tables, locales and the language choice (M46) | §10 |
| M45's hardware check | dropped by the owner (§1) |

## 14. Platforms and verification

### 14.1 Platform assessment

- **Nothing here is platform code.** The calls reach subsystems that Metal, Vulkan, Windows and Linux already
  run.
- **Windows/Vulkan is needed.** `tinker` is a DLL there, its job function runs on that system's threads, and
  its shadows, runtime meshes and particles go through Vulkan under validation.
- **Linux is compile-only.** `3d.md` §10.2's triggers are not met: no window, input or Vulkan code changes.
  The header is compiled for it as C99 and C++17.

### 14.2 Tests

- **Every call,** through the sweep and by name: each documented refusal, another mod's handle, a stale
  handle, a NaN, an oversized count, and a missing subsystem.
- **The policy:**
  - each granted call refused without its grant;
  - a hold refused to a second mod, returned on release, on shutdown and on a failed init, and taken back by
    the host;
  - each limit reached, and then creation working again after a release, which proves the uncounting;
  - two mods with different policies in one process.
- **Jobs:**
  - every table version refused on a pool thread;
  - presentation results refused in a system;
  - a tick result invisible one tick early and visible on its tick, with `core.tasks.Manual` finishing work
    in forward and reverse order, and on the real pool;
  - a wait counted, and a shutdown with a job in flight.
- **Frames:** unbalanced clips, containers and scopes unwound; the third unbalanced frame disabling the
  callback; each simulation call refused; two mods naming the same button.
- **Determinism:** `tinker`'s ticks hashed over 1,800, equal across a rerun, both completion orders and the
  pool. Its save loads and re-saves byte for byte.
- **Freezing:** v1 to v9's nine pins hold, and v10's is added at the close.
- **Shared code moved, not changed:** both samples' navigation hashes and the pacer's pose pins stay as they
  are when their copies are replaced.

**A hostile mod:** `hostile3d_mod.c` gains a v10 sibling that does each forbidden thing on purpose: uses
another mod's handles, calls the table from a job, leaves UI open, asks for everything at once and lies about
sizes. The host must keep running and stay correct.

**Guards, each broken once and seen to fail:** the grant check, the uncounting, the job thread's refusal, the
tick rule, the frame callback's refusals and the unwinding.

### 14.3 Runs and budgets

Runs, each with and without validation on Windows: `tinker` with every grant; with none; with limits below its
needs; beside the orbiter and `plinth`; and saved, restarted and loaded.

Budgets, read inside the paced loop at ReleaseSafe:

| What | M5 | A750 |
| --- | --- | --- |
| `tinker`'s system, p95 | 0.30 ms | 0.60 ms |
| `tinker`'s frame callback, p95 | 0.25 ms | 0.50 ms |
| `Host.prepareFrame` and `submit` with one figure, p95 | 0.15 ms | 0.30 ms |

The sample with no mods must not get measurably slower: its frame work stays within its own run-to-run spread.

## 15. Implementation order — 15 bounded steps

Each step ends with a Resolution here, an updated `PROJECT_STATE.md`, the bar and a commit. There is no
automatic chaining. Each step from 1 to 11 adds its calls to v10 with their tests, sweep values, header text
and C agreement, so the table is whole at every commit.

### Step 1 — `abi`, `mod`: the policy and v10's skeleton
§3, §12 and ADR-0109's build grants: v10 as v9 plus the policy calls; grants, limits, holds; counting what v6
creates; `wants`; `host_info` and `render3d_stats`.

**Exit:** two mods in one host have different grants and limits, and every refusal and release in §14.2's
policy list passes.

### Step 2 — `abi`: jobs and asynchronous acquisition
§4.1 and §4.2, `Host.pump`, and the thread guard over all ten versions.

**Exit:** a tick sees a result on exactly its chosen tick, in every completion order.

### Step 3 — `abi`: the frame callback, the camera and the pointer
§4.3 and §4.4.

**Exit:** a mod draws text and a button in a host that has no code for it, and cannot change the world from there.

### Step 4 — `render3d`, `abi`: runtime geometry
§5's meshes, textures and materials, the instance's second source, and the batch write.

**Exit:** a mod's computed mesh draws with its painted texture, within its byte limit, pinned by a readback.

### Step 5 — `render3d`, `abi`: particles, lights and the look
The rest of §5, and §6.

**Exit:** a mod's light casts a shadow only with the grant, and its chosen environment ends with its hold.

### Step 6 — `abi`: bodies
§7's shapes, movement and answers.

**Exit:** a mod's platform carries the player's character, and its hits name surfaces.

### Step 7 — `app`, `abi`: navigation
§7's meshes, paths and crowds; `app/nav_recipe.zig`, with both samples moved onto it.

**Exit:** a mod's agents cross a mesh built from its recipe, and both samples' navigation hashes are unchanged.

### Step 8 — `scene`, `render3d`, `abi`: animation
§8: the shared palette, `render3d_instance_follow`, the animator's calls, feet and aims.

**Exit:** a mod's figure walks by its machine, plants its feet and survives a save, and the pacer's pins hold.

### Step 9 — `abi`: sound
§9.

**Exit:** a mod's scheduled sound starts on its exact frame, and music is refused without the hold.

### Step 10 — `abi`: text, strings and UI
§10.

**Exit:** a mod's layout runs in two languages, and its widgets join the host's focus order.

### Step 11 — `abi`: input's writes, rumble and outputs
§11.

**Exit:** a mod's rebinding is in the player's file with the grant, and nothing is written without it.

### Step 12 — the hostile mod, the external client and the guides
§14.2's hostile mod over all of v10. A C99 client outside the repository that calls every v10 entry point
against the installed header. `docs/modding/`: a new `policy.md`; `3d.md`, `input.md` and `native-mods.md`
brought up to date; new guides for UI and strings, sound, and navigation with animation.

**Exit:** the client builds as C99 and C++17 for three targets, and every example in the guides compiles.

### Step 13 — sandbox3d: `tinker`, on Metal
§1's mod, its content, `FOUNDRY_SANDBOX3D_GRANTS` and the runs of §14.3.

**Exit:** §1's Metal runs pass within budget, and the owner has seen it.

### Step 14 — Windows/Vulkan
The same runs on the PC, the bar's Windows suites, `scripts/m48/` in M47's shape, and `tinker`'s save crossing
between the machines.

**Exit:** every run is clean under validation, and the tick hashes equal a second run's on that machine.

### Step 15 — Close M48
Freeze v10. Resolve each discrepancy by a dated note:
- **`public-abi.md`:** v10, and §18's questions 4, 5 and 6 answered;
- **`public3d.md`:** §14's rows, and §15's ninth (ADR-0109);
- **`background.md` §6.6, `agents.md` §6.1, `runtime-geometry.md` §9, `shadows-local.md` §13:** what each
  left to M48;
- **`input.md` and `audio.md`:** the writes, and the headphone check dropped;
- **ADR-0059:** a note that ADR-0107 kept its 3D rule.

Then ADR-0105 to ADR-0109 to implemented and into `CLAUDE.md` §4.1; §4.3's `abi`, `app`, `scene` and
`render3d` entries and "never `anim`"; §9's row; the roadmap; `AGENTS.md`'s runs; the design index and
`PROJECT_STATE.md`. Clean the PC and the Mac's scratch, and tag `m48`. Push when asked.

**Exit:** every document names M48 complete, and nothing names a contract the code does not have.

## 16. What stays open, deliberately

- **Asking the player for a grant:** M50. *(2026-12-25: done in M50 (2026-12-29, tag `m50`): [`second3d.md`](second3d.md) §9, ADR-0114.)*
- **Everything here in Lua:** done in M49 (2026-12-25, [`lua-3d.md`](lua-3d.md)): 265 calls for binding 3, and 100 withheld, each with its reason.
- **A mod's work inside the frame's fork-join pool:** M99, which owns the pools. Its trigger is a mod with a
  measured per-frame load that a background job cannot serve.
- **Unloading a native mod, and reloading its code** (`public-abi.md` §18, question 2): M121, Native
  reload.
- **Immediate 3D:** not planned. ADR-0107's trigger is a need that a runtime mesh, particles and the batch
  write cannot meet.
- **Isolating a native mod in a process:** not planned here. Grants are consent, not containment (ADR-0105).
  *(Corrected at the close: M148's row has it.)*

## 17. Decisions acceptance fixes

Every choice is recommended as written.

| # | Choice | Where |
| --- | --- | --- |
| 1 | M48 stays one milestone, in 15 steps; a step that is too big is split, not the milestone | §1, §15 |
| 2 | One table for everyone, with a policy per mod: eleven grants, limits on what a mod owns, and nothing granted by default | §3, ADR-0105 |
| 3 | The camera, pointer, look, music and mix are held by one mod at a time, and the host's own return when a hold ends | §3.1 |
| 4 | Grants are consent and not security: a native mod is still trusted code | ADR-0105 |
| 5 | A mod enables its own input contexts freely; changing any binding needs a grant, because the file is the player's | §3.1, §11 |
| 6 | A manifest's `wants` list tells a host what to ask about; the screen that asks is M50's | §3.3 |
| 7 | A job gets bytes and no table; a tick sees a result only on the tick chosen at the start, waiting if it must | §4.1, ADR-0106 |
| 8 | Mods draw 2D and UI in a frame callback that cannot change the world; 3D stays retained, with a batch write, runtime meshes and particles for many short-lived objects | §4.3, §5, ADR-0107 |
| 9 | A mod learns the game, the versions and the frame's counts; never device names, paths or the player's language list; output names by grant | §3.4, ADR-0108 |
| 10 | `abi` is granted `anim`, `nav` and `locale`, amending M25's "never `anim`"; recipe gathering moves to `app`, and pose evaluation to `scene` | ADR-0109 |
| 11 | Animation events are read each tick and not delivered by callback | §8 |
| 12 | A mod finds its own foot and aim targets, with its own queries | §8 |
| 13 | A mod's panel is a content layout bound by node name; the host alone feeds navigation intents | §10 |
| 14 | About 140 calls, about 430 in all, frozen at the close; v10's new structs carry their size | §12 |
| 15 | The result is `tinker`, a new C99 mod; the orbiter stays a v9 mod, to prove old mods still run | §1 |
| 16 | The headphone unplug check is dropped, on the owner's word, and the documents say what stands in its place | §1 |
| 17 | The Windows PC is needed for Step 14; Linux is compile-only | §14.1 |

Nothing blocks Step 1 once these are accepted.

## Resolution — Step 1: the policy and v10's skeleton (2026-12-22)

**`FoundryApi_v10` exists,** as v9 unchanged and six calls: `mod_granted`, `mod_limits`,
`mod_hold_acquire`, `mod_hold_release`, `host_info` and `render3d_stats`, 299 in all. `get_api(10)` and
the native loader offer it. It is not frozen: each step appends to it until the close.

**Where things are:**
- **The list of grants is `mod.Grant`,** below `abi`, because a manifest names them and `mod` reads
  manifests. `agreement.zig` holds the header's `FOUNDRY_GRANT_*` to it.
- **`foundry:mod` is version 3,** with `wants`. The resolved entry carries the set, and a name this
  build lacks is one warning from the resolver, only for a package that will load.
- **`Host.policy` is asked once,** in `issueMod`. `Host.client_policy` is the application's own client's.
- **`Engine.hostInfo(application)`** fills what `host_info` answers, and sandbox3d lends it. Foundry's
  version comes from `build.zig.zon`, which says 0.0.0: the preview releases were tagged without setting
  it, and the header says what 0.0.0 means.

**What the design had not settled, or had wrong:**
- **Use is counted, never kept.** ADR-0105 named a cost: every release path must uncount. `Host.used`
  walks the owner's live slots each time instead, so there is no count to leak. It is asked at creation
  and by `mod_limits`, never per frame.
- **The default for lights is 4.** §3.2 said both "half of the shared bound" and 8, and the shared bound
  is 8. The rule was the point, so the number moved.
- **Who asks.** `self` must name the mod whose code is running. A zeroed `FoundryMod` is the application's
  client, accepted only while no mod runs, so a mod cannot borrow the application's policy. **For M49:**
  the script host does not mark its caller today, and binding v10 will need it to. *(Done in M49, 2026-12-25: a script has a policy as a native mod does.)*
- **Acquiring a hold twice succeeds.** Releasing one you do not have is `NOT_FOUND`, which is also what a
  mod sees after the host took it back.
- **Holds end at shutdown as well as at a refused init.** The loader ends them after the callback, or
  where there is none.
- **Every v10 struct begins with `size`,** results too: the caller sets it, and any other is
  `INVALID_ARGUMENT`.

**What is not true yet:** no v10 call creates anything, so nothing answers `LIMIT` for a mod yet.
`Host.hasRoom` is what Steps 2 to 10 ask first, and it is tested against v6's objects. Limits for things
not published yet read 0 used. That includes voices, which v1 can already start: Step 9 gives them owners.

**Found on the way:** `mod.manifest` kept each author's name as a borrow of package bytes that discovery
frees. Nothing outside a test read them. They are copied now.

**Tests:** `engine/tests/abi_policy.zig` (six, also as `zig build abi-v10-test`), and
`fixtures/policy_client.c`, C99 against the header alone, as a real native mod. Twelve guards were broken
one at a time and each was caught: the grant check, the single holder, holds ending on refusal and on
shutdown, the asker, the client, release by the holder, dead bodies, counting by owner, the struct size,
the limit's edge, and held grants only.

**Bar:** in `PROJECT_STATE.md`.

## Resolution — Step 2: jobs and asynchronous acquisition (2026-12-22)

**Six calls,** 305 in all: `job_start`, `job_poll`, `job_release`, `asset_acquire_start`,
`asset_acquire_poll` and `asset_acquire_release`. The state is `abi/work.zig`, the calls
`calls_work.zig`. A host lends `Host.tasks` and `tasks_allocator` and calls `Host.pump` before each fixed
step; sandbox3d does. Without them the job calls answer `UNAVAILABLE`.

**What the design had not settled, or had wrong:**
- **`pump` takes no tick number.** It counts its own calls. Loading a save moves a host's tick either way,
  which would strand a job or make it due at once. "Now + N" is the Nth pump from now.
- **`core.Tasks` gained `finish(done)`.** Its `wait` drains the whole pool, so a late job would have waited
  for every queued asset decode too. `finish` waits for one task, and runs it on the caller if no thread
  has begun it. All three executors have it.
- **A full queue is not an error.** The job stays pending and is offered again at each pump and poll. At its
  tick it runs on the main thread, and that counts as a wait.
- **A released tick job keeps its slot and bytes until its tick.** Freed when its thread finished, thread
  timing would decide whether a system's next `job_start` answers `LIMIT`. Presentation jobs share the same
  limit and do free on arrival, so a mod near its limit can still see the difference.
- **An asset request counts as a job** until it is released.
- **The first successful poll hands over one asset reference;** later polls hand over none. The mod then
  owes `asset_release` and `asset_acquire_release`.
- **The output starts as zeros,** and both buffers are aligned to 16 bytes, so a byte a job forgot to write
  reads the same everywhere.
- **"Every call" is every call that returns a result.** `log_write` and `id_from_string` never asked for a
  host, so they check for a job themselves. `result_name` returns a string and still works.
- **Waits** are logged at 1, 2, 4, 8 and so on, by mod. `Host.waitsOf` has the count.
- **At shutdown** a mod's running jobs finish before its callback, and all it has left is freed after. One
  that never returns blocks there, as ADR-0106 accepts; the log names the mod first.

**One leak of timing this does not close:** `asset_find` and `asset_next`, in v1, can show an asset that
another request has only begun loading. A system that acts on them acts on timing. They are frozen, and
have done this since M27.

**Tests:** `abi/work_tests.zig` starts a job a tick and compares what a system sees on every tick, with
work finishing at once, in order, in reverse, only when due, with no queue at all, and on two real threads.
Asset requests run in the first orders, a missing file included. The sweep makes 304 calls from a pool
thread. `fixtures/job_client.c` does it from C, with a job in flight at shutdown.

**Guards:** twelve were broken. Eleven were caught at once. The twelfth, a released job keeping its slot to
its tick, was missed, because the test had no tick between the finish and the due one. It has now, and
catches it.

**Also:** merging a save into a live world was listed under both M60 and M103. The owner chose M60.

**Bar:** in `PROJECT_STATE.md`.

## Resolution — Step 3: the frame callback, the camera and the pointer (2026-12-22)

**Four calls,** 309 in all: `frame_callback_register`, `frame_callback_unregister`, `render3d_camera_set`
and `pointer_capture_set`. The turn itself is `abi/frame.zig`, the calls `calls_frame.zig`. A host sets
`Host.calls_frames` and calls `Host.frame(view)` with its `render2d` frame and its UI open. Without the flag,
registering answers `UNAVAILABLE`.

**What the design had not settled, or had wrong:**
- **`FoundryFrame` starts with `size`,** as §12 asks of every v10 struct, so §4.3's sketch changed: the frame's
  size is `extent`, and the struct is 32 bytes. Registering takes a `FoundryFrameCallbackDesc`.
- **A mod gets boundary state of its own,** not a mark in the host's: a fresh id stack, container stack and
  scope count. So it cannot close what the host or another mod opened, and what it leaves open is known
  exactly. Its package's seed is an id that `ui_pop_id` cannot reach.
- **Every simulation call is refused by name.** Thirty `world_`, `physics` and storage-registration calls check
  for it first. `world_component_bytes` is one, because it hands out writable memory. `frame_tests.zig` lists every
  `world_` and `physics` call as a change or a read, and **a new one in neither list does not compile.**
- **Theme and style changes are refused too,** with `ui_begin` and `ui_end`. The UI is already open, and a draw
  list has one theme.
- **A selected 2D view is put back,** and does not count as left open: the table has no call to put it back.
- **Turned off is for the mod's life.** Registering again answers `REFUSED`. Only three frames in a row count.
- **Load order is issue order.** Identities are issued in load order and their generations rise, so the order
  does not depend on which slots they landed in, nor on who registered first.
- **`render3d_camera_set` ignores `width` and `height`:** the frame's size is the game's. `Host.heldCamera()` is
  null until the holder places it, so taking the hold alone does not move the view.
- **However a hold ends, its effect ends with it:** released, refused, shut down or unbound, the camera is
  dropped and the pointer let go. A capture the game made itself is left alone.

**Not wired into a sample yet.** No sample calls `Host.frame` or reads `heldCamera()`. sandbox3d describes its UI
before its steps and records its 2D while drawing, so the two are never open together. Step 13 does this for
`tinker`, and must bring them together. Until then a mod in sandbox3d is told `UNAVAILABLE`.

**Tests:** `abi/frame_tests.zig` has the rules, over a test engine. `engine/tests/abi_frame.zig` is the exit: over
a real engine, renderer and UI, `fixtures/frame_client.c` draws a line of text and a button, is clicked once,
and is refused a spawn every frame. The camera's test is in `abi_policy.zig`.

**Guards:** twenty were broken. Eighteen were caught at once. One mutation did not compile and was rewritten,
then caught. One was missed, a callback closing the host's own profiler scope, because the test's host had
none open. It has now, and catches it.

**Bar:** in `PROJECT_STATE.md`.

## Resolution — Step 4: runtime geometry (2026-12-22)

**Fifteen calls,** 324 in all: four each for `runtime_mesh_`, `runtime_texture_` and `runtime_material_`
(create, change, destroy, state), then `render3d_instance_create_mesh`, `render3d_instance_set_material_ex`
and `render3d_instances_set_worlds`. The set behind them is new, `render3d.Geometry`
(`render3d/geometry.zig`), over M28's `Uploads`. A host points `Instances.geometry` at one and calls its `pump`
once a frame before recording. sandbox3d does, with 4 MiB a frame. Without one the calls answer `UNAVAILABLE`.

**What the design had not settled, or had wrong:**
- **No write is refused, inside the submission window or out.** A call checks, copies and returns, and only the
  pump touches the device. Had a call's answer depended on what the pool had finished, a system could have
  acted on thread timing. So a handle is good at once, and only the state calls depend on time.
- **`runtime_upload_state` became three typed calls,** and all three are refused in a system.
- **The newest contents win.** Each mesh or texture has at most one upload in flight and one waiting. Replacing
  the waiting one keeps its place in the queue, so geometry changed every tick still arrives.
- **A texture keeps its pixels in memory.** That lets a region be written while the texture is on its way, and
  into one with mipmaps, whose smaller levels the pool makes again. `Uploads` gained that fill, and
  `asset.mips` the two halves of `generate`.
- **What is used outlives its destroy.** An instance keeps its mesh and materials, a material its textures. What
  was destroyed still counts until its last user goes, or a mod could hold memory its limit does not see.
- **A mesh counts as its largest contents,** because the device's buffers do not shrink.
- **An instance draws whole or not at all.** Until its mesh and every material have arrived it draws nothing,
  counted in `pending_models`.
- **A material is a struct of named fields,** not name and value pairs: the shading models are the engine's, and
  their fields are `foundry:material`'s. The header has a function for the starting values.
- **`render3d_instance_set_material_ex`** was not in the design. Without it a mod's own material could not go on
  a compiled model, which ADR-0063 allows.
- **A mesh past its submesh materials** uses the last one, so an update may add submeshes.

**Not published:** a second UV set, which no shading model reads, and skin weights. A runtime mesh that bends is
its owner's to compute, or a compiled figure, which is Step 8's.

**Tests:** `engine/tests/abi_geometry.zig`. The exit is `fixtures/geometry_client.c`: its quad and painted texture
are read back on Metal, repainted, and read again, and a texture past its limit is refused. The same calls run
against a pool that finishes at once, in reverse, one at a time and not at all: every answer and the final
picture are the same.

**The default build draws no pixels.** `zig build test` uses the null device, so a readback there checks nothing.
The first run of these tests passed that way and failed on Metal, where the expected colours had left out the
tone map. This step's proof is `zig build abi-v10-test -Drhi=metal`, and `AGENTS.md` now says so.

**Guards:** twenty were broken. Fourteen were caught by the first tests, and five once the tests were made
stricter. The twentieth, the pixel count, is checked again below the ABI, so breaking one check changes nothing.

**Bar:** in `PROJECT_STATE.md`.

## Resolution — Step 5: particles, lights and the look (2026-12-22)

**Thirteen calls,** 337 in all: `particles_create`, `_destroy`, `_set_transform`, `_play`, `_stop`, `_clear` and
`_count`; `render3d_light_create_ex`, `render3d_light_set_ex` and `render3d_model_lights_create`;
`frame_environment_set`, `frame_tone_set` and `frame_exposure`. The calls are `abi/calls_effects.zig`, and the held
look is `abi/look.zig`. A host lends its `render3d.Particles` as `Host.render3d_particles`, and calls
`Host.applyLook(&view, dt)` just before it begins the view. sandbox3d does both.

**What the design had not settled, or had wrong:**
- **`particles_create` takes a `stream`,** as `render3d.Particles` does, so that two emitters of one record differ.
- **A frame callback may not change an emitter.** A system may read `particles_count`, so a change made at the
  frame rate would reach the simulation. The six that change one are refused there, and `frame_tests.zig` now
  refuses to compile a new `particles_` call that nobody has classed.
- **An emitter counts as its record's whole capacity,** asked before it is made.
- **The look's calls only check and remember an ID.** The device work is `applyLook`'s, once a frame, outside the
  window. Until a choice is ready what was there before stays, the earlier choice included. One whose faces,
  grade or table do not load gives the game its own back, and the log says why.
- **A held tone brings its record's exposure.** An automatic one starts from the exposure the picture has, so taking
  the look does not flash. A held environment is drawn at intensity 1 and rotation 0, because the host's
  numbers are tuned for its own.
- **`frame_exposure` answers `NOT_FOUND`** when the last frame had no exposure, rather than inventing one.
- **`render3d.Instances` accepts casting lights now.** It refused them, for M25's reason. The rule moved to the
  boundary: v6's frozen calls still refuse one, and v10's ask for the grant.
- **A frame has one directional shadow, and the host's own light comes first.** A mod's second one lights without
  its shadow, where before it would have failed the host's frame. `render3d_stats` counts it among the shadow
  lights dropped.
- **A model's light that casts, in the hands of a mod that may not cast it, is made without its shadow.** The record
  is the model author's, so refusing would have kept the mod from the lamp altogether.
- **A model's lights do not follow the instance.** A mod that moves it destroys them and asks again.

**Tests:** `engine/tests/abi_effects.zig`. The exit is `fixtures/effects_client.c`, loaded once with the grants and
once without: the same lamp darkens the wall behind a quad or does not, and the sky it chose is gone, to the
byte, when it releases the hold. Read back on Metal.

**Guards:** twenty-one were broken, and all are caught. The emitter limit was missed at first, because the particle
limit was always reached before it; the test now reaches each alone. Two mutations did not compile and were
rewritten, then caught.

**Bar:** in `PROJECT_STATE.md`.

## Resolution — Step 6: bodies (2026-12-22)

**Thirteen calls,** 350 in all: `physics3d_body_create_ex`, `_body_get_ex`, `_body_set_scale`, `_body_set_push` and
`_body_move`; `physics3d_character_create_ex` and `_character_move_ex`; `physics3d_raycast_ex`, `_shape_cast_ex`,
`_shape_sweep` and `_contacts`; `physics3d_world_up` and `physics3d_report`. They are `abi/calls_bodies.zig`.
`physics3d` did not change.

**Four calls §7 did not list,** because the step left a hole without them:
- **`physics3d_body_get_ex`.** v6's answers `UNSUPPORTED` for a hull or a mesh, which a mod can now make.
- **`physics3d_body_set_scale`,** M37's scale at run time, which §13's row names.
- **`physics3d_character_create_ex` and `_move_ex`.** M37's character has a push, and its move says what carried
  it, what it pushed and the surface it stands on. v6 can say none of these. §3.2's **character limit was also
  enforced by no call at all**: v6 may not start to refuse, and v10 had no creation.

**What else the design had not settled:**
- **One struct for every hit,** `FoundryHit3DEx`: the ray's, the cast's and the sweep's, with the distance in metres
  and as a fraction. Whether a face is one-sided is read from the mesh, since `physics3d`'s hit does not say.
- **Queries take v6's three shapes.** A hull or mesh as the thing cast would need geometry with no body to own it.
- **Compiled shapes are shared.** Bodies made from one content ID have one copy in the world, two mods' included,
  and it goes with the last. It is a copy, so a hot reload changes only bodies made later, and it does not count
  toward the mod's geometry. The asset is held only while it is copied.
- **An array's mesh counts its positions and indices** until its body goes. A hull does not count: 64 points and
  the body limit bound it already.
- **The byte limit is asked before the array is read,** so a wrong count is refused and not followed.
- **A mesh from an array is two-sided, and has its body's surface.** Per-triangle surfaces and one-sided faces
  are a compiled mesh's.
- **`physics3d_report` is refused in a system.** The game takes its counters when it likes, once a frame for one,
  so a simulation that read them would follow the frame rate.
- **A crushed character is named, and stays its owner's.** What crushing means is the game's or the mod's.

**A bug found in v6:** `physics3d_character_feet` assumed that up is +Y. M37 let a game choose another, and the
answer was then wrong. It now uses the world's up. With +Y it answers what it did.

**Tests:** `abi/body_tests.zig` call by call, with real `.fcol` and `.fhul` files, and `engine/tests/abi_bodies.zig` for
the exit. `fixtures/bodies_client.c` moves and turns its platform for twenty ticks, and the game's own character
ends two metres on and turned with it. Its rays name steel, stone and grass.

**Guards:** twenty-seven were broken, and all are caught. Two mutations did not compile and were rewritten.

**Bar:** in `PROJECT_STATE.md`.

## Resolution — Step 7: navigation (2026-12-23)

**Eighteen calls,** 368 in all: `nav_mesh_build`, `_state` and `_destroy`; `nav_locate` and `nav_path`; and
`nav_crowd_create`, `_destroy`, `_set_mesh`, `_add`, `_remove`, `_set_target`, `_clear_target`, `_set_speed`,
`_set_area_cost`, `_step`, `_wish`, `_place` and `_report`. They are `abi/calls_nav.zig`, over what
`abi/navigation.zig` keeps. `nav_mesh_destroy` is the one §7 did not list: a mod with two meshes at most must be
able to let one go.

**`app.NavRecipe`** reads a recipe, loads its sources and hands `nav` what it builds from. Both samples use it, and
their own copies are gone. **The move changed nothing:** the thirteen hashes of `sandbox3d`'s meshes and crowd and the
court's four, its game included, were taken before and after, and were equal.

**What the design had not settled:**
- **A crowd walks only on a mesh built for a tick.** One built with `after_ticks` 0 arrives when a thread is
  done, so a system may not even ask it a question, as with a job. A frame callback may build, ask and destroy
  that kind, may ask the other kind, and may change no crowd.
- **A mesh a crowd walks on cannot be destroyed.** `nav_crowd_set_mesh` first, then destroy.
- **One let go before its tick counts until that tick,** whether or not a thread has finished. Otherwise what a mod
  has left would tell a simulation how fast a thread was. **Step 2's jobs had half of this hole:** one released and
  still running after its tick went on counting. That is fixed, with a test.
- **Areas are content IDs,** and zero is floor that no volume marks. A mesh numbers its areas itself, so what an
  agent was told is kept by ID and read again against each new mesh. A cost is 1 or more, or 0 to keep out: `nav`'s
  rule, since a search is only right with an estimate that is never too high.
- **A crowd counts as its `max_agents`,** because that is what it allocates.
- **A path's corners say how to go on:** on foot, or by which kind of link, where it lands and how high it arcs.
- **`nav_crowd_wish` answers everything about an agent** in one struct, its state included.
- **Nothing here is saved.** A mod builds again what its restored state needs, as §4.1 has it for jobs.
- **`Host.tasks_allocator` is now used from the pool's threads,** by a build. Both samples' engine allocator already
  was, by their own builds.

**In `nav`:** `Build.prepare`, `begin` and `finish`, so that a build may wait for room in a queue and be finished
where it is needed, and `Crowd.setFilter`.

**A bug found in M33, and fixed in a commit of its own.** Two of the C mod's four people stopped at the corner of its
wall and never went on. `agents.md` has the correction at its end. `sandbox3d`'s pawns had it too: they gave up 118
times in two minutes, and now never. **So `sandbox3d`'s crowd hash did move once,** by that fix and not by
the recipe. The court's four and `sandbox3d`'s twelve mesh hashes are what they were.

**Tests:** `abi/nav_tests.zig` call by call: a mod's system has its meshes on exactly their ticks, and its crowd ends
in the same state, on an immediate executor, a queue run forward, backward, only when due and never with room, and a
real pool. `engine/tests/abi_nav.zig` has the exit: `fixtures/nav_client.c` stands a wall across a yard, and its four
characters change ends through the gap, with the same bits with no thread and with two.

**Guards:** forty-eight were broken, and all are caught, three of them only after a test was added. Four mutations did
not compile and were rewritten. Six were first run against a stale copy of the build cache and were run again.

**Bar:** in `PROJECT_STATE.md`.

## Resolution — Step 8: animation (2026-12-23)

**Fourteen calls,** 382 in all: `animator_add`, `_play`, `_set_speed`, `_seek`, `_state`, `_param_get`, `_param_set`,
`_events` and `_root_motion`; and `render3d_instance_create_ex`, `_follow`, `_foot_probes`, `_feet` and `_aim`. They
are `abi/calls_animation.zig`, over what `abi/animation.zig` keeps.

**`scene.animation.Figure`** is the one way from an animator to a palette: `evaluate`, `correct` (feet, then gazes)
and `present`. The pacer, the strafer and the court's warden use it, and their own copies are gone. **Every pinned hash
is what it was.** The walker and the crowd play a bare `anim.Player` with no animator, and stay as they were.

**Where the calls differ from §8, and why:**
- **`animator_set_speed` in place of `animator_stop`.** A clip has no stopped state; a speed of 0 holds it.
- **`render3d_instance_feet` takes every leg at once,** in place of `render3d_instance_foot` for one, since a pelvis
  drops by the lowest of them. A count of 0 is the clear §8 asked for. For an aim, it is a null point.
- **`render3d_instance_foot_probes` is new.** A mod cannot find the ground without knowing where to look, and only the
  pose knows.
- **`render3d_instance_create_ex` is new.** v6's `render3d_instance_create` refuses a skinned model, and still does.

**What the design had not settled:**
- **The boundary holds the sets and machines,** for as long as an animator in the world names them. A loaded world names
  sets nobody has asked for, so "with no work" needs this. One that does not build is logged once and tried again when
  the content moves.
- **After a load a mod finds its figure again,** through a component of its own, and follows it: every entity is a new
  one. The animator needs nothing.
- **Where a machine decides, a player is not driven by hand:** `_play`, `_set_speed` and `_seek` answer `REFUSED`.
- **A pose is taken once for each finished tick** and corrected then, because feet and aims ease by ticks. A frame shows a
  place between the last two. Following again starts afresh, so a figure put somewhere else does not sweep there.
- **A figure's place is computed and not read from `foundry:world_transform`.** A game propagates before mods' systems
  run, so what a mod moved would be drawn a tick behind its feet.
- **An instance's own world is its place within the entity's,** and all there is for an entity with no transform.
- **A set for another skeleton is refused** by its number of joints. Following counts toward `animated_instances`.
- **Following, feet and aims are presentation,** and a frame callback may call them. The five calls that change an
  animator are refused there.

**The host's side:** lend `Host.rigs` and `Host.animator_events`, call `pump` before advancing the world's animators,
and `prepareFrame(alpha)` before submitting. `sandbox3d` now pumps first, and its pacer looks only at its own events. It
lends neither yet: Step 13 does.

**In `anim`:** `Player.jump`, which puts a clip at a fraction with nothing fired or travelled on the way.
**In `render3d`:** `Instances.createPosed`, `setPose` and `clearPose`. An instance with no pose yet is not drawn.

**Tests:** `engine/tests/abi_animation.zig` has the exit and the refusals. `fixtures/animator_client.c`'s figure stands,
walks two metres by its machine and stops with its foot on a step and its head turned to a point. Saved in mid-stride and
loaded into another session, it ends with the same bits as the one that never stopped.

**Guards:** thirty-nine were broken, and all are caught, two of them only after a test was made stricter. Eight mutations did
not apply or compile and were rewritten.

**Bar:** in `PROJECT_STATE.md`.

## Resolution — Step 9: sound (2026-12-23)

**Sixteen calls,** 398 in all: `audio_clock`, `_sound_info`, `_report`, `_play_ex`, `_voice_state`,
`_voice_set_position`, `_voice_set_occlusion` and `_voice_fade`; under the mix's hold `audio_listener_set`,
`_bus_set_gain` and `_effect_set`; and under the music's `music_play`, `_stop`, `_stinger`, `_set_gain` and `_current`.
They are `abi/calls_sound.zig`.

**What §9 did not list, and why:**
- **`audio_voice_state`** tells a mod whether its sound has begun, on which frame, and by `INVALID_HANDLE` that it ended.
- **`audio_sound_info` and `audio_report`.** `music.md` §8 says a mod could write the sequencer through this table, and
  that needs a sound's length. `mixing.md` §12 left the stealing counters to M48.
- **`audio_effect_set` takes an effect record's ID** and not values, so an effect stays content and is checked as such.

**What the design had not settled:**
- **What a holder sets stands beside what the game sets, never over it.** Gains multiply, so the player's volume and a
  pause's duck still count. The holder's listener, effects and playlist stand in for the game's, whose own calls go on
  being remembered. So a hold can end, by release, by the host or by the mod's going, with nothing for the game to do.
- **The game's music comes back where it was left,** if its record says `resume`, and as what the game last asked for. A
  stinger or a gain alone does not take the playlist. Once the playlist is taken, the game's stingers are not heard.
- **A full command ring loses nothing.** What a hold's end or a refused mod's stop could not send, `update` sends later.
- **A voice belongs to whoever started it,** by v1's `audio_play` too. v1's count toward the limit and are never refused
  for it. A stopped voice counts until the callback has let it go, since its slot is not free before.
- **A bus the game's mix leaves out is the root,** counted in `misrouted`, as a sound record's own is. An ID that is no
  bus is `NOT_FOUND`.
- **Whatever follows the device is refused in a system:** the clock, a voice's state, a sound's length, the report and
  the playlist heard. The header says that no other answer here may decide anything in a system either.

**In `audio`:** `PlayParams.bus` and `.owner`; `Mixer.holdListener`, `holdBusGain`, `holdEffect` and `endHold`; `ownerOf`,
`countOwned` and `stopOwned`; and `Music.holdPlay`, `holdStop`, `holdStinger`, `holdGain`, `endHold` and `heard`.

**Two faults in M30 and M31, found and fixed here:**
- A bus gain the game had set was lost when a reload changed the mix's shape. It is now carried to the new tree.
- A playlist whose resumed start was refused forgot where it had been left. It now keeps the place until it starts.

**The host's side:** lend `Host.music` beside `Host.mixer`. Step 13 does, in `sandbox3d`.

**Tests:** `engine/tests/abi_sound.zig` has the exit and the refusals, on the null backend's stepped device.
`fixtures/sound_client.c` schedules a sound 1,234 frames ahead, in the middle of a buffer; its first sample is on that
frame. Loaded without the grants, the same library is refused the mix and the music and changes neither. M30's and
M31's pinned mixes are what they were.

**Guards:** seventy-eight were broken, and all are caught, five of them only after a test was added or made
stricter. One was a condition that could not matter, and is gone.

**Bar:** in `PROJECT_STATE.md`.

## Resolution — Step 10: text, strings and UI (2026-12-23)

**Forty calls,** 438 in all. `abi/calls_words.zig` has scalable text (two), and strings and languages (four).
`abi/calls_panels.zig` has layouts (`ui_screen_*`, eighteen) and the kernel's later parts (sixteen). What they keep
between calls is `abi/words.zig`.

**What §10 did not list, and why:**
- **`ui_screen_field_text`** reads a field's words, which do not fit in `ui_screen_changed`'s answer.
- **`ui_screen_focus`** puts the focus on a node by name: `ui_focus_set` takes an id, and a layout's nodes have none a mod
  can know.
- **`ui_screen_report`** says what the layout lacked and what it had too little room for, as `ui.Screen` tells a game.
- **`ui_stepper` and `ui_icon_button`** are M44's other two widgets.
- **`ui_popup_end` ends a popup or a modal,** and there is no `ui_modal_end`.

**What the design had not settled:**
- **What a mod gives a screen is copied, and nothing of the mod's is written.** `ui_screen_changed` answers the new value,
  and the mod keeps it or not. `ui.Screen` binds pointers, which a mod's could not safely be.
- **A name the layout lacks is `OK`,** and counted. The layout is content another mod may replace, and a panel must not
  fail for that.
- **A screen is begun once a frame.** Its answers last until the next frame. One begun and not run is left open, as a
  panel is: `ui_end` refuses, and a frame callback's count goes up.
- **Each screen has a seed of its own,** so two on one layout, or a mod's and the game's, are different widgets.
- **Text, strings, languages and layouts are refused in a system.** Two players of one game read different languages, so
  nothing that depends on one may reach a simulation.
- **`locale_choose` takes a language the content has,** or none. The engine also accepts one it lacks, for a preference
  whose mod is switched off; a mod gets `NOT_FOUND`.
- **A font is named and never held by the mod.** The host holds the sixteen used last, and none past a content reload.
- **A popup's id leaves out the region,** unlike a widget's: it is opened by a button in one panel and described from
  another. Pushed ids still count.
- **A mod's tooltip is never the game's widget's.** A frame callback starts with no widget before it.
- **Limits:** eight screens a mod, 1,024 items a repeat, 4,096 values a screen in a frame, sixteen arguments a message.

**In `ui`:** `Screen.valueFor` and `Screen.focus`.

**A gap in M46, closed here:** a theme resolved through the table never had the language's fallback fonts, so a letter its
face lacks was a box. It has them now, and follows a change of language.

**The host's side:** nothing new to lend. `Host.ui_context` and `Host.renderer` do it.

**Tests:** `abi/words_tests.zig` has the rules. `engine/tests/abi_words.zig` has the exit, on a real engine, renderer and
fonts: `fixtures/words_client.c`'s panel is drawn between two buttons of a game that has no code for it, and the focus
goes from the first through the mod's three stops to the last. The player then changes language, and the mod's message,
its plural, its layout and its font all follow, with its values kept.

**Guards:** seventy-eight were broken, and all are caught, three of them only after a test was made stricter: which font is
let go, a theme resolved after the language was chosen, and an item's own words in a repeat.

**Bar:** in `PROJECT_STATE.md`.

## Resolution — Step 11: input's writes, rumble and outputs (2026-12-23)

**Seven calls,** 445 in all, in `abi/calls_controls.zig`: `input_context_set`, `input_binding_set`, `input_binding_clear`,
`input_rumble`, `audio_output_count`, `audio_output_name` and `audio_output_choose`. What mods changed is kept in
`abi/controls.zig`, to put back.

**What the design had not settled:**
- **A context is its first package's.** A mod that overrides the game's context has changed the record, and the context is
  still the game's, so switching it takes the grant. The application's client has no package, and nothing is its own.
- **"The same conflicts are refused" had no rule to point at.** `Map.conflicts` finds them and M45 left the answer to each
  game. Here a source that another action reads at the same time is `ALREADY_EXISTS`, `FoundryBindingChange` names that
  action, and nothing changes. A source the action reads already is not a new conflict, so a mod can add a key to an
  action that shares one.
- **`input_binding_clear` is never refused for a conflict:** the content's own bindings are what the game shipped.
- **A change says what became of it:** saved, in force for this run only, or nothing to change. One that changes nothing
  writes nothing, so a mod that asks every frame does not write a file every frame.
- **An action whose record says `rebindable false` is `REFUSED`,** to set and to clear.
- **What is put back when a mod goes:** contexts, rumble and the output. Each is one thing everybody shares, so the last to
  ask has it, and what comes back is what the *host* had, never an earlier mod's choice. If the host has changed it since,
  the host's word stands. **Bindings stay:** they are the player's file.
- **A rumble is stopped only while it still runs.** One long over may have been followed by the game's.
- **`audio_output_count` also says which output is chosen,** and takes the list its indices are of. Another asker's count
  ends them: a stale index is refused, and never names somebody else's output.
- **A name is held for whoever counted last,** and let go when that mod goes.
- **A choice of output is for this run.** The game's own menu keeps a player's preference; a mod's choice is not one.
- **Bindings and outputs are refused in a system,** since they write a file or tell of this machine. A context or a rumble
  may come from one, where a game's rules are.

**Below `abi`:** `app.Engine.setGamepadRumble` and `audio.Mixer.outputs`, each one line over the platform's.

**The host's side:** nothing new to lend. `Host.input`, `Host.engine` and `Host.mixer` do it.

**Tests:** `engine/tests/abi_controls.zig`, on a real engine over the null backends with a user directory of its own. The
exit is `fixtures/controls_client.c`'s, loaded once with the grants and once without: with them its key is in the player's
file and the next run starts with it; without them there is no file at all.

**Guards:** forty-eight were broken, and all are caught, two of them only after a test was made stricter: a bad number
beside a source that clashes, and an output the player chose between two of the mod's. Two more checks changed nothing
when broken, because what followed them already held, and were taken out.

**Bar:** in `PROJECT_STATE.md`.

## Resolution — Step 12: the hostile mod, the external client and the guides (2026-12-23)

**Nothing in the engine changed** but one comment in `foundry.h`. The hostile mod, the random calls and the external client
found no fault in it. Writing the guides found three faults in the guides already published, below.

**The hostile mod** is `engine/tests/fixtures/hostile_v10_mod.c`, against `engine/tests/whole_host.zig`: a host that
lends every subsystem at once, which no fixture did before. It runs three ways: with every grant, with none, and refusing
its own init. Beside it runs an honest neighbour with one of everything. The proof is the neighbour: its simulation hashes
the same on every tick as when it is alone, its panel is what is left on the screen, and it owns what it owned. Afterwards
nothing of the hostile mod is left, by each of the policy's own counts.

**The sweep** is `abi_hostile_sweep.zig`: three seeds, 10,000 calls each, over the 152 v10 calls in turn, from a system, from a
frame callback and from outside both. Every answer must be one the header documents, a refused call must write nothing,
and no limit is ever passed. **The first version was too weak to mean anything:** about a tenth of its calls got past their first
check, and sixty calls never did. It now starts most descriptions from a valid one with a field spoiled, and over a
quarter are accepted. In one seed the neighbour has all five holds throughout, and none may be taken or used.
Seven calls are never accepted there and are covered by name in their own steps' tests, among them rumble with no pad and
an icon button with no theme.

**The external client** was written outside the repository against the installed header alone, and calls all 152 entry points.
It builds as strict C99 and as C++17 for three targets. It ran in the whole host with every call answering as the header
says, and left nothing behind. Like M25's, it is not kept.

**What the client taught:** a point light needs a unit rotation though it turns nowhere. The header now says so.

**The guides:** `policy.md`, `interface.md` (panels and words), `sound.md` and `figures.md` (navigation with animation) are new.
`3d.md`, `input.md`, `native-mods.md` and `README.md` are up to date with v10. Each new example is a whole mod.

**`scripts/m48/guides.py` is what makes "every example compiles" a check.** It writes out each file a guide names, as a reader
would, compiles every C example in `docs/modding/` as C99 and C++17 for three targets, fragments included, and every package with
the installed `fpack`: 142 checks, and `--host` adds nine that build the macOS libraries. It does not check Lua, or `.fdt` that shows part of a record.

**What it and the runs found in older guides:**
- **`3d.md`'s `beacon` made an entity in `foundry_mod_init`.** A world takes no new component types once it has an entity, so
  the next mod to register one was refused. `beacon` now makes it on its first tick, and both guides give the rule.
- **`authoring.md` reset its cursors with `cursor = FOUNDRY_CURSOR_BEGIN;`,** which is an initialiser and never compiled.
- **`networking.md`'s client used `sprintf`,** and `native-mods.md`'s a compound literal: neither passes both strict builds.

**What ran, and what waits for Step 13:** `scout`, `ripple`, `swap`, `stroller` and `beacon` ran headless in the 3D sandbox as it
is. It does not yet lend rigs, sound or a turn in the frame. So `stroller`'s figure and `scout`'s camera ran in a scratch
copy that did, and `tally` and `chime` in the whole host. `swap`'s rebinding has not run from the guide. Each guide says so in
its verification record, and nobody has seen or heard any of them yet. Step 13 lends the rest, and brings those records up to date.

**Guards:** twenty-four were broken, each caught by the hostile tests alone, but for one. Four were caught only after the tests
were made stricter: two ways of using another mod's hold, a callback turned off and registered again, and widget ids shared
between mods. The one that is not caught changes nothing: the poses of a mod that has gone are also dropped by the next frame.

**Bar:** in `PROJECT_STATE.md`.

## Resolution — Step 13: `tinker` in sandbox3d, on Metal (2026-12-23)

**sandbox3d now lends everything a mod can use:** its rigs and the pacer's events, a mixer and a music sequencer, a UI of
its own for mods, a turn in the frame, and the camera and the look to whoever holds them. It grants nothing unless the
player says so: `FOUNDRY_SANDBOX3D_GRANTS=tinker:content=camera+look` and `FOUNDRY_SANDBOX3D_LIMITS=tinker:content=instances:2`.
A list it cannot read is refused whole.

**`tinker`** is about 1,300 lines of C99 against `foundry.h`, in `samples/sandbox3d/testdata/mods/tinker`. It is §1's list and
nothing more. It names everything it goes without, and counts it on its panel.

**What the design had not settled:**
- **Mods draw in a UI kernel of their own.** The debug overlay is described before a key is read, so that its filter box
  takes a key before the walk does. A mod's turn comes when the frame's 2D is open, which is later. The theme is
  `sandbox3d:ui.theme`. Tab and Enter work a panel while the pointer is captured.
- **`FOUNDRY_SANDBOX3D_OVERLAY=0` switches off all 2D,** so there is no turn to lend, and a mod is told so.
- **A layout cannot fill its own background.** Grey text over the room could not be read, so the theme has a plain image,
  `backing`, that a layout lays behind a panel. A fill on a container would be simpler; it belongs to M122, which looks at
  every screen.
- **The shop stands where nothing else goes.** The room's tour walks the east wall and the north strip, and `plinth`'s own
  proof the strip before the west wall. The bench is on the west wall, the forge on the south one, and the cart runs
  beside the player's start.
- **A mod's navigation recipe cannot know what another mod put down.** `tinker` keeps off the place `plinth` uses with a
  box of its own. A mod that has to know asks `physics3d_overlap`.

**One fault in the engine is fixed.** A refused content package location freed the list of packages before reading it, so
`Engine.init` crashed where it should have answered `ContentUnavailable`. It dates from M3 for a failed copy, and a test
covers it now.

**Two gaps in the guides are closed.** `sound.md` never said to copy its sounds beside the library, and without them `chime`
does not load. `tally`'s big text lay on the sandbox's own status lines. `policy.md` now shows how to grant things here,
and every "Which hosts" paragraph and verification record is up to date. `swap`'s rebinding has now run, with the grant
and without.

**The owner played it, heard it and accepted it** the same day, which was the rest of this step's exit. No pad was there to rumble.

**Determinism** (§14.2): 1,800 ticks hash the same across a rerun, with background work finished oldest first, newest first,
only when waited for, and on two threads. A save loads into a fresh run and re-saves byte for byte. The orbiter's
poses are the same with `tinker` beside it and without, at the default limits and at low ones, and the room's tour keeps its pins.

**Runs on Metal** at ReleaseSafe, in a window: every grant, none, limits below its needs, beside the orbiter and `plinth`, every
button pressed, and saved, restarted and loaded. All ended cleanly.

| What | Worst p95 of seven runs, M5 | Budget |
| --- | --- | --- |
| `tinker`'s system | 0.192 ms | 0.30 ms |
| `tinker`'s frame callback | 0.199 ms | 0.25 ms |
| `Host.prepareFrame` and `submit` with one figure | 0.102 ms | 0.15 ms |

With no mods, frame work was 4.81 and 4.83 ms (median of two runs) against 4.77 and 4.83 ms for Step 12's build, taken in
turn. That is within the run-to-run spread.

**How it was looked at without a screen capture:** a scratch copy of the engine wrote its own frames to files. That is what
found the unreadable panel and a camera that stood among the crates.

**Guards:** seven were broken, and all are caught, two only after a test was made stricter: a tick's result seen as soon as
it was ready, which the replay had not hashed, and a load that left the agent behind.

**Bar:** in `PROJECT_STATE.md`.

## Resolution — Step 14: Windows/Vulkan (2026-12-23)

**The engine needed no change.** `tinker` runs on the Arc A750 as it does on the M5, its library built by `zig cc` as a DLL. One
test was wrong and is fixed.

**A save is the same bytes on both machines, both ways** (10,839 bytes, the same commit's sandbox3d with every grant):
- the Mac's (`e4b55e90…`) re-saves on the PC as the same bytes, with validation and without;
- the PC's (`c6f98b4e…`) re-saves on the Mac as the same bytes.

**Tick hashes equal a second run's.** `tinker`'s 1,800 ticks hash to 3033859931625467587 in two separate processes, each under
all four orders its background work may end in. With all three mods, the tour's four hashes are the same in two processes.

**The test that was wrong.** `abi_hostile`'s honest mod must hash the same beside a hostile one as alone. On Windows at
ReleaseSafe it sometimes did not (two of five runs of one binary). The test hashed the animator component as raw bytes, and an
`extern` struct's padding is not a value. A copy that compared both ways found four padding bytes different in some runs and no
real value in any: figure, particles, body, character and crowd were identical in all 13. It now hashes field by field, as
`scene.animation`'s own tests do. Step 12's bar ran in Debug on the Mac, where it never showed.

**Runs** (ReleaseSafe, a relocated read-only install, windowed, from a scheduled task), each with and without synchronization
validation, all eighteen passing, their validation logs empty of errors, warnings and hazards, and the install unchanged after:
no mods; every grant with every button pressed; no grant, every button refused; limits below its needs; beside the orbiter and
`plinth`; saved; restarted and loaded; the Mac's save; and the level tour with all three mods.

| What | Worst p95 without validation, A750 | Budget |
| --- | --- | --- |
| `tinker`'s system | 0.183 ms | 0.60 ms |
| `tinker`'s frame callback | 0.216 ms | 0.50 ms |
| `Host.prepareFrame` and `submit` with one figure | 0.081 ms | 0.30 ms |

**With no mods the sample is no slower** than M47's: the medians of eight runs each, taking turns to go first, average 1.66 ms
against 1.69 ms. A first try of three runs each, M47's always first, had read 0.13 ms the other way. That was the PC's own variation,
and is why the script now runs eight and alternates.

**`scripts/m48/`** is M47's shape. `install`, `desktop` and `suites` are separate, so the windowed runs need not wait for the suites.
`-Baseline` compares with another commit's install.

**Not covered:** no pad was there to rumble.

**Bar:** in `PROJECT_STATE.md`.

## Resolution — Step 15: the close (2026-12-23)

**`FoundryApi_v10` is frozen:** v9 unchanged plus 152 calls, 445 in all. `agreement.zig` pins its declaration beside v1 to v9.
A wrong pin was put there first and failed the test. What comes next is a v11.

**The row was read against the table before the freeze.** Every item in §13 has its calls. Two things that older designs expected
of M48 were in neither the roadmap's row nor this design, and no version has them:
- **a mod registering an asset loader** (`background.md` §6.1, and `public-abi.md` §8, which said v1 had it): M115's now;
- **a mod's navigation mesh drawn for its author** (`navigation.md` §10, "the view"): M120's now.

They were not added here, because a call added at a close would skip the review, guards and guide that every other call had.

**Dated notes:**
- `public-abi.md`: v10; §18's questions 3 to 6 answered and question 2 left to M121; §8 corrected, since nothing has ever
  called back a mod's asset loader or told it of a reload;
- `public3d.md` §14's rows and §15's ninth; `background.md` §6.6; `agents.md` §6.1 and §12; `navigation.md` §10;
  `runtime-geometry.md` §9; `shadows-local.md` §13;
- `input.md` and `audio.md`: the writes, and the headphone check dropped, saying that no real output has been unplugged;
- ADR-0059, and an implementation note on each of ADR-0105 to ADR-0109;
- §16 here: isolating a native mod is in M148's row, not unplanned.

**Everything else:** ADR-0105 to ADR-0109 are implemented, there and in `CLAUDE.md` §4.1; §4.3's `mod`, `render3d`, `scene`, `app`
and `abi`; §9's row. The roadmap's M48 is complete, and M49, M50, M115, M120 and M122 gain what this milestone left them, each named in
its row. The guides call v10 frozen, and the README, which had stopped at M45, says M48. The PC and the Mac's scratch are clean.

**Bar:** in `PROJECT_STATE.md`.
