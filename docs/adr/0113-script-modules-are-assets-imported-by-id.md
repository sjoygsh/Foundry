# ADR-0113: Script modules are assets, imported by content ID into the importer's own VM

**Status:** Accepted 2026-12-24, when the owner accepted M49's design (proposed the same day); implemented in M49 (2026-12-25, tag `m49`)
**Date:** 2026-12-24

## Context

A script is one file of at most 256 KiB (`scripting.md` §8). Its third open question asked for several files
and for sharing between packages, "an atomic dependency snapshot and import cycle semantics". ADR-0111 also
makes a panel naturally a file of its own.

`foundry:script` is already an ordinary asset with a content ID, and `scripts/panel.lua` already compiles to
`<namespace>:scripts.panel`.

## Decision

1. **`foundry.import("plants:scripts.shape")` returns what that module returns.** It takes a literal content
   ID, never a path, and works only while a file is being evaluated.
2. **A module runs in the importer's VM,** with the importer's identity, grants, limits and budgets. Two
   packages that import the same module share its text and nothing else.
3. **Each module is evaluated once per side.** A second import returns the same value. A cycle is an error
   that names the whole chain.
4. **A package may import its own modules and those of packages its manifest `requires`.** The namespace of
   the ID is compared with the namespaces of the package and its requirements. An override may still replace
   the module, as it may any asset.
5. **A package's files reload together.** If any imported file changes, the whole package is rebuilt as one
   candidate and swapped in or refused as one (`scripting.md` §12). A refused candidate remembers every file
   it tried, so fixing any of them tries again.
6. **At most 32 modules and 1 MiB of source per package.**

## Consequences

- A Lua library is an ordinary content package, versioned and required like any other.
- A mod can fix another mod's module by overriding it.
- An import that is missing from `requires` fails on the author's machine, not on a player's.
- **Cost:** `mod.Entry` must carry the requirements, which it drops today.
- **Cost:** a library's bug appears once in each package that imports it, each with its own copy.

## Alternatives considered

- **`require` with file names.** Rejected: it would make a path mean something (I2), and shared names would
  collide.
- **A list of modules in the manifest.** Rejected: a second statement of what the code already says, which
  could disagree with it.
- **One shared VM for a library's importers.** Rejected: its globals would become a channel between mods,
  outside both of their budgets.

## Revisit if

- A widely used library makes the copies expensive in memory, with numbers.
- Authors need a module chosen at run time.

## Implementation note — M49 (2026-12-25)

- **An import is written as a string,** since an ID made from one has lost the namespace that is compared.
- **What is watched** includes the files a refused attempt asked for, so mending any of them is enough.
