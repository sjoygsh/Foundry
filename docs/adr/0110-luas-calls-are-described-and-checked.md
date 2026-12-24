# ADR-0110: Lua's calls are described in one table, checked against the header

**Status:** Accepted 2026-12-24, when the owner accepted M49's design (proposed the same day); implemented in M49 (2026-12-25, tag `m49`)
**Date:** 2026-12-24

## Context

Bindings 1 and 2 publish 41 functions, each written by hand in `binding.c`: 1,810 lines for a tenth of the
table. M49 has to bind most of the rest of v10's 445 calls. By hand that is thousands of lines of C that
all do the same four things: check the arguments, build a plain request, call, and push the answer. Each
would be a new place to forget a check, and nothing would say which calls had been left out.

ADR-0028's rule still holds: no Lua error may jump across a Zig frame.

## Decision

1. **A bound call is a row, not a function.** `calls.zig` in `script` names the entry, what each parameter
   is (a handle of some kind, an ID, a number with its range, a string, a struct, an array, an out value),
   when it may be called, and what it creates or destroys.
2. **The compiler checks each row against `FoundryApi_v10`.** A row whose parameters do not fit the entry's
   type in `foundry.h` does not build.
3. **One C function reads the arguments and pushes the answers.** Between them it calls a Zig thunk that
   takes plain values, never touches Lua and cannot fail except by a result code.
4. **Structs cross as tables with the header's field names,** derived from the header. `size` is filled in.
   A key the struct does not have is an error, so a misspelling is not silently ignored.
5. **Every entry of v10 has a row, or a line saying why a script does not get it.** The build fails if one
   has neither.
6. **A call that does not fit keeps a hand-written wrapper,** and is listed as one. The 41 that exist are
   unchanged, so bindings 1 and 2 behave exactly as they did.

## Consequences

- A check is written once and applies to every call. A test can attack every row by its declared kinds.
- What Lua lacks is a list with reasons, which is rule 17 made mechanical.
- A later table version is bound by adding rows.
- The guide's reference can be checked against the same table.
- **Cost:** a generic reader is harder to follow than one wrapper, and slightly slower per call.
- **Cost:** Lua's shape follows C's. Names like `physics3d_body_create_ex` stay, so that one set of
  documents serves both.

## Alternatives considered

- **Write each by hand.** Rejected: thousands of lines whose only interesting property is that none has a
  mistake.
- **Generate C from the header with a script.** Rejected: a generator in Python would become load-bearing in
  the build (`CLAUDE.md` §4.4), and the header does not say which integer is a count.
- **A friendlier object layer in the engine** (`instance:move(x)`). Rejected here: it is a second vocabulary
  to document and freeze. A package of Lua modules can offer one, now that packages can share modules.

## Revisit if

- The hand-written list grows past a tenth of the bound calls.
- A measured script spends more of its time in the generic reader than in the engine.

## Implementation note — M49 (2026-12-25)

- **The account is 47, 265, 11, 22 and 100.** Three theme calls moved from bound to withheld: a pushed style would outlive its script.
- **The table also writes the hostile tests.** A new row is attacked in every phase without anybody adding it.
- **Only a test finds a wrong width.** A 16-bit field was read as eight bytes until one was tested, and each width now has its own path.
