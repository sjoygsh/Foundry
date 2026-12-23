# ADR-0107: Mods draw in 2D and UI in a frame callback, and 3D stays retained

**Status:** Accepted 2026-12-22, when the owner accepted M48's design (proposed the same day); implemented in M48 (2026-12-23, tag `m48`)
**Date:** 2026-12-22

## Context

v1 published `render_draw_sprite`, `render_draw_text` and the UI calls. They work only while the host
is recording, and no mod callback is guaranteed to be inside that. A native mod in a real game
therefore has no moment at which it may draw. M7's proof and the room's screen draw because the
application calls them.

ADR-0059 considered a per-frame callback for 3D and rejected it, because it would run untrusted code
between a renderer's `begin` and `prepare`. It left the item to return when "thousands of short-lived
objects a frame" made retained instances a burden. ADR-0060 then scheduled it for M48.

M28 and M29 have changed that case. One runtime mesh can hold thousands of objects that change every
frame, and an emitter thousands of particles. M48 publishes both.

## Decision

1. **A mod may register one frame callback.** The host calls it once per rendered frame, on the main
   thread, at a point it chooses after its own 2D and before its own overlays. Mods are called in load
   order.
2. **Inside it a mod may draw 2D and describe UI.** The host has already begun the frame and the UI.
   A mod adds to them, inside an identity scope seeded by its own content ID.
3. **3D stays retained.** ADR-0059 stands. Short-lived 3D objects are a runtime mesh or particles, and
   many instances move in one call with a batch write.
4. **A frame callback is presentation.** It is given the frame's size, its delta and its interpolation
   alpha. Calls that change the world, bodies, characters, crowds or animators are refused inside it.
5. **What a callback leaves open is closed for it.** Its clips, containers and identity scopes are
   unwound to where they were. A callback that left any open three frames in a row is disabled, with
   one log line saying so.

## Consequences

- v1's drawing calls gain a place where they are always legal, without changing.
- UI, layouts and scalable text become usable by a mod in a game that never heard of it.
- A mod's simulation cannot come to depend on frame rate through this callback, because the calls that
  would let it are refused.
- No mod code runs between a 3D renderer's `begin` and `prepare`.
- **Cost:** native code now runs in every frame's main thread, so a slow mod costs frame time. The host
  measures each callback and the profiler names the mod.
- **Cost:** a host has to call the hook. One that does not gets no mod UI, and registering answers
  `FOUNDRY_ERR_UNAVAILABLE` so that the mod knows.

## Alternatives considered

- **Immediate 3D in the callback too.** Rejected again for ADR-0059's reason. The need that would have
  justified it is met by runtime meshes, particles and the batch write.
- **A recorded 2D list a mod writes from its system.** Rejected: UI needs the frame's input and must
  answer in the same frame, and a list built at tick rate would stutter.
- **A window or layer of the mod's own.** Rejected: the host decides where a mod may draw, and a layer
  is what the host's choice of moment already gives.

## Revisit if

- A mod shows a 3D need that a runtime mesh, particles and the batch write cannot meet, with its numbers.
- Two mods' UI collide often enough that load order is not an answer.
- M99 moves drawing off the main thread.

## Implementation note — M48 (2026-12-23)

Built as decided. A host may give mods a UI kernel of their own, as sandbox3d does, because a game may have to
describe its own UI before it reads a key, earlier than its 2D is open. The batch write is
`render3d_instances_set_worlds`.
