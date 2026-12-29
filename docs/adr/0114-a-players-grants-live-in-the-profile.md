# ADR-0114: What a player allows a mod is kept in the profile, per version, and a save never brings it

**Status:** Accepted 2026-12-25, when the owner accepted M50's design (proposed the same day); implemented in M50 (2026-12-29, tag `m50`)
**Date:** 2026-12-25
**Builds on:** [ADR-0040](0040-ordered-profiles-applied-at-next-start.md) and [ADR-0105](0105-one-table-with-a-policy-per-mod.md)

## Context

A manifest says what a mod `wants`, and a host gives each mod a policy. Between the two, a player has to be asked, and
the answer kept. Native consent is already kept in the profile by package and version, though no host uses it yet.
Grants are kept nowhere. M50 also lets a player load a save "with its mods", which makes a profile from a list
written by whoever made that save.

## Decision

1. **`foundry:profile` version 2 keeps grants beside consents.** For a package and a version it lists the names allowed
   and the names refused. An entry means the player was asked.
2. **A new version asks again,** and so does a name in neither list.
3. **The host asks after content is mounted and before any mod's code is opened,** so an answer counts from that start
   and no mod runs before it.
4. **A profile made from a save's packages takes no consent and no grant from the save.** It copies them from the
   player's current profile, only for the same package and version as installed.
5. **None of this is in the public table.** A mod learns its own grants, as v10 has it, and nothing about another's.

## Consequences

- One file says which mods a player uses and what they allowed, and switching profiles switches both.
- A player answers again for each new version. That is the cost of a version being different code.
- The same mod in two profiles is asked about in each, unless one was made as a copy.
- v1 profiles need a migration, the profile store's first.

## Alternatives considered

- **One file of answers for all profiles.** Rejected: a profile for trying risky mods would share its answers with the
  one that is meant to be safe.
- **Keep answers by package, whatever the version.** Rejected: an update could then use a permission given to other code.
- **Take the save's word for it.** Rejected: a save is shared, and anyone can write one.
- **Ask when the mod first uses the thing.** Rejected: the policy is given once, at load, and a question in the middle of
  play invites a careless yes.

## Revisit if

- Players are asked so often that they stop reading.
- A package repository (M123) can vouch for an update, so that asking again adds nothing.

## Implementation note — M50 (2026-12-29)

- **Profiles are version 2,** and a version 1 file is read as having allowed nothing.
- **Players do load a save with its mods.** The new profile starts at the next launch, and asks again for everything.
