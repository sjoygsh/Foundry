# Native mods

**Status:** the native ABI and library lifecycle are implemented in M7, and the newest table is
`FoundryApi_v10` (M48, §12). A native mod is a content package with one optional dynamic library.
It is loaded after the package's content has been merged, asks for the table version it wants, and
can register component types and systems. The example here needs only `FoundryApi_v1`. This is Tier 3: the library is not sandboxed and a faulty mod can crash the host.

This page is an author guide, not a second ABI specification. The installed
[`foundry.h`](../../engine/src/abi/foundry.h) is the contract a C compiler sees; the design
behind it is [`design/public-abi.md`](../design/public-abi.md). The complete example below was
built as C99 against that installed header. It adds content, a component type and a system
whose first update creates and changes an entity.

## Before you start

You need:

* a checkout of Foundry and its pinned Zig 0.16.0 toolchain;
* a C99 compiler. The commands below use the `zig cc` wrapper, so no separate compiler is
  needed; and
* a game host that has opted into native loading. The host discovers and resolves packages,
  builds its engine, binds the subsystems it owns to `abi.Host`, then calls the native loader.
  A content-only host can still load the package's data while skipping its library.

The 2D sandbox is the content-mod reference host. It does not bind a native loader, so
`FOUNDRY_SANDBOX_PACKAGES` alone cannot run the C part of this example. **The 3D sandbox
does, since M25:** `sandbox3d` loads a selected package's library when the player consents to
it for that run, and [`3d.md`](3d.md) is a complete native mod run in it. Use a host that
implements the lifecycle in [`design/public-abi.md` §13](../design/public-abi.md#13-the-mod-lifecycle),
or the host's native-mod option when it provides one. This is a host integration choice, not
a different mod format.

## 1. Make the package

The package can live anywhere outside the Foundry checkout. The following layout keeps the
source and the install directory separate:

```
lanterns/
  package/
    mod.fdt
    content.fdt
  install/
    lanterns.fpk
    lanterns/
      liblanterns.dylib       # macOS; liblanterns.so on Linux; lanterns.dll on Windows
  lanterns.c
```

Create `package/mod.fdt`:

```fdt
foundry:mod lanterns:mod {
    name     "Lanterns"
    version  1
    license  "MIT"
    requires [ { id foundry:core } ]
    abi      { min 1 max 1 }
    native   "lanterns"
}
```

`native` is a base name. Do not write `liblanterns.dylib`, a path, or a dot: the host applies
the platform's decoration and opens the resulting file only from the package's own directory.
The manifest's `abi` range is the API-table version, not the Foundry release number.

Create `package/content.fdt`:

```fdt
# The schema is the serialized/content half of the component type.
@schema lanterns:counter {
    value u32
}

# This record is content that controls the native system below.
@schema lanterns:tuning {
    amount u32
}

lanterns:tuning lanterns:config {
    amount 41
}
```

The schema name and every ID are fully qualified. A component registered by native code still
needs a schema in content; the C descriptor supplies only its in-memory size, alignment and
optional construction hooks. A type registered through this ABI is transient in M7: it has no
serializer, `world_component_type_savable` reports false, and `world_read_component` returns
`FOUNDRY_ERR_UNSUPPORTED` for it.

> **Since M47 (2026-12-22),** a mod can have its component saved: register it with
> `world_register_saved_component` in `FoundryApi_v9`, giving each field's `offsetof`
> (fixed-size fields only) and the converters from its older versions. A package's own storage is `mod_storage_register` and
> `mod_storage_bytes`. `samples/sandbox3d/testdata/mods/orbiter/orbiter.c` does all three; the
> design is [`design/saves.md`](../design/saves.md). A type registered the old way is still
> transient.

## 2. Write the C library

Create `lanterns.c`:

```c
#include "foundry.h"

static const FoundryApi_v1 *api_v1;
static FoundryMod mod_self;
static FoundryComponentType counter_type;
static uint32_t amount;
static FoundryBool ran;

static void update(void *ctx, const FoundryStep *step)
{
    FoundryEntity entity = {0};
    uint32_t initial;
    void *bytes = NULL;
    uint32_t size = 0;

    (void)ctx;
    (void)step;
    if (ran != FOUNDRY_FALSE) return;
    ran = FOUNDRY_TRUE;

    initial = amount;
    if (api_v1->world_create_entity(&entity) != FOUNDRY_OK) return;
    if (api_v1->world_add_component(entity, counter_type, &initial,
                                    (uint32_t)sizeof(initial)) != FOUNDRY_OK) return;
    if (api_v1->world_component_bytes(mod_self, entity, counter_type,
                                       &bytes, &size) != FOUNDRY_OK) return;
    if (bytes != NULL && size == (uint32_t)sizeof(uint32_t)) {
        /* The content says 41; the system's behaviour makes the component 42. */
        *(uint32_t *)bytes += 1;
    }
}

FOUNDRY_EXPORT FoundryResult foundry_mod_init(FoundryGetApi get_api, FoundryMod self)
{
    const FoundryContentId tuning_id = foundry_content_id("lanterns:config", 15);
    const FoundrySchemaId counter_schema = foundry_schema_id("lanterns:counter", 16);
    const FoundryStr amount_name = {(const uint8_t *)"amount", 6};
    const FoundryStr loaded = {(const uint8_t *)"lanterns loaded", 15};
    const FoundryStr counter_name = {(const uint8_t *)"lanterns:counter", 16};
    const FoundryContentId system_id = foundry_content_id("lanterns:advance", 16);
    const FoundryStr system_name = {(const uint8_t *)"lanterns:advance", 16};
    FoundryRecord tuning = {0};
    FoundryComponentDesc component = {{0}, {NULL, 0}, 0, 0, NULL, NULL, NULL};
    FoundrySystemDesc system = {{0}, {NULL, 0}, NULL, NULL};
    uint32_t field = 0;
    uint64_t value = 0;
    FoundryResult result;

    api_v1 = (const FoundryApi_v1 *)get_api(FOUNDRY_API_VERSION_1);
    if (api_v1 == NULL) return FOUNDRY_ERR_UNSUPPORTED;
    mod_self = self;

    result = api_v1->content_find(tuning_id, &tuning);
    if (result != FOUNDRY_OK) return result;
    result = api_v1->record_field_index(tuning, amount_name, &field);
    if (result != FOUNDRY_OK) return result;
    result = api_v1->record_get_u64(tuning, field, &value);
    if (result != FOUNDRY_OK || value > UINT32_MAX) return FOUNDRY_ERR_REFUSED;
    amount = (uint32_t)value;

    component.schema = counter_schema;
    component.name = counter_name;
    component.size = (uint32_t)sizeof(uint32_t);
    component.alignment = 4;
    result = api_v1->world_register_component(self, &component, &counter_type);
    if (result != FOUNDRY_OK) return result;

    system.id = system_id;
    system.name = system_name;
    system.update = update;
    result = api_v1->world_register_system(self, &system);
    if (result != FOUNDRY_OK) return result;

    return api_v1->log_write(self, FOUNDRY_LOG_INFO, loaded);
}

FOUNDRY_EXPORT void foundry_mod_shutdown(FoundryMod self)
{
    (void)self;
    /* M7 keeps the library mapped. Release mod-owned resources here if you add any. */
}
```

The numeric lengths are intentional: `FoundryStr` is a byte span, not a NUL-terminated
string. For a less error-prone call site, use `sizeof("text") - 1` for literals. Every pointer
the API returns is borrowed until the callback returns. Copy a string you need later; do not
free anything returned by the table. No pointer ownership is transferred. The one refcounted
resource a v1 mod must balance is an asset it acquires, with `asset_release`.

The example follows the required lifecycle rules:

1. It asks for the newest table version it understands and refuses cleanly when that version
   is unavailable.
2. It reads its own content record through the record/schema API rather than assuming the
   engine knows the record's Zig layout.
3. It registers its component and system during `foundry_mod_init`, after content is merged.
4. Its system uses the `FoundryStep` tick, never a wall clock, and receives the component's raw
   bytes only because this mod registered that component type.
5. It checks every result it uses. A failed init is diagnosed and no shutdown callback is run.

## 3. Build the package and library

From the Foundry checkout, install the exact header and build the content compiler:

```sh
FOUNDRY_ROOT="/absolute/path/to/Foundry"
cd "$FOUNDRY_ROOT"
zig build
```

The header is now at `zig-out/include/foundry.h`. Compile the package from the external mod
directory; `fpack` reads the package ID and version from `mod.fdt`:

```sh
MOD_ROOT="/absolute/path/to/lanterns"
mkdir -p "$MOD_ROOT/install/lanterns"
cd "$FOUNDRY_ROOT"
zig build fpack -- --out "$MOD_ROOT/install/lanterns.fpk" "$MOD_ROOT/package"
```

Compile the same C source on each supported host. The output name must match the manifest's
base name after the host decoration:

```sh
cd "$MOD_ROOT"

case "$(uname -s)" in
  Darwin)
    zig cc -std=c99 -pedantic -Wall -Wextra -Werror -fPIC -dynamiclib \
      -I"$FOUNDRY_ROOT/zig-out/include" -o install/lanterns/liblanterns.dylib lanterns.c
    ;;
  Linux)
    zig cc -std=c99 -pedantic -Wall -Wextra -Werror -fPIC -shared \
      -I"$FOUNDRY_ROOT/zig-out/include" -o install/lanterns/liblanterns.so lanterns.c
    ;;
  MINGW*|MSYS*|CYGWIN*)
    zig cc -std=c99 -pedantic -Wall -Wextra -Werror -shared \
      -I"$FOUNDRY_ROOT/zig-out/include" -o install/lanterns/lanterns.dll lanterns.c
    ;;
  *)
    echo "unsupported host: $(uname -s)" >&2
    exit 1
    ;;
esac
```

The four strict warning flags are the same flags used to compile Foundry's C ABI fixtures.
The library links against no Foundry library: all calls arrive through the function-pointer
table, which is why a mod only needs the header and remains outside the engine build graph.

Before handing the package to a host, verify the C side independently:

```sh
cd "$MOD_ROOT"
zig cc -std=c99 -pedantic -Wall -Wextra -Werror \
  -I"$FOUNDRY_ROOT/zig-out/include" -c lanterns.c -o /dev/null
```

## 4. Install and load it

The install directory is the host's content directory:

```
install/
  lanterns.fpk
  lanterns/
    liblanterns.dylib   # or liblanterns.so / lanterns.dll
```

The `.fpk` and the same-stem directory are a pair. The loader derives the package root from
`lanterns.fpk`, then opens exactly one decorated library beneath that root. It does not search
`PATH`, accept an absolute path, or accept `../` in the manifest.

A native-capable host performs these operations in this order:

1. discover `install/lanterns.fpk` and read its manifest;
2. resolve `foundry:core` and `lanterns:mod` into a deterministic load order;
3. pass that order to `app.Engine.init`, so the package's records and schemas are live;
4. bind the host's world and any other subsystems to an `abi.Host` and obtain its v1 table;
5. open `install/lanterns/liblanterns.dylib` (or the platform equivalent), resolve
   `foundry_mod_init`, and call it with `get_api` and this mod's `FoundryMod` handle;
6. run frames. The `lanterns:advance` system creates one entity with value 41 and changes it
   to 42 on its first update; and
7. call `foundry_mod_shutdown` once, in reverse native load order, during teardown.

If the host has no world, `world_register_component` and `world_register_system` return
`FOUNDRY_ERR_UNAVAILABLE`; the function pointers are still present. If the library is missing,
has no `foundry_mod_init`, declares an unsupported ABI range, or returns any result other than
`FOUNDRY_OK`, the host reports and skips its native half while retaining the package's content.

## 5. Verify the result

The host should provide these observable checks (or equivalent inspection through the v1 table):

* the package appears as `lanterns:mod`, and its `lanterns:config` record has `amount = 41`;
* `world_find_component_type(foundry_schema_id("lanterns:counter", 16), ...)` succeeds;
* after one world update, the component type has one entity and
  `world_component_bytes` returns a `uint32_t` containing `42`;
* the log contains `lanterns loaded` under the mod's scope; and
* teardown calls the optional shutdown once.

The `FoundryMod` and component handles are opaque and generational. Do not fabricate them,
reuse a stale one after destruction, or pass a component type registered by another mod to
`world_component_bytes`: the latter returns `FOUNDRY_ERR_REFUSED` by design.

## 6. M7 verification record

This guide's final proof ran on 2026-09-09 from a temporary sibling directory outside the
Foundry checkout. The durable commands were the external package build from §3:

```sh
cd "$FOUNDRY_ROOT"
zig build
zig build fpack -- --out "$MOD_ROOT/install/lanterns.fpk" "$MOD_ROOT/package"
cd "$MOD_ROOT"
zig cc -std=c99 -pedantic -Wall -Wextra -Werror -fPIC -dynamiclib \
  -I"$FOUNDRY_ROOT/zig-out/include" \
  -o install/lanterns/liblanterns.dylib lanterns.c
```

The temporary sibling host then discovered the package directory, resolved `foundry:core`
before `lanterns:mod`, merged the package content, bound a null world host, opened the
package-local library, called `foundry_mod_init`, ran one update, and called shutdown during
teardown. It observed `lanterns:config.amount = 41`, a registered `lanterns:counter` component
and `lanterns:advance` system, and the component value changing to `42`. The C source included
only the installed header; no engine source or private header changed.

That sibling host was a temporary verification harness and is not shipped. The durable automated
equivalent is [`engine/tests/mod_pipeline.zig`](../../engine/tests/mod_pipeline.zig), which
executes the same package-to-loader lifecycle against null platform/RHI backends and also covers
reverse shutdown and native refusal paths.

## 7. Mod management and game screens: `FoundryApi_v3`

Version 3 is version 2 unchanged, followed by 28 calls. Ask for the newest table you
understand and fall back, as §2 does for v1:

<!-- given: FoundryGetApi get_api; -->
```c
const FoundryApi_v3 *v3 = (const FoundryApi_v3 *)get_api(FOUNDRY_API_VERSION_3);
if (v3 == NULL) { /* an older host: keep to v1 or v2 */ }
```

Your manifest's `abi` range must then include 3. A host that offers only v1 and v2 refuses a
package whose range starts at 3, before its library is opened.

**What is installed and chosen: `mods_*`.** A host that shows players a mod list supplies its
mod set to the ABI, and any mod can read it: every discovered copy with its version, origin,
license, flags and conflict counts (`mods_installed_next`); the player's own list in order
(`mods_pending_next`); a package's dependencies (`mods_requirement_next`); the records two
packages both provide and who wins (`mods_conflict_next`, `mods_provider_next`); and the
profiles. A host that supplies no set answers `FOUNDRY_ERR_UNAVAILABLE`.

Four rules shape these calls:

* **Changes wait for the next start.** `mods_set_enabled`, `mods_move` and `mods_apply` edit
  what the *next* start loads; `FoundryModInfo.loaded` still describes this session.
* **Writing needs the host's grant.** Every change answers `FOUNDRY_ERR_REFUSED` unless the
  host granted writes when it supplied the set. A host with its own mod screen grants them.
  The grant is the host's, once, and not per mod.
* **Some things are never published.** No call gives a path, and none reads or gives consent
  to run native code: that is the player's, on the host's own screen.
* **A change ends every walk.** After any successful change, a cursor you were holding
  answers `FOUNDRY_ERR_INVALID_ARGUMENT` and borrowed strings are gone; start again.

**Game screens: themes and the game widget set.** A theme is content, a `foundry:ui_theme`
record ([`content-mods.md`](content-mods.md) §4). Its use takes four steps:

1. `ui_theme_resolve` turns its id into a handle the host owns.
2. `ui_theme_push` and `ui_theme_pop` put it around whole frames, never inside one.
3. Inside the frame, `ui_icon` and `ui_image` draw from its atlas.
4. When `content_generation` moves, the handle goes stale: resolve it again.

The widgets are `ui_tabs`, `ui_selectable`, the reorder list and its buttons, and
`ui_begin_disabled`/`ui_end_disabled`. A reorder list overlays rows you have already described,
so ask `ui_region_remaining` where the first row begins, before you describe them.

## 8. Authoring content: `FoundryApi_v4`

Version 4 is version 3 unchanged, followed by 47 authoring calls, asked for the same way. A
manifest whose `abi` range includes 4 loads on a host that offers it; this build offers 1
through 4. What the calls do, and the rules a client has to keep, are in
[`authoring.md`](authoring.md); Foundry's own editor is one such client and is documented for
its users in [`editor.md`](editor.md).

Authoring needs the host to have an authoring service and to have granted the roots. A host
with none answers `FOUNDRY_ERR_UNAVAILABLE` from every one of the 47, and the table's shape
does not change — that is the contract, and
[`engine/tests/abi_authoring.zig`](../../engine/tests/abi_authoring.zig) loads a real C99
client against a host with a service and against one without, to keep both halves of it true.

## 9. Networking: `FoundryApi_v5`

Version 5 is version 4 unchanged, followed by 22 networking calls, asked for the same way. A
manifest whose `abi` range includes 5 loads on a host that offers it. This build offers 1
through 5.

The host builds the network service, with its grants, credentials and allowlist, and pumps
it. A mod sees only the grants the host published. Through them it can:
- create a session and register runtime channels;
- listen or connect;
- follow peers through events;
- send and acknowledge the baseline, publish state and send commands;
- read deliveries, and admit a tick's commands in a fixed order.

A mod never names an address, a file or a key, and never learns a player's key or address. A
host with no service answers `FOUNDRY_ERR_UNAVAILABLE` from all 22 calls, and a grant the host
kept to itself answers `FOUNDRY_ERR_REFUSED`. The contract is
[`../design/networking.md`](../design/networking.md) §8.
[`engine/tests/fixtures/net_client.c`](../../engine/tests/fixtures/net_client.c) calls every
entry point against the installed header. The guide to running a networked host comes with
M16's public-internet proof.

## 10. 3D: `FoundryApi_v6`

Version 6 is version 5 unchanged, followed by 28 calls, asked for the same way. A manifest
whose `abi` range includes 6 loads on a host that offers it. This build offers 1 through 6.

A mod keeps 3D instances and lights that the host draws in its own frame, reads the camera,
uses the engine's transform hierarchy, queries the host's 3D collision world and creates
bodies and characters in it. Models, materials and collision meshes are named by content ID.
A mod may change or destroy only what it created; anything else answers
`FOUNDRY_ERR_REFUSED`. A host that lends no 3D subsystem answers `FOUNDRY_ERR_UNAVAILABLE`.
[`3d.md`](3d.md) is the guide, written from a mod built outside this repository, and
[`engine/tests/fixtures/render3d_client.c`](../../engine/tests/fixtures/render3d_client.c)
calls every entry point against the installed header.

## 11. Background builds, input and saves: `FoundryApi_v7` to `FoundryApi_v9`

Each is the version before it unchanged, followed by its own calls.

* **v7** (M27, 3 calls): validate and build an authored package without waiting. See [`authoring.md`](authoring.md).
* **v8** (M45, 11 calls): the keyboard, the mouse, gamepads and actions, read as the tick sees them. See
  [`input.md`](input.md).
* **v9** (M47, 18 calls): a component saved by its field layout, converters from its older versions, a package's own
  storage, and how a loaded save's packages differ from this run's. See [`design/saves.md`](../design/saves.md), and
  `samples/sandbox3d/testdata/mods/orbiter/orbiter.c` for a mod that uses all of it.

## 12. A mod's own things, and the player's: `FoundryApi_v10`

Version 10 is version 9 unchanged, followed by 152 calls. It is frozen, like those before it. What it adds:

| For | Guide |
| --- | --- |
| grants, limits, holds, jobs, and what the host is | [`policy.md`](policy.md) |
| meshes, textures and materials you compute, particles, casting lights, bodies that carry and push, the camera | [`3d.md`](3d.md) §7 |
| navigation, crowds, animation, feet | [`figures.md`](figures.md) |
| sounds on an exact frame, the mix, music | [`sound.md`](sound.md) |
| a turn in the frame, panels, messages, fonts | [`interface.md`](interface.md) |
| contexts, bindings, rumble, audio outputs | [`input.md`](input.md) §5 |

Four things are new for every call in it:

1. **Set `size` first.** Every struct v10 adds starts with it, those the host fills too.
2. **Expect `FOUNDRY_ERR_REFUSED` and `FOUNDRY_ERR_LIMIT`.** A host grants nothing by default, and bounds what a mod owns.
3. **Where you are matters.** What differs from one machine to another is refused in a system, and what changes the
   world is refused in a frame callback. The header says it at each call.
4. **A call says which older one it replaces.** Names that end in `_ex` do the job of a frozen call, and more.

This asks for v10 and still loads on an older host:

<!-- given: FoundryGetApi get_api; -->
```c
const FoundryApi_v10 *v10 = (const FoundryApi_v10 *)get_api(FOUNDRY_API_VERSION_10);
const FoundryApi_v6 *v6 = (const FoundryApi_v6 *)get_api(FOUNDRY_API_VERSION_6);
if (v6 == NULL) return; /* nothing this mod can do here */
if (v10 == NULL) { /* use v6 alone */ }
```

Its manifest says `abi { min 6 max 10 }`.

## Rules worth keeping visible

* `FoundryApi_v1` through `FoundryApi_v9` are frozen. Each is added alongside the one before. Do not depend on struct layout beyond the installed header, or call
  a version you did not request.
* All API input is untrusted. Check pointers, capacities, result codes, handle validity and
  enum values in the same way the example checks its own calls. The host validates at the
  boundary but cannot make a native crash recoverable.
* No pointer or borrowed string survives the callback that returned it, and no pointer
  ownership transfers to or from the mod.
* Simulation uses `FoundryStep.tick` and `delta_ns`; `frame_delta_ns` is presentation timing,
  not simulation time.
* A component type registered with v1's call is not saved. Register it with v9's
  `world_register_saved_component` to have it saved, and keep what belongs to no entity in your
  package's own storage.
* Register components in `foundry_mod_init` and make entities on your first tick. A world takes no
  new component types once it has an entity, so making one early shuts out the mods after yours.
* What you create is yours to destroy, and the host takes back what you leave. An entity is the
  world's: destroy yours in `foundry_mod_shutdown`.
* Native libraries stay mapped for the process lifetime. M7 does not unload or hot-reload
  native code; rebuild the library and restart the host.
* Native mods are not sandboxed or signed. Only load code you trust.
