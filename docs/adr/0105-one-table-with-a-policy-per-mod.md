# ADR-0105: One table, with a policy per mod

**Status:** Accepted 2026-12-22, when the owner accepted M48's design (proposed the same day); implemented in M48 (2026-12-23, tag `m48`)
**Date:** 2026-12-22

## Context

`public-abi.md` §18's fourth question asks whether each mod gets a table of its own, so that a host
can grant one mod more than another. Until now nothing needed it. The host's grants are host-wide:
`mods_write` and `net_grants` apply to every consumer alike.

M48 publishes calls that need a finer answer. A mod may take the camera, capture the pointer,
rewrite the player's bindings, rumble a pad, read the names of audio outputs or change the
language. Each changes what the player experiences or reveals something about them. M48 also
publishes calls that spend a shared budget: runtime mesh bytes, particles, bodies, voices and
background jobs. One mod can starve another of any of them.

The boundary already knows who is calling. Every entry into native code goes through
`Host.enterCaller`, so `Host.caller` names the mod inside its init, systems and other callbacks.

## Decision

1. **There is one table per version, the same for every consumer.** A capability a mod lacks is a
   refusal and never a missing or different entry.
2. **A host gives each mod a policy:** a set of grants and a set of limits, looked up by the mod's
   content ID when the mod is given its identity. A host that says nothing grants nothing and gives
   the default limits.
3. **A grant is one of a fixed, append-only list of `FOUNDRY_GRANT_*` numbers.** A call that needs
   one answers `FOUNDRY_ERR_REFUSED` without it. A mod can ask what it was granted.
4. **A limit counts what a mod owns now**, not what it has ever made. Reaching one answers
   `FOUNDRY_ERR_LIMIT` and changes nothing. A mod can read its limits and its use.
5. **A thing only one consumer can control is held.** The camera, the pointer, the frame's look and
   the music each have at most one holder. A granted mod acquires the hold, and a second is refused
   until it is released. The host can take any hold back, and its own state returns when a hold ends.
6. **A manifest may say what its mod wants,** so a host can show it to the player. Wanting grants
   nothing.
7. **A call with no calling mod is the application's own client,** such as the editor's. It gets a
   policy the host sets separately.
8. **v1 to v9 behave exactly as they did.** Their host-wide grants stay as they are.

## Consequences

- Two mods in one host can have different rights without two tables, two headers or two code paths.
- A refusal a mod can test for replaces a crash or a silent starvation.
- **This is consent, not security.** A native mod shares the process and can read any memory it
  likes. A grant keeps honest mods inside what the player agreed to. It does not contain a hostile
  one, and the guide has to say so.
- **Cost:** every new call that creates something also counts it, and every release path must
  uncount it. A leak in the count would starve a mod that did nothing wrong.
- **Cost:** v1 to v9's creating calls have no per-mod limit of their own. What they create still
  counts toward the mod's use, so that v10's limits are true, but they keep their old shared bounds.

## Alternatives considered

- **A table per mod,** with refused entries replaced by stubs. Rejected: the policy would be frozen
  into pointers a mod has already copied, so a host could never take a grant back. It also puts the
  same information in a second place.
- **Grants as content IDs.** Rejected: they would look open to extension by a mod, and a grant that
  the engine does not know means nothing.
- **Host-wide grants only,** as today. Rejected: a player who trusts one mod with the camera has not
  trusted all of them.
- **Limits without grants.** Rejected: no number of permitted camera writes expresses consent.

## Revisit if

- A host needs to change a mod's grants while it runs, and acquiring a hold again is not enough.
- Script mods need a grant that native mods do not have, or the reverse.
- A native mod can be isolated in a process of its own, which would make a grant enforceable.

## Implementation note — M48 (2026-12-23)

- **Use is counted and never kept.** The first cost above did not arise: `Host.used` walks what the mod owns
  each time it is asked, so no release path can forget to uncount.
- **Five things are held, not four:** the mix is held as well as the music.
- **Casting a shadow is both** a grant, `shadows`, and a limit, because it spends what the host's own lights need.
- **The script host does not mark its caller,** so M49 must make it do so before Lua can have a policy. *(Done in M49,
  2026-12-25: a script is granted, limited and refused as a native mod is.)*
- Process isolation, which would make a grant enforceable, is in M148's row.
