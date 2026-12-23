# ADR-0106: A mod's job is bytes in and bytes out, and a tick sees it only when it said it would

**Status:** Accepted 2026-12-22, when the owner accepted M48's design (proposed the same day); implemented in M48 (2026-12-23, tag `m48`)
**Date:** 2026-12-22

## Context

`public-abi.md` §18's sixth question left threading open: everything at the boundary is
single-threaded. M27 built background work and left mods out of it, giving M48 "jobs for native
mods" and asynchronous acquisition.

Two rules constrain the answer:
- ADR-0061's fifth decision says a background node touches no engine state, the ABI included. The
  bound host is process-wide, so a mod's thread that called the table would reach it unlocked.
- ADR-0061's fourth says arrival is presentation. A mod's system runs inside the simulation, and
  polling a job from it would make a tick depend on how fast the machine is.

The second is a real trap for mods. A game can route readiness through recorded input, but a mod has
no recorder, and "poll it in your update" is the first thing an author will write.

## Decision

1. **A job is a C function over bytes.** The mod gives a function, input bytes that the host copies,
   and the size of the output it wants. The function runs once on the background pool with those two
   buffers and nothing else. It returns a result code.
2. **Inside a job every table call is refused.** The boundary marks the thread, and every version's
   calls answer `FOUNDRY_ERR_UNAVAILABLE` there, v1 to v9 included.
3. **A mod says when a result may be seen, as it starts the job:**
   - **For presentation,** which is the default. It can be polled from a frame callback, and polling
     it from a system is refused.
   - **For a tick,** a number of ticks ahead. The result becomes visible at the start of exactly
     that tick. If it is not finished by then, the host waits for it, and counts and logs the wait.
4. **Asynchronous asset acquisition and navigation builds follow the same rule.**
5. **Jobs are owned and bounded.** Bytes and jobs in flight count against the mod's limits. A mod's
   jobs are finished before its shutdown runs, so no job outlives the code it calls.
6. **The synchronous calls are unchanged.** `asset_acquire` still returns a complete asset.

## Consequences

- A mod's simulation gives the same result on a fast machine and a slow one, with no recording,
  because the tick that sees a result is chosen in advance.
- A job cannot race the engine through the table, and the check is one place rather than one per call.
- **Cost:** a tick that asks too soon stalls the frame. The stall is visible in the log and belongs to
  the mod that asked.
- **Cost:** input is copied, so a job over many megabytes pays for a copy and counts against its limit.
- **Cost:** a native function that never returns cannot be stopped. It occupies a pool thread and
  blocks shutdown. The host logs which mod owns it. A native mod can already hang the main thread, so
  this adds no new power.

## Alternatives considered

- **A thread-safe subset of the table.** Rejected: every subsystem behind it would need a lock or an
  argument for why it does not, and v1 to v9 would need the same audit.
- **Publishing `core.Jobs`, the frame's fork-join pool.** Rejected: a mod's 30 ms chunk would delay
  the frame that pool exists to protect.
- **Recording arrivals so a replay can repeat them.** Rejected: it makes one run repeatable, but two
  machines still play differently, and every host would have to keep the record.
- **Refusing results to systems altogether.** Rejected: a mod that builds a path mesh or a level for
  its simulation would have to do it on the main thread, which is the stall this exists to avoid.

## Revisit if

- A mod needs work each frame in parallel, not in the background, with a measurement that says so.
- The waits for tick results are common in real mods, which would mean the number of ticks is the
  wrong thing to ask an author for.
- M99 changes the pools.

## Implementation note — M48 (2026-12-23)

Built as decided. `tinker`'s 1,800 ticks hash the same whenever its background work ends, oldest first,
newest first, only when waited for, or on a real pool, on Metal's Mac and on Windows.
