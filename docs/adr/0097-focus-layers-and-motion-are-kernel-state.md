# ADR-0097: Focus, layers and motion are kernel state, fed by intents and a given time

**Status:** Accepted 2026-11-19, when the owner asked for M44 Step 1; implemented in M44 (2026-11-20, tag `m44`)
**Date:** 2026-11-19
**Informed by:** ADR-0024, ADR-0041, ADR-0087, ADR-0092, ADR-0013, `docs/design/game-ui.md` §4–§6,
`docs/design/ui.md` §4 and §14, `docs/design/input.md` §15

## Context

ADR-0041 left out keyboard and gamepad navigation, popups, tooltips and an overlay layer, and
`ui.md` §15 left out animation. A game screen needs them all. Today the court keeps its own
focus by hand.

The kernel's two rules fix where each can live:
- it reads no device and no clock;
- it sits at L1 on `core` and `platform`, so it cannot see M45's `input` module (L2), where
  actions live.

Its one-list draw model also paints whatever is described last on top, so nothing can float over
a widget described after it.

## Decision

1. **Three layers, `base`, `popup` and `tooltip`, each with its own command list,** concatenated
   at `end`.
   - **Hot:** it is resolved top layer first, and a pointer inside an open popup belongs to it.
   - **What opens a layer:** popups, modals and tooltips only. A modal blocks hot, focus and
     capture below it.
   - **The walker:** it is unchanged.
2. **Focus is navigation's.**
   - **Registration:** focusable widgets register their rectangle in description order, per
     scope, where a popup or modal opens a scope.
   - **Tab order** is description order.
   - **Directional order** is geometric: the nearest centre within 45° of the direction, scored
     along plus twice across, ties by description order.
   - **Latency:** focus moves at `end`, one frame behind, as `hot` is.
3. **The kernel is told, never asks.** `Input.nav` is eight edges: four directions, next,
   previous, accept and back.
   - **Filled by the host:** `app.uiNav` fills it from actions a game names, and Tab and
     Shift+Tab are read from the snapshot.
   - **Consumed intents:** a slider, stepper or radio group consumes `left`/`right`.
   - **`back`:** it closes the topmost popup before reaching the game.
4. **Double-click is the platform's click count** (SDL's), on `platform.MouseState.clicks`, so
   the OS's setting decides it. The kernel holds no timer.
5. **Motion is stepped by `Input.dt`,** seconds the caller supplies from its frame clock.
   - **Zero:** zero jumps every transition.
   - **The store:** `ui.Motion` holds one eased value per id, swept like widget state.
   - **Stepping rules:** themes give the durations (`foundry:ui_theme` v3), and a closing popup
     is removed at once.
   - **Never simulation:** UI motion never reaches a tick.

## Consequences

- **A pad or keyboard player can use every game screen** with the game writing no focus code,
  and a mod's widgets are navigable too.
- **The kernel stays device-free and clock-free.** Navigation, double-click and time all arrive
  as data, so every rule is unit-tested by filling a struct.
- **Popups can float over anything,** which the single list could not do.
- **Cost:** the kernel's per-frame state grows: a focus list, per-layer hot, open popups and the
  motion store. All of it is swept by id, like existing state.
- **Cost:** with `dt` nonzero, the draw list depends on a time. Tests and scripted runs pass zero
  to stay exact, and a replay is unaffected because no tick reads it.
- **Designed for M146:** the focus list, with each widget's label and kind, is what a screen
  reader will walk.

## Alternatives considered

- **`ui` imports `input`.** It is the most direct route, but it inverts the layering (L1 on L2),
  and a game without an action map could not navigate.
- **Explicit per-widget neighbours** (`up = "volume"`). That is precise but laborious, and a
  mod that adds a row would have to rewire its neighbours. The geometric rule gets columns, rows
  and grids right without it. An explicit override can be an additive layout field if a real
  screen needs one.
- **A kernel double-click timer.** It is simple, but it disagrees with the user's OS setting and
  needs a clock in the kernel.
- **The kernel reads a monotonic clock for motion.** That breaks the rule that made the caret
  reproducible, and ties tests to wall time.
- **Popups as a separate context or draw list the walker draws twice.** Input routing between
  two contexts is the hard part, and one kernel with layers does it in one place.

## Revisit if

- A real screen navigates wrongly under the geometric rule and needs explicit neighbours.
- Three layers are not enough, for example a popup that must sit under tooltips but over
  another popup's tooltip.
- A platform's click count is missing or wrong under SDL, and a timer becomes the only answer.
