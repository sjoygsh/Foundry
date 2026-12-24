# ADR-0111: A script has a simulation side and a frame side, which share nothing they can both write

**Status:** Accepted 2026-12-24, when the owner accepted M49's design (proposed the same day); implemented in M49 (2026-12-25, tag `m49`)
**Date:** 2026-12-24

## Context

Drawing 2D and UI needs a function called once a frame (ADR-0107). The host already refuses calls that would
change the world from there. In Lua that is not enough. A script's `update` and `frame` would share the
state table, the globals and every top-level local, so one line such as `open = not open` in the frame
would make the simulation depend on the frame rate. A C mod's author is trusted to avoid that. Lua authors
are many more, the mistake looks harmless, and it breaks I9 without any error.

## Decision

1. **The module is evaluated twice in its one VM,** once for each side, each with its own globals and
   library tables. A top-level local on one side is a different variable from the same local on the other.
2. **`init`, `setup`, `update` and `migrate` run on the simulation side; `frame` runs on the frame side.**
3. **The frame reads the simulation through read-only views** of `state` and of `own` (ADR-0112). Writing
   through one is an error that names the key. A random generator read through one is a copy.
4. **The frame keeps what it needs in `view`,** a table of its own that is never saved.
5. **The frame speaks to the simulation by `foundry.send(name, value)`.** The value is copied, bounded and
   plain. The next tick finds it in `step.messages`, in the order sent. It is an input, like a key press.
6. **Each side has its own budget** of instructions and calls.

## Consequences

- A script cannot make its simulation depend on frame rate, except by a message it sends on purpose.
- A panel's button reaches the game by one visible route that a test can drive.
- **Cost:** a script that sets a top-level local in `update` and reads it in `frame` sees the first value.
  The guide says so early, as it already does for locals and reload.
- **Cost:** module data exists twice, and loading takes twice the work. Packages with no `frame` pay neither.
- Library tables become read-only, so a module can no longer change `math` for another.

## Alternatives considered

- **One side, and a rule in the guide.** Rejected: the mistake is easy, silent, and found only when two
  machines disagree.
- **Two VMs.** Rejected: the state would be copied across every tick, and the memory budget would double.
- **Compare the state's hash before and after each frame.** Rejected: it costs a walk each frame, finds the
  mistake after it happened, and does not see locals.

## Revisit if

- Real scripts are repeatedly caught out by the two copies of a local.
- The read-only views cost more than a tenth of a measured frame callback.

## Implementation note — M49 (2026-12-25)

- **A function in the state cannot be reached from `frame`,** since it would run with the simulation's own locals.
- **A frame that leaves a panel or a widget open stops the script** and names the missing call. The host would otherwise have stopped calling its frame for good.
- **Every VM has a heap of Foundry's own,** so that where memory lies decides nothing either.
