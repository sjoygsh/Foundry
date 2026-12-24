# ADR-0112: What a script makes is rebuilt by `setup`, and never saved

**Status:** Accepted 2026-12-24, when the owner accepted M49's design (proposed the same day); implemented in M49 (2026-12-25, tag `m49`)
**Date:** 2026-12-24

## Context

Until now the only thing a script could own was an entity. Entities are in the world, so they survive a
reload and a save. Binding v10 lets a script own instances, lights, meshes, bodies, crowds, voices, screens
and holds. These are runtime handles. They outlive the VM that asked for them, mean nothing in a save, and
stay behind if the script stops: a faulted script could keep the camera for good.

The table has no call that releases everything a mod owns, and v10 is frozen. `tinker`, in C, notices a load
by comparing its memory, which is not something to teach.

## Decision

1. **The package's slot keeps a ledger of what the script made,** kind and handle, beside its ledger of
   entities. It is filled by the calls themselves (ADR-0110).
2. **An optional `setup(state, own)` makes those things from the state.** It runs inside the first tick after
   the script starts, is reloaded or is given a loaded save, before that tick's `update`.
3. **Before it runs, everything in the ledger is destroyed** and `own` is empty. So there is one path from
   a state to the things that show it, and it is used every time.
4. **`own` holds the handles.** A handle in `state` is an error when the state is checked, as it is today.
5. **A script that stops keeps its entities and nothing else.** Its instances, sounds, panels and holds go.
6. **All of it is done inside the package's own system or frame callback.** There the host knows who is
   calling, so a script has a policy exactly as a native mod does, and nothing new is needed in the table.

## Consequences

- Reload and load work for a script that has a correct `setup`, with no code about either.
- A fault cannot leave the camera held, the pointer captured or a sound playing.
- No handle crosses between VMs or into a save.
- **Cost:** a reload restarts what was running. A sound begins again and a crowd is placed again.
- **Cost:** `init` cannot make anything, since it runs before the package has a tick. Authors must learn
  which of the two is which.

## Alternatives considered

- **Carry handles across a reload.** Rejected: a save still needs a way to rebuild, so there would be two
  paths, and the rarely used one would be wrong.
- **Let the host mark the script manager as the caller at any time.** Rejected: it would let a script create
  things while it is being prepared, when a failure must leave no trace.
- **A "release all mine" call in a v11.** Rejected: the ledger does it with calls that exist, and it also has
  to know which things may be released only in a tick and which only in a frame.

## Revisit if

- Rebuilding on reload is slow enough to spoil the editing loop for a real script.
- A native mod needs the same service, which would justify a call in the table.

## Implementation note — M49 (2026-12-25)

- **What a script made ends in its own next turns,** in up to two parts, because the host lets some things end only in a tick and some only in a frame.
- **The ledger holds what has no handle too:** a context switched, a pad set rumbling.
- **What the player chose stays:** a rebinding, the language and the audio output are theirs.
