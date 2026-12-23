/*
 * foundry.h — Foundry's public C ABI. There is no second one.
 *
 * Invariant I4: there is exactly one public API surface. Native mods, the scripting host at
 * M8, external tools and any future language binding all arrive through this file. Engine
 * code does not use it, and nothing — including the editor — gets a private path around it.
 *
 * **This header is the specification**, not a description of the implementation. It is
 * hand-written on purpose (public-abi.md §16): a generated header describes whatever the
 * engine currently does, where this one states what the engine owes. It is kept honest by
 * compilation rather than by care — `agreement.c` beside it includes this file and
 * static-asserts every size and every offset, `agreement.zig` asserts the same numbers from
 * the engine's side, and `zig build test` builds both for every supported target. A header
 * that disagrees with the engine fails the build on the machine that changed it.
 *
 * C99, and nothing but <stddef.h> and <stdint.h>. The agreement translation unit is compiled
 * `-std=c99 -pedantic -Werror`, which is what makes that a checked claim rather than an
 * intention.
 *
 * Design: docs/design/public-abi.md. Decisions: ADR-0004 (one versioned C ABI), ADR-0026
 * (where `abi` sits and who supplies its subsystems), ADR-0027 (a mod is a content package).
 *
 * The type layer, ABI skeleton, `scene` group and the remaining capability groups are here —
 * steps 2 through 5 of public-abi.md §19. What is here is already frozen: once a compiled mod
 * exists, a type that crosses this boundary can never change its layout.
 */

#ifndef FOUNDRY_H
#define FOUNDRY_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/* == Targets =========================================================================== */

/*
 * Every layout below assumes a 64-bit pointer. Foundry's targets are macOS/arm64, Windows
 * x64 and Linux x64 (ADR-0008), and a 32-bit port would change `FoundryStr`'s padding — so
 * this is stated as a hard failure rather than discovered as a silent disagreement.
 */
#if defined(UINTPTR_MAX) && UINTPTR_MAX != UINT64_MAX
#error "foundry.h describes a 64-bit ABI; this target has a different pointer width."
#endif

/* == Symbol visibility ================================================================= */

/*
 * What a mod's entry points are declared with. Only a mod needs it: the host exports
 * nothing to a mod, because everything a mod calls arrives as a pointer in a table rather
 * than as a symbol to link against. That is what makes a mod loadable without the host
 * having to be a shared library.
 */
#if defined(_WIN32)
#define FOUNDRY_EXPORT __declspec(dllexport)
#elif defined(__GNUC__)
#define FOUNDRY_EXPORT __attribute__((visibility("default")))
#else
#define FOUNDRY_EXPORT
#endif

/* == Versions ========================================================================== */

/*
 * A version numbers *the table*, not the engine. `FoundryApi_v1` is frozen forever; a v2 is
 * a different struct added alongside it (ADR-0004), and a host offers every version it still
 * supports. So a mod names the version it was built against, never an engine release.
 */
#define FOUNDRY_API_VERSION_1 1u
#define FOUNDRY_API_VERSION_2 2u
#define FOUNDRY_API_VERSION_3 3u
#define FOUNDRY_API_VERSION_4 4u
#define FOUNDRY_API_VERSION_5 5u
#define FOUNDRY_API_VERSION_6 6u
#define FOUNDRY_API_VERSION_7 7u
#define FOUNDRY_API_VERSION_8 8u
#define FOUNDRY_API_VERSION_9 9u
#define FOUNDRY_API_VERSION_10 10u

/* The newest version this header describes. */
#define FOUNDRY_API_VERSION FOUNDRY_API_VERSION_10

/* == Booleans ========================================================================== */

/*
 * `uint8_t`, because a C `bool` has a size the platform decides and a type whose width is a
 * question is not a type that crosses. On input **any** nonzero is true; on output it is
 * always exactly 0 or 1.
 */
typedef uint8_t FoundryBool;

#define FOUNDRY_FALSE ((FoundryBool)0)
#define FOUNDRY_TRUE ((FoundryBool)1)

/* == Results =========================================================================== */

/*
 * Zero is success, positive is a terminal condition that is not an error, negative is an
 * error. That split is the whole reason `while (next(...) == FOUNDRY_OK)` is correct and
 * `FOUNDRY_END` does not have to be special-cased as one.
 *
 * `int32_t` rather than a C `enum`, whose size is implementation-defined. The values are
 * assigned explicitly and are part of the contract: they are never renumbered, and a code
 * added later takes the next unused number rather than being inserted in a tidy place.
 */
typedef int32_t FoundryResult;

#define FOUNDRY_OK ((FoundryResult)0)

/* Iteration is finished. Not an error. */
#define FOUNDRY_END ((FoundryResult)1)

/* A pointer, length, range or enum value the API refuses. */
#define FOUNDRY_ERR_INVALID_ARGUMENT ((FoundryResult)-1)
/* Well-formed and stale, or never issued. */
#define FOUNDRY_ERR_INVALID_HANDLE ((FoundryResult)-2)
/* The thing asked for does not exist. Distinct from a bad handle. */
#define FOUNDRY_ERR_NOT_FOUND ((FoundryResult)-3)
/* The host supplied no subsystem for this capability (ADR-0026). */
#define FOUNDRY_ERR_UNAVAILABLE ((FoundryResult)-4)
/* A version, format or feature this build does not have. */
#define FOUNDRY_ERR_UNSUPPORTED ((FoundryResult)-5)
/* Registering a name or id twice, incompatibly. */
#define FOUNDRY_ERR_ALREADY_EXISTS ((FoundryResult)-6)
/* A bound was hit: a buffer, a pool, a configured maximum. */
#define FOUNDRY_ERR_LIMIT ((FoundryResult)-7)
/* Well-formed, permitted in general, not permitted *now*. */
#define FOUNDRY_ERR_REFUSED ((FoundryResult)-8)
#define FOUNDRY_ERR_OUT_OF_MEMORY ((FoundryResult)-9)
/* An engine error with no mapping. Always logged with the underlying error's name. */
#define FOUNDRY_ERR_INTERNAL ((FoundryResult)-10)

/* == Strings =========================================================================== */

/*
 * A pointer and a length, byte-identical to the engine's own string type, so crossing is a
 * cast rather than a conversion.
 *
 * **Not NUL-terminated.** Content strings are spans into a mapped package and always have
 * been; terminating them would mean copying every one of them at the boundary. UTF-8, and
 * validated on the way in rather than assumed.
 *
 * **Borrowed.** Like every pointer this API hands out, it is valid only until the mod
 * returns control to the engine. A mod that wants to keep a string copies it.
 */
typedef struct FoundryStr {
    const uint8_t *ptr;
    uint64_t len;
} FoundryStr;

/* == Content identity ================================================================== */

/*
 * A hashed `namespace:name` — `foundry:item.torch` — and the only way content is ever
 * named across this boundary. Never a path, never an index, never a load-order position
 * (Invariant I2, ADR-0005, ADR-0021).
 *
 * Zero is the absence of an id. The content compiler refuses any string that hashes to it,
 * so a zeroed struct is safely nothing rather than accidentally something.
 */
typedef struct FoundryContentId {
    uint64_t hash;
} FoundryContentId;

/*
 * FNV-1a, 64-bit, over the exact UTF-8 bytes including the colon. No case folding, no
 * trimming, no Unicode normalisation — normalisation would be a second specification every
 * modding tool would have to reimplement identically, and any divergence would produce ids
 * that differ invisibly.
 *
 * Written out here, rather than left to a call into the table, because external tooling has
 * to be able to compute one without linking Foundry — a packer, a validator, a spreadsheet.
 * `agreement.zig` calls this function through the C boundary and compares it against the
 * engine's own hash, so the two cannot drift.
 */
static inline FoundryContentId foundry_content_id(const void *bytes, size_t len)
{
    const uint8_t *p = (const uint8_t *)bytes;
    uint64_t hash = UINT64_C(0xcbf29ce484222325);
    FoundryContentId id;
    size_t i;

    for (i = 0; i < len; ++i) {
        hash ^= (uint64_t)p[i];
        hash *= UINT64_C(0x00000100000001b3);
    }

    id.hash = hash;
    return id;
}

/*
 * A hashed schema identifier — and **a different type from a content id on purpose**.
 *
 * Schemas and content occupy separate identifier spaces, so the schema `foundry:item` and a
 * record named `foundry:item` coexist without either shadowing the other. Same algorithm,
 * same bytes hashed, different C type: the two most confusable values in the content system
 * cannot be passed to each other's calls by mistake.
 *
 * A schema keeps no spelling at runtime, so there is no `schema_name`. That is the format
 * working as designed rather than an omission: what a compiled package carries is the hash.
 */
typedef struct FoundrySchemaId {
    uint64_t hash;
} FoundrySchemaId;

/*
 * The same hash as `foundry_content_id`, over the same bytes, into the other space.
 *
 * Here rather than in the table because a mod that registers a component type has to name
 * its own schema before any record of it exists to be asked — every call that *returns* a
 * schema id needs something that already has one, so without this there is no way in. The
 * spelling is still checked: `world_register_component` parses the name beside it and
 * refuses a hash that does not belong to it.
 */
static inline FoundrySchemaId foundry_schema_id(const void *bytes, size_t len)
{
    FoundrySchemaId id;
    id.hash = foundry_content_id(bytes, len).hash;
    return id;
}

/* == Handles =========================================================================== */

/*
 * Everything addressable is a handle, never a pointer (Invariant I1). Sixty-four opaque bits
 * carrying a generation beside an index, so a handle to something that has been destroyed
 * fails to resolve instead of reading whatever now occupies the slot. The packing is not
 * published and may change; the width and the opacity are the contract.
 *
 * One struct per kind rather than one `uint64_t` typedef, so that C's type system keeps the
 * distinctions the engine's type system keeps. Passing a `FoundryTexture` where a
 * `FoundryVoice` belongs is a compile error on both sides of the boundary, which is the
 * cheapest place for it to be one.
 *
 * **Zero is always the null handle**, for every kind: `FoundryEntity e = {0};`.
 */

/* The loaded mod itself, handed to `foundry_mod_init`. Scopes anything that is per-mod:
 * which package it came from, what name its log lines carry. */
typedef struct FoundryMod { uint64_t bits; } FoundryMod;

/* `data` — content, as loaded and merged. */
typedef struct FoundryPackage { uint64_t bits; } FoundryPackage;
typedef struct FoundrySchema { uint64_t bits; } FoundrySchema;
typedef struct FoundryRecord { uint64_t bits; } FoundryRecord;

/* `asset` — a loaded asset, and the one refcount a mod owns. */
typedef struct FoundryAsset { uint64_t bits; } FoundryAsset;

/* `scene` — entities and the component types they carry. */
typedef struct FoundryEntity { uint64_t bits; } FoundryEntity;
typedef struct FoundryComponentType { uint64_t bits; } FoundryComponentType;

/* `render2d` — the game-facing renderer. The RHI beneath it is never exposed (§4.2). */
typedef struct FoundryTexture { uint64_t bits; } FoundryTexture;
typedef struct FoundryView { uint64_t bits; } FoundryView;

/* `audio` — a playing voice. */
typedef struct FoundryVoice { uint64_t bits; } FoundryVoice;

/* `physics2d` — a collision body. */
typedef struct FoundryBody { uint64_t bits; } FoundryBody;
typedef struct FoundryGrid { uint64_t bits; } FoundryGrid;

/* Two handles that are the boundary's own rather than a subsystem's: an open profiler span
 * and a memory counter a mod reports its own numbers into. Both exist because a mod has no
 * value to hold between two calls that a C ABI could hand it any other way. */
typedef struct FoundryMemoryCounter { uint64_t bits; } FoundryMemoryCounter;

/* A content-derived UI theme, valid only for the content generation that issued it. */
typedef struct FoundryTheme { uint64_t bits; } FoundryTheme;

/*
 * `author` — the v4 authoring handles (ADR-0042). Five kinds, five types, for the reason
 * every other handle here is its own type: a document passed where a build belongs is a
 * diagnostic on both sides rather than a number that happens to resolve.
 *
 * **None of them is ever a FoundryRecord or a FoundrySchema.** A draft is source text that
 * has not been compiled; a handle naming one cannot be a handle into loaded content.
 *
 * Lifetimes, which differ and are worth reading once:
 *   - a workspace handle lives until the workspace is closed;
 *   - a document or build handle lives as long as its workspace;
 *   - a **node** handle — value or schema — dies at the next accepted command, even one
 *     that did not touch it, and after enough further nodes have been opened.
 */
typedef struct FoundryWorkspace { uint64_t bits; } FoundryWorkspace;
typedef struct FoundryDocument { uint64_t bits; } FoundryDocument;
typedef struct FoundrySourceNode { uint64_t bits; } FoundrySourceNode;
typedef struct FoundrySchemaNode { uint64_t bits; } FoundrySchemaNode;
typedef struct FoundryBuild { uint64_t bits; } FoundryBuild;

/* `net` — the v5 networking handles (networking.md §8). A session exists only by a grant the
 * host published; a peer is one connection in one session. Neither ever names a key, a
 * principal or an address, and both go stale when what they name ends. */
typedef struct FoundryNetSession { uint64_t bits; } FoundryNetSession;
typedef struct FoundryNetPeer { uint64_t bits; } FoundryNetPeer;

/* == Cursors =========================================================================== */

/*
 * Nothing in this API hands out a container. What crosses is one element at a time:
 *
 *     FoundryCursor c = FOUNDRY_CURSOR_BEGIN;
 *     FoundryEntity e;
 *     while (api->world_next_entity(&c, &e) == FOUNDRY_OK) { ... }
 *
 * **A cursor, not an index.** An index invites being stored and reused as an identity, which
 * is exactly what content ids exist to stop one level up. A cursor carries a generation
 * beside its position, so a walk whose container has been structurally mutated underneath it
 * is *detected* — the next call returns FOUNDRY_ERR_INVALID_ARGUMENT — rather than silently
 * resynchronising onto whatever now sits at that position.
 *
 * A cursor is meaningful only to the enumeration that issued it, is not a handle, and is
 * never worth storing past the walk.
 */
typedef struct FoundryCursor {
    uint64_t bits;
} FoundryCursor;

/* Where every walk starts. An initialiser, so: `FoundryCursor c = FOUNDRY_CURSOR_BEGIN;` */
#define FOUNDRY_CURSOR_BEGIN \
    {                        \
        0                    \
    }

/* == Enumerations ====================================================================== */

/*
 * `int32_t` with values written down, never a C `enum` and never declaration order. A number
 * here is as permanent as a struct's layout: it is what a compiled mod holds.
 */

/* How severe a log line is. Ordered most severe to least, which is also the order a filter
 * reads: passing `FOUNDRY_LOG_INFO` to a reader means "info and anything worse". */
typedef int32_t FoundryLogLevel;
#define FOUNDRY_LOG_ERROR ((FoundryLogLevel)0)
#define FOUNDRY_LOG_WARN ((FoundryLogLevel)1)
#define FOUNDRY_LOG_INFO ((FoundryLogLevel)2)
#define FOUNDRY_LOG_DEBUG ((FoundryLogLevel)3)
#define FOUNDRY_LOG_TRACE ((FoundryLogLevel)4)

/*
 * What a schema says a field is. A record is read by asking its schema what each field is
 * and then calling the matching reader — which is how a mod reads a record type it has never
 * heard of, and how the debug overlay's inspector already works.
 *
 * `LIST` and `NESTED` are read through `record_list_*` and `record_nested` rather than by a
 * value reader; a nested block answers the same field calls one level down, which composes
 * to any depth and needs no path language invented for the boundary.
 */
typedef int32_t FoundryFieldType;
#define FOUNDRY_FIELD_BOOL ((FoundryFieldType)0)
#define FOUNDRY_FIELD_I32 ((FoundryFieldType)1)
#define FOUNDRY_FIELD_I64 ((FoundryFieldType)2)
#define FOUNDRY_FIELD_U32 ((FoundryFieldType)3)
#define FOUNDRY_FIELD_U64 ((FoundryFieldType)4)
#define FOUNDRY_FIELD_F32 ((FoundryFieldType)5)
#define FOUNDRY_FIELD_F64 ((FoundryFieldType)6)
#define FOUNDRY_FIELD_STRING ((FoundryFieldType)7)
#define FOUNDRY_FIELD_ID ((FoundryFieldType)8)
#define FOUNDRY_FIELD_LIST ((FoundryFieldType)9)
#define FOUNDRY_FIELD_NESTED ((FoundryFieldType)10)

/* Where a package was discovered: the game's own installation, or the player's `mods/`
 * folder. The host assigns this to each folder it searches; nothing inside a package can
 * claim it. (v3) */
typedef int32_t FoundryModOrigin;
#define FOUNDRY_MOD_ORIGIN_INSTALLED ((FoundryModOrigin)0)
#define FOUNDRY_MOD_ORIGIN_USER ((FoundryModOrigin)1)

/* Why a copy of a package would not load at the next start. `NONE` for one that loads, and
 * for one nobody enabled. (v3) */
typedef int32_t FoundryModSkipReason;
#define FOUNDRY_MOD_SKIP_NONE ((FoundryModSkipReason)0)
/* Enabled, and no installed package has this id. */
#define FOUNDRY_MOD_SKIP_NOT_INSTALLED ((FoundryModSkipReason)1)
/* A package it requires is not installed or not enabled. `skip_other` names it. */
#define FOUNDRY_MOD_SKIP_MISSING_DEPENDENCY ((FoundryModSkipReason)2)
/* A package it requires is installed at a version outside its range. */
#define FOUNDRY_MOD_SKIP_DEPENDENCY_VERSION ((FoundryModSkipReason)3)
/* A package it requires was itself skipped. */
#define FOUNDRY_MOD_SKIP_DEPENDENCY_SKIPPED ((FoundryModSkipReason)4)
/* It requires itself, through others. */
#define FOUNDRY_MOD_SKIP_CYCLE ((FoundryModSkipReason)5)
/* Two or more copies in the player's folder share its id, and none of them loads. */
#define FOUNDRY_MOD_SKIP_DUPLICATE ((FoundryModSkipReason)6)
/* A copy in the player's folder claims an installed package's id; the installed one loads. */
#define FOUNDRY_MOD_SKIP_SHADOWS_INSTALLED ((FoundryModSkipReason)7)

/* Why a profile cannot be used. Its file is kept as it is, whatever the reason. (v3) */
typedef int32_t FoundryModProfileProblem;
#define FOUNDRY_MOD_PROFILE_OK ((FoundryModProfileProblem)0)
#define FOUNDRY_MOD_PROFILE_DAMAGED ((FoundryModProfileProblem)1)
/* Written by a build this one does not understand, usually a newer one. */
#define FOUNDRY_MOD_PROFILE_OTHER_BUILD ((FoundryModProfileProblem)2)
/* Readable, but past a bound or disagreeing with itself. */
#define FOUNDRY_MOD_PROFILE_REFUSED ((FoundryModProfileProblem)3)
/* The file could not be read at all. */
#define FOUNDRY_MOD_PROFILE_UNAVAILABLE ((FoundryModProfileProblem)4)

/* `FoundryModInfo.flags`. (v3) */
/* A package the game cannot run without. Always loads, is never in a profile, and is shown
 * locked: `mods_set_enabled` refuses it. */
#define FOUNDRY_MOD_REQUIRED UINT32_C(1)
/* Its manifest names a native library. Whether that code runs is the host's decision and the
 * player's consent, neither of which this API exposes. */
#define FOUNDRY_MOD_NATIVE UINT32_C(2)
/* Its manifest names a script entry. */
#define FOUNDRY_MOD_SCRIPT UINT32_C(4)
/* This copy is skipped as a duplicate: FOUNDRY_MOD_SKIP_DUPLICATE or _SHADOWS_INSTALLED. */
#define FOUNDRY_MOD_DUPLICATE UINT32_C(8)
/* Enabled for this session by the host's developer override rather than by the player.
 * Never saved into a profile. */
#define FOUNDRY_MOD_ENVIRONMENT UINT32_C(16)
/* Its record table could not be read, so it counts as providing nothing. The host's log
 * says why. */
#define FOUNDRY_MOD_UNREADABLE UINT32_C(32)

/* A position in a list something is not in. */
#define FOUNDRY_MOD_NO_POSITION UINT32_MAX

/* Which way `ui_reorder_button` moves a row. (v3) */
typedef int32_t FoundryUiReorderDirection;
#define FOUNDRY_UI_REORDER_UP ((FoundryUiReorderDirection)0)
#define FOUNDRY_UI_REORDER_DOWN ((FoundryUiReorderDirection)1)
#define FOUNDRY_UI_REORDER_TOP ((FoundryUiReorderDirection)2)
#define FOUNDRY_UI_REORDER_BOTTOM ((FoundryUiReorderDirection)3)

/* == Structs that cross ================================================================ */

/*
 * One line from the engine's in-memory log ring, as `log_next` reports it.
 *
 * `scope` and `text` are borrowed like every other string here: valid until the mod returns
 * control. The ring is a ring, so a walk that pauses can miss lines that were overwritten —
 * `sequence` is monotonic from 1 and is how a reader tells.
 */
typedef struct FoundryLogRecord {
    FoundryLogLevel level;
    /* Explicit, so the padding is part of the specification rather than the compiler's
     * opinion. Zero on output; ignored on input. */
    uint32_t reserved;
    /* The engine frame the line was logged in. What lines a log line up against a span. */
    uint64_t frame;
    /* Monotonic from 1, so a reader can tell whether it has seen a line before. */
    uint64_t sequence;
    FoundryStr scope;
    FoundryStr text;
} FoundryLogRecord;

/*
 * What a mod reports about its own allocations.
 *
 * The engine does not wrap a mod's allocator and could not: a native mod allocates however
 * its language does. So a mod that wants to appear in the memory panel opens a counter and
 * writes its own numbers into it, which is the same bargain the engine already makes with a
 * game (`app.Engine.registerMemory` counts what the caller chose to count).
 */
typedef struct FoundryMemoryStats {
    uint64_t live_bytes;
    uint64_t peak_bytes;
    uint64_t allocations;
    uint64_t frees;
    /* Allocations that were refused. Worth its own number: a mod quietly failing to allocate
     * looks identical to one that is not trying. */
    uint64_t failures;
} FoundryMemoryStats;

/* One deterministic simulation update. A native system gets no clock, input snapshot or
 * interpolation alpha: all three would make the simulation depend on its host. It reads
 * input through FoundryApi_v8's calls instead, which inside its callback answer this step's
 * view (input.md §10). */
typedef struct FoundryStep {
    uint64_t tick;
    uint64_t delta_ns;
} FoundryStep;

/* The in-memory half of a component type. The schema lives in the mod's content package;
 * this names its raw storage and optional construction/destruction hooks. */
typedef struct FoundryComponentDesc {
    FoundrySchemaId schema;
    FoundryStr name;
    uint32_t size;
    uint32_t alignment;
    void *ctx;
    void (*construct)(void *ctx, void *out);
    void (*destruct)(void *ctx, void *component);
} FoundryComponentDesc;

/* A system is an identity, a context and a callback. It reaches the world through the API
 * table it retained from init; the step is the only per-update value it is handed. */
typedef struct FoundrySystemDesc {
    FoundryContentId id;
    FoundryStr name;
    void *ctx;
    void (*update)(void *ctx, const FoundryStep *step);
} FoundrySystemDesc;

/* == Render2d values ================================================================== */

/* A point or extent in logical screen points or world units, as the call specifies. */
typedef struct FoundryRenderVec2 {
    float x;
    float y;
} FoundryRenderVec2;

/* A rectangle in logical points, except UV rectangles, which are normalised coordinates. */
typedef struct FoundryRenderRect {
    float x;
    float y;
    float w;
    float h;
} FoundryRenderRect;

/* A linear-light colour multiplier. */
typedef struct FoundryRenderColor {
    float r;
    float g;
    float b;
    float a;
} FoundryRenderColor;

/* A camera in world units and logical screen points. */
typedef struct FoundryRenderCamera {
    FoundryRenderVec2 center;
    float zoom;
    float rotation;
    FoundryRenderRect viewport;
} FoundryRenderCamera;

/* A sprite descriptor. `blend` is alpha=0, additive=1, none=2. */
typedef struct FoundryRenderSprite {
    FoundryTexture texture;
    FoundryRenderVec2 position;
    FoundryRenderVec2 size;
    FoundryRenderRect uv;
    FoundryRenderVec2 origin;
    float rotation;
    FoundryRenderColor tint;
    int16_t layer;
    uint16_t reserved_layer;
    int32_t blend;
    FoundryBool flip_x;
    FoundryBool flip_y;
    uint8_t reserved_flags[2];
} FoundryRenderSprite;

/* Fixed-grid bitmap font metadata. */
typedef struct FoundryRenderFont {
    FoundryTexture texture;
    FoundryRenderRect uv;
    uint32_t width;
    uint32_t height;
    uint32_t cell_width;
    uint32_t cell_height;
    uint32_t columns;
    uint32_t first_codepoint;
    uint32_t glyph_count;
    uint32_t substitute;
    uint8_t reserved[4];
} FoundryRenderFont;

/* Text drawing parameters. */
typedef struct FoundryRenderTextOptions {
    FoundryRenderVec2 position;
    float scale;
    FoundryRenderColor tint;
    int16_t layer;
    uint16_t reserved_layer;
    int32_t blend;
    float letter_spacing;
    float line_spacing;
} FoundryRenderTextOptions;

/* A view descriptor. Both payloads are present; `kind` selects the meaningful one. */
typedef struct FoundryRenderViewDesc {
    int32_t kind;
    uint32_t reserved;
    FoundryRenderCamera camera;
    FoundryRenderRect screen;
} FoundryRenderViewDesc;

/* Per-frame renderer output counters. */
typedef struct FoundryRenderStats {
    uint32_t sprites;
    uint32_t glyphs;
    uint32_t tiles;
    uint32_t batches;
    uint32_t draw_calls;
    uint32_t vertices;
    uint32_t vertex_bytes;
    uint32_t buffers_used;
    uint32_t textures_resident;
    uint32_t views;
} FoundryRenderStats;

/* == UI values ======================================================================== */

/* Runtime-only widget identity, distinct from content ids. */
typedef struct FoundryUiId {
    uint64_t bits;
} FoundryUiId;

typedef struct FoundryUiVec2 {
    float x;
    float y;
} FoundryUiVec2;

typedef struct FoundryUiRect {
    float x;
    float y;
    float w;
    float h;
} FoundryUiRect;

typedef struct FoundryUiColor {
    float r;
    float g;
    float b;
    float a;
} FoundryUiColor;

typedef struct FoundryUiFontMetrics {
    FoundryUiVec2 cell;
    float letter_spacing;
    float line_spacing;
} FoundryUiFontMetrics;

/* Complete style read by the UI kernel. */
typedef struct FoundryUiStyle {
    FoundryUiFontMetrics font;
    float text_scale;
    float line_height;
    FoundryUiVec2 padding;
    float spacing;
    float separator_thickness;
    float scrollbar;
    uint32_t caret_blink_frames;
    FoundryUiColor text;
    FoundryUiColor text_dim;
    FoundryUiColor surface;
    FoundryUiColor control;
    FoundryUiColor control_hot;
    FoundryUiColor control_active;
    FoundryUiColor accent;
} FoundryUiStyle;

/* One-line plot options. The named padding is part of the wire layout. */
typedef struct FoundryUiPlotOptions {
    float height;
    uint8_t _padding0[4];
    uint64_t first;
    float min;
    float max;
    FoundryBool has_min;
    FoundryBool has_max;
    uint8_t _padding1[2];
} FoundryUiPlotOptions;

/*
 * One discovered copy of a package, and what the pending selection makes of it (v3).
 *
 * **No path, ever.** Where a package lives is the host's business; a mod may learn what is
 * installed, not where. Two copies of one id are told apart by `origin` and `skip_reason`.
 *
 * Every string is borrowed from the host's mod set and stays valid until the next successful
 * `mods_*` change. `pending_*`, `skip_*`, `provides`, `wins` and `loses` describe the order
 * the **next** start would load; `loaded` describes the one this session did.
 */
typedef struct FoundryModInfo {
    FoundryContentId id;
    /* The id's spelling. `id_to_string` cannot spell a package that is not loaded. */
    FoundryStr id_name;
    FoundryStr name;
    FoundryStr license;
    uint32_t version;
    FoundryModOrigin origin;
    /* FOUNDRY_MOD_REQUIRED and the rest. */
    uint32_t flags;
    /* Its index in the player's list, which is what `mods_move` takes, or
     * FOUNDRY_MOD_NO_POSITION when the player has not enabled it. */
    uint32_t pending_index;
    /* Its index in the order the next start would load, required packages included, or
     * FOUNDRY_MOD_NO_POSITION when this copy would not load. */
    uint32_t pending_position;
    FoundryModSkipReason skip_reason;
    /* The package a dependency skip is about, and its spelling when anything installed has
     * one. Zero and empty otherwise. */
    FoundryContentId skip_other;
    FoundryStr skip_other_name;
    /* Records it provides, how many of them override an earlier package's, and how many a
     * later package overrides. Zero when this copy would not load. */
    uint32_t provides;
    uint32_t wins;
    uint32_t loses;
    FoundryBool loaded;
    /* The player enabled it, or it is required. */
    FoundryBool pending_enabled;
    uint8_t _padding[2];
} FoundryModInfo;

/* One entry of the player's list, in the player's order (v3). An entry can name a package
 * that is no longer installed: a profile outlives the files it mentions. */
typedef struct FoundryModPending {
    FoundryContentId id;
    /* Borrowed, like FoundryModInfo's strings. Empty when nothing ever spelled the id. */
    FoundryStr name;
    FoundryBool installed;
    uint8_t _padding[7];
} FoundryModPending;

/* One dependency of a package, as its manifest states it (v3). */
typedef struct FoundryModRequirement {
    FoundryContentId id;
    /* Borrowed. Empty when no installed package has this id: a hash cannot be spelled. */
    FoundryStr name;
    uint32_t min_version;
    /* UINT32_MAX when the range has no upper bound. */
    uint32_t max_version;
    /* The next start would load a version inside the range. */
    FoundryBool satisfied;
    uint8_t _padding[7];
} FoundryModRequirement;

/* One record two or more packages in the pending order provide (v3). The last provider in
 * load order is the one the game sees. */
typedef struct FoundryModConflict {
    FoundryContentId record;
    /* The record's spelling, borrowed. */
    FoundryStr name;
    FoundryContentId winner;
    uint32_t provider_count;
    uint32_t _padding;
} FoundryModConflict;

/* One package providing a record (v3). */
typedef struct FoundryModProvider {
    FoundryContentId package;
    /* Its index in the order the next start would load. */
    uint32_t position;
    /* The last provider, whose record the game sees. */
    FoundryBool winner;
    uint8_t _padding[3];
} FoundryModProvider;

/* One profile: an ordered selection the player named (v3). */
typedef struct FoundryModProfile {
    /* Stable for the profile's life, and never reused while it exists. */
    uint32_t key;
    FoundryModProfileProblem problem;
    /* The player's name for it, borrowed. */
    FoundryStr name;
    /* The profile the next start uses. */
    FoundryBool saved;
    /* The profile being edited, which `mods_apply` saves. */
    FoundryBool pending;
    uint8_t _padding[6];
} FoundryModProfile;

/* Which profiles are saved and pending, and whether anything waits for `mods_apply` (v3).
 * A host that keeps no profiles answers with both `has_` members false. */
typedef struct FoundryModProfileState {
    uint32_t saved;
    uint32_t pending;
    FoundryBool has_saved;
    FoundryBool has_pending;
    FoundryBool changed;
    uint8_t _padding;
} FoundryModProfileState;

/* A rectangle of the atlas of the theme pushed around the current UI frame, in the atlas's
 * pixels, top-left origin. It must lie inside the atlas (v3). */
typedef struct FoundryUiImageSource {
    uint32_t x;
    uint32_t y;
    uint32_t w;
    uint32_t h;
} FoundryUiImageSource;

/* What a reorder widget returns (v3). `moved` is false on every frame but the one that
 * completes a move. `to` is the row's final index once it has left `from`, which is the
 * index `mods_move` takes; both are below the row count the widget was given. */
typedef struct FoundryUiReorderMove {
    uint32_t from;
    uint32_t to;
    FoundryBool moved;
    uint8_t _padding[3];
} FoundryUiReorderMove;

/* == Physics2d values ================================================================= */

typedef struct FoundryPhysicsVec2 {
    float x;
    float y;
} FoundryPhysicsVec2;

/* kind is 0 for a box and 1 for a circle; both payload members are always present. */
typedef struct FoundryPhysicsShape {
    int32_t kind;
    uint32_t reserved;
    float x;
    float y;
} FoundryPhysicsShape;

/* Body kind is 0 static, 1 movable and 2 trigger. */
typedef struct FoundryPhysicsBodyDesc {
    FoundryPhysicsShape shape;
    FoundryPhysicsVec2 position;
    int32_t kind;
    uint32_t reserved;
    uint32_t layer;
    uint32_t mask;
    uint64_t user;
} FoundryPhysicsBodyDesc;

/* A swept contact; body is zero for a grid hit and grid/cell identify that cell. */
typedef struct FoundryPhysicsHit {
    FoundryBody body;
    FoundryGrid grid;
    uint32_t cell_x;
    uint32_t cell_y;
    FoundryPhysicsVec2 normal;
    float fraction;
    uint8_t reserved[4];
    uint64_t user;
} FoundryPhysicsHit;

/* An overlap result; body and grid retain both possible kinds of identity. */
typedef struct FoundryPhysicsQueryHit {
    FoundryBody body;
    FoundryGrid grid;
    uint32_t cell_x;
    uint32_t cell_y;
    uint64_t user;
} FoundryPhysicsQueryHit;

/* The result of moving a body, including written and total hit counts. */
typedef struct FoundryPhysicsMoveResult {
    FoundryPhysicsVec2 position;
    uint32_t hit_count;
    uint32_t total_hits;
    FoundryBool started_inside;
    uint8_t reserved[3];
} FoundryPhysicsMoveResult;

/* == The table ========================================================================= */

/*
 * Everything a mod may call, as a flat struct of function pointers.
 *
 * **Flat rather than grouped into substructs.** Nesting reads better at a call site and is
 * what the eye wants for a table this size. It is refused because a nested substruct is a
 * second thing frozen forever, and growing the table additively would then mean either a new
 * outer version for a change inside one group, or nested pointers — which reintroduces the
 * null check the whole design spent a decision removing. The prefix in each name carries the
 * grouping at no cost.
 *
 * **No function pointer here is ever NULL.** A capability whose subsystem the host did not
 * supply is present and answers FOUNDRY_ERR_UNAVAILABLE. The table for a version is one
 * shape, always, so a mod may call anything it can name.
 *
 * **Every out-parameter is written only on FOUNDRY_OK.** A call that fails leaves what the
 * caller passed exactly as it was, so a mod may initialise once and check the result.
 *
 * **Every pointer handed out is borrowed until the mod returns control to the engine** — the
 * end of the current callback, or of `foundry_mod_init`. Nothing here transfers ownership in
 * either direction; a mod that wants to keep a string copies it, and the two calls whose
 * names end in `copy_string` are there for exactly that.
 *
 * The table contains the skeleton, `scene` and all remaining capability groups (public-abi.md
 * §19 steps 3 through 5). They are appended in implementation order, never inserted: a
 * field's position in this struct is what a compiled mod holds.
 */
typedef struct FoundryApi_v1 {
    /* Always 1, and `sizeof(FoundryApi_v1)` as the host built it. Both are redundant with
     * `get_api`, and both are here for the case the query cannot reach: a crash dump on a
     * player's machine, where the one thing worth knowing is whether the mod was built
     * against this header. Eight bytes, and every other answer involves asking the player to
     * reproduce something. */
    uint32_t version;
    uint32_t size;

    /* -- Results and logging ----------------------------------------------------------- */

    /* The name of a result code — "FOUNDRY_ERR_NOT_FOUND" — so a mod can log legibly without
     * shipping its own copy of the table and letting it go stale. Empty for a code this host
     * has never issued, which is the honest answer rather than an invented one. Always
     * available: it needs no subsystem. */
    FoundryStr (*result_name)(FoundryResult result);

    /* Writes one line to the engine's log, tagged with the mod's own scope. Available on a
     * host with no subsystems at all, deliberately: a mod refusing itself has to be able to
     * say why. */
    FoundryResult (*log_write)(FoundryMod self, FoundryLogLevel level, FoundryStr message);

    /* Walks the in-memory log ring, oldest first, from a cursor starting at
     * FOUNDRY_CURSOR_BEGIN. Returns FOUNDRY_END when there is nothing more. */
    FoundryResult (*log_next)(FoundryCursor *cursor, FoundryLogRecord *out);

    /* -- Content identity -------------------------------------------------------------- */

    /* Hashes a `namespace:name` string, validating its shape first — the same validation the
     * content compiler applies, so a string this refuses would never have compiled either.
     * `foundry_content_id` in this header hashes without validating; this is the checked
     * form, and needs no subsystem. */
    FoundryResult (*id_from_string)(FoundryStr text, FoundryContentId *out);

    /* The spelling of an id, borrowed from the package that supplied it. FOUNDRY_ERR_NOT_FOUND
     * when nothing loaded carries that id: a hash cannot be reversed, so an id nobody spells
     * has no name to give. */
    FoundryResult (*id_to_string)(FoundryContentId id, FoundryStr *out);

    /* The same spelling, copied into the caller's buffer, for a mod that needs the bytes past
     * the call. Writes `*needed` with the length whether or not it fitted and returns
     * FOUNDRY_ERR_LIMIT rather than truncating — silent truncation of a name is how a mod
     * ships with a bug nobody can see. `buffer` may be NULL when `capacity` is 0, which is
     * how a caller asks for the length alone. */
    FoundryResult (*id_copy_string)(FoundryContentId id, uint8_t *buffer, uint64_t capacity,
                                    uint64_t *needed);

    /* -- The frame --------------------------------------------------------------------- */

    /* The engine's frame counter, which is what a log line's `frame` stamp lines up with. */
    FoundryResult (*frame_index)(uint64_t *out);

    /* Wall-clock length of the previous frame. **Presentation only.** Simulation time is the
     * tick, never this: a mod that integrates motion against a wall clock has made its own
     * behaviour depend on how fast the machine is. */
    FoundryResult (*frame_delta_ns)(uint64_t *out);

    /* Total simulated time, which is an exact multiple of the tick and is therefore the same
     * number on every machine that ran the same ticks. */
    FoundryResult (*elapsed_ns)(uint64_t *out);

    /* The exact length of one simulation step. Nanoseconds rather than a rate in hertz,
     * because the engine's timestep is an exact rational and a rounded rate would not
     * reproduce it. */
    FoundryResult (*tick_delta_ns)(uint64_t *out);

    /* -- The profiler ------------------------------------------------------------------ */

    /* Opens a named timing span, so a mod's own work appears in the profiler beside the
     * engine's. Strictly nested, and every span a mod opens it must close. */
    FoundryResult (*scope_begin)(FoundryStr name);

    /* Closes the innermost span this mod opened. FOUNDRY_ERR_REFUSED when none is open,
     * rather than closing one the engine or the game opened. */
    FoundryResult (*scope_end)(void);

    /* -- Memory ------------------------------------------------------------------------ */

    /* Opens a named counter in the engine's memory report. The name is copied. */
    FoundryResult (*memory_counter_open)(FoundryMod self, FoundryStr name,
                                         FoundryMemoryCounter *out);

    /* Publishes a mod's own numbers into a counter it opened. */
    FoundryResult (*memory_counter_set)(FoundryMemoryCounter counter,
                                        const FoundryMemoryStats *stats);

    /* -- Content ----------------------------------------------------------------------- */

    /* Bumped whenever content changes under the program — a hot reload, a package added.
     * **The one signal a mod needs**: anything derived from content, including every record
     * handle and every borrowed string, is derived again when this moves. */
    FoundryResult (*content_generation)(uint64_t *out);

    /* The record a content id names, after every package has been merged and every override
     * applied. What a mod gets is the definition that *won*, which is the same one the game
     * sees — there is no privileged view. */
    FoundryResult (*content_find)(FoundryContentId id, FoundryRecord *out);

    /* Every record, in merge order. */
    FoundryResult (*content_next)(FoundryCursor *cursor, FoundryRecord *out);

    /* Every record of one schema, in merge order. How a mod finds "all the items" without
     * knowing what any package called them. */
    FoundryResult (*content_next_of_schema)(FoundrySchemaId schema, FoundryCursor *cursor,
                                            FoundryRecord *out);

    /* -- Reading a record -------------------------------------------------------------- */

    /*
     * A record is read by asking its schema what each field is and then calling the matching
     * reader. That is how a mod reads a record type it has never heard of — including one
     * another mod declared — and it is what the debug overlay's inspector already does.
     *
     * A field a record does not carry answers FOUNDRY_ERR_NOT_FOUND, which is different from
     * a field that is not in the schema at all (FOUNDRY_ERR_INVALID_ARGUMENT) and different
     * again from asking for it with the wrong reader (also INVALID_ARGUMENT). A record
     * written against an older version of its schema answers newer fields with their
     * declared defaults, which is what makes a schema able to grow.
     */

    /* A nested block has no identity of its own — that is what nested means — so `record_id`,
     * `record_name` and `record_package` answer FOUNDRY_ERR_NOT_FOUND for one. */
    FoundryResult (*record_id)(FoundryRecord record, FoundryContentId *out);
    FoundryResult (*record_name)(FoundryRecord record, FoundryStr *out);
    FoundryResult (*record_schema)(FoundryRecord record, FoundrySchemaId *out);
    FoundryResult (*record_package)(FoundryRecord record, FoundryPackage *out);

    FoundryResult (*record_field_count)(FoundryRecord record, uint32_t *out);
    FoundryResult (*record_field_index)(FoundryRecord record, FoundryStr name, uint32_t *out);
    FoundryResult (*record_field_name)(FoundryRecord record, uint32_t field, FoundryStr *out);
    FoundryResult (*record_field_type)(FoundryRecord record, uint32_t field,
                                       FoundryFieldType *out);
    /* Whether the record actually carries a value for the field, as opposed to the field
     * being absent. A missing optional field and a field set to its default are different
     * things, and collapsing them would make "this item drops nothing" and "this item's drop
     * was never specified" indistinguishable. */
    FoundryResult (*record_field_present)(FoundryRecord record, uint32_t field,
                                          FoundryBool *out);

    FoundryResult (*record_get_bool)(FoundryRecord record, uint32_t field, FoundryBool *out);
    /* Every signed integer field, widened. What the file stores is what the schema declared;
     * this is what covers all of them. */
    FoundryResult (*record_get_i64)(FoundryRecord record, uint32_t field, int64_t *out);
    FoundryResult (*record_get_u64)(FoundryRecord record, uint32_t field, uint64_t *out);
    FoundryResult (*record_get_f32)(FoundryRecord record, uint32_t field, float *out);
    /* Borrowed from the package's own bytes, and not NUL-terminated. */
    FoundryResult (*record_get_string)(FoundryRecord record, uint32_t field, FoundryStr *out);
    /* The second of the two calls in `_v1` that copy rather than borrow. Same rules as
     * `id_copy_string`: `needed` is always written, and too small is a refusal. */
    FoundryResult (*record_copy_string)(FoundryRecord record, uint32_t field, uint8_t *buffer,
                                        uint64_t capacity, uint64_t *needed);
    FoundryResult (*record_get_id)(FoundryRecord record, uint32_t field, FoundryContentId *out);

    /* An inline struct, as something that answers the same field calls one level down. This
     * composes to any depth and needs no path language invented for the boundary.
     *
     * The view it hands back is borrowed like everything else here, and it is borrowed from a
     * ring: it stays valid until enough further views have been opened to recycle its slot,
     * and a recycled one answers FOUNDRY_ERR_INVALID_HANDLE rather than reading whatever now
     * sits there. Reading a record never needs more than a few at once. */
    FoundryResult (*record_nested)(FoundryRecord record, uint32_t field, FoundryRecord *out);

    FoundryResult (*record_list_len)(FoundryRecord record, uint32_t field, uint32_t *out);
    FoundryResult (*record_list_get_i64)(FoundryRecord record, uint32_t field, uint32_t index,
                                         int64_t *out);
    FoundryResult (*record_list_get_f32)(FoundryRecord record, uint32_t field, uint32_t index,
                                         float *out);
    FoundryResult (*record_list_get_string)(FoundryRecord record, uint32_t field,
                                            uint32_t index, FoundryStr *out);
    FoundryResult (*record_list_get_id)(FoundryRecord record, uint32_t field, uint32_t index,
                                        FoundryContentId *out);
    FoundryResult (*record_list_nested)(FoundryRecord record, uint32_t field, uint32_t index,
                                        FoundryRecord *out);

    /* -- Packages ---------------------------------------------------------------------- */

    FoundryResult (*package_count)(uint32_t *out);
    /* Every loaded package, **in load order**, which is the order overrides were applied in
     * and therefore the only order worth walking them in. */
    FoundryResult (*package_next)(FoundryCursor *cursor, FoundryPackage *out);
    FoundryResult (*package_find)(FoundryContentId id, FoundryPackage *out);
    FoundryResult (*package_id)(FoundryPackage package, FoundryContentId *out);
    FoundryResult (*package_name)(FoundryPackage package, FoundryStr *out);
    FoundryResult (*package_version)(FoundryPackage package, uint32_t *out);
    /* Position in the load order. Zero is package zero — the engine's own content, loaded
     * through the same path a mod's is. */
    FoundryResult (*package_order)(FoundryPackage package, uint32_t *out);

    /* -- Schemas ----------------------------------------------------------------------- */

    FoundryResult (*schema_count)(uint32_t *out);
    FoundryResult (*schema_next)(FoundryCursor *cursor, FoundrySchema *out);
    FoundryResult (*schema_find)(FoundrySchemaId id, FoundrySchema *out);
    FoundryResult (*schema_id)(FoundrySchema schema, FoundrySchemaId *out);
    FoundryResult (*schema_version)(FoundrySchema schema, uint32_t *out);
    FoundryResult (*schema_field_count)(FoundrySchema schema, uint32_t *out);
    FoundryResult (*schema_field_name)(FoundrySchema schema, uint32_t field, FoundryStr *out);
    FoundryResult (*schema_field_type)(FoundrySchema schema, uint32_t field,
                                       FoundryFieldType *out);

    /* -- Assets ------------------------------------------------------------------------ */

    /* Loads an asset if it is not loaded, and adds a reference either way. **This is the one
     * reference count a mod owns**, and the one thing in `_v1` a mod must balance: an asset
     * acquired and never released stays in memory for the life of the process. */
    FoundryResult (*asset_acquire)(FoundryContentId id, FoundryAsset *out);
    FoundryResult (*asset_release)(FoundryAsset asset);
    /* Finds one already loaded, without acquiring it. */
    FoundryResult (*asset_find)(FoundryContentId id, FoundryAsset *out);
    FoundryResult (*asset_next)(FoundryCursor *cursor, FoundryAsset *out);
    FoundryResult (*asset_content_id)(FoundryAsset asset, FoundryContentId *out);
    FoundryResult (*asset_schema)(FoundryAsset asset, FoundrySchemaId *out);
    /* Zero means evictable, not freed — a real answer to "why is this still in memory". */
    FoundryResult (*asset_refcount)(FoundryAsset asset, uint32_t *out);

    /* -- Scene ------------------------------------------------------------------------- */

    /* Registers the in-memory half of a component whose schema the mod's content package
     * already declared. Registration is startup-only, like the engine's own component types. */
    FoundryResult (*world_register_component)(FoundryMod self,
                                              const FoundryComponentDesc *desc,
                                              FoundryComponentType *out);
    FoundryResult (*world_find_component_type)(FoundrySchemaId schema,
                                               FoundryComponentType *out);
    /* Registered types, in registration order. A changed registry invalidates the cursor. */
    FoundryResult (*world_component_type_next)(FoundryCursor *cursor,
                                                FoundryComponentType *out);
    FoundryResult (*world_component_type_schema)(FoundryComponentType type,
                                                  FoundrySchemaId *out);
    FoundryResult (*world_component_type_name)(FoundryComponentType type, FoundryStr *out);
    FoundryResult (*world_component_type_size)(FoundryComponentType type, uint32_t *out);
    FoundryResult (*world_component_type_alignment)(FoundryComponentType type, uint32_t *out);
    /* How many entities have one — the number a query over this type would visit, not a
     * count of registered types. */
    FoundryResult (*world_component_type_count)(FoundryComponentType type, uint32_t *out);
    /* Whether a save carries it, which is also whether `world_read_component` can show it.
     * False for a type registered through `world_register_component`: raw C storage has no
     * serialized form the engine could invent for it. */
    FoundryResult (*world_component_type_savable)(FoundryComponentType type,
                                                   FoundryBool *out);

    FoundryResult (*world_create_entity)(FoundryEntity *out);
    FoundryResult (*world_destroy_entity)(FoundryEntity entity);
    FoundryResult (*world_contains)(FoundryEntity entity, FoundryBool *out);
    FoundryResult (*world_entity_count)(uint32_t *out);
    /* Live entities, in slot-index order. A structural change invalidates the cursor. */
    FoundryResult (*world_next_entity)(FoundryCursor *cursor, FoundryEntity *out);

    /* `initial` is either NULL with zero size (construct or zero initialize), or exactly
     * the registered component size. Its bytes are copied before this call returns. */
    FoundryResult (*world_add_component)(FoundryEntity entity, FoundryComponentType type,
                                         const void *initial, uint32_t initial_size);
    FoundryResult (*world_remove_component)(FoundryEntity entity, FoundryComponentType type);
    FoundryResult (*world_has_component)(FoundryEntity entity, FoundryComponentType type,
                                         FoundryBool *out);

    FoundryResult (*world_register_system)(FoundryMod self, const FoundrySystemDesc *desc);
    /* Opens a query over one or more component types. The returned cursor names the query
     * until it ends, is recycled, or the world changes shape. A type the world does not
     * know is FOUNDRY_ERR_INVALID_HANDLE rather than a walk that quietly matches nothing.
     *
     * Iteration is driven by the FIRST named type, so name the most selective one first. */
    FoundryResult (*world_query_begin)(const FoundryComponentType *types, uint32_t count,
                                       FoundryCursor *out);
    FoundryResult (*world_query_next)(FoundryCursor *cursor, FoundryEntity *out);

    /* `entity_template` rather than `template`, which is a C++ keyword: this header has to
     * compile as C++ too, and a parameter name is documentation rather than ABI. */
    FoundryResult (*world_spawn)(FoundryContentId entity_template, FoundryEntity *out);
    FoundryResult (*world_spawn_scene)(FoundryContentId scene, uint32_t *out);
    /* Schema-described data for any savable component, read through the type's own
     * serializer rather than by casting its bytes — so it works for a type this build was
     * never compiled against. FOUNDRY_ERR_UNSUPPORTED for a type with no serializer, which
     * today means every type registered through `world_register_component`.
     *
     * The record is borrowed FOR THE CURRENT FRAME ONLY, and is the one borrow at this
     * boundary with that lifetime: it is serialized into the frame arena rather than read
     * out of a loaded package. Using it on a later frame is FOUNDRY_ERR_INVALID_HANDLE. */
    FoundryResult (*world_read_component)(FoundryEntity entity, FoundryComponentType type,
                                          FoundryRecord *out);
    /* The one raw-storage fast path: only the mod that registered `type` receives it, and
     * the pointer is invalid after the next structural world mutation. A marker type — one
     * registered with size zero — yields NULL and a size of zero, which is FOUNDRY_OK. */
    FoundryResult (*world_component_bytes)(FoundryMod self, FoundryEntity entity,
                                           FoundryComponentType type, void **out,
                                           uint32_t *size);

    /* -- Render2d --------------------------------------------------------------------- */

    FoundryResult (*render_texture_of_asset)(FoundryAsset asset, FoundryTexture *out);
    FoundryResult (*render_destroy_texture)(FoundryTexture texture);
    FoundryResult (*render_draw_sprite)(const FoundryRenderSprite *sprite);
    FoundryResult (*render_draw_text)(const FoundryRenderFont *font, FoundryStr text,
                                      const FoundryRenderTextOptions *options);
    FoundryResult (*render_add_view)(const FoundryRenderViewDesc *desc, FoundryView *out);
    FoundryResult (*render_select_view)(FoundryView view);
    FoundryResult (*render_camera_get)(FoundryRenderCamera *out);
    FoundryResult (*render_camera_set)(const FoundryRenderCamera *camera);
    FoundryResult (*render_world_to_screen)(FoundryRenderVec2 world, FoundryRenderVec2 *out);
    FoundryResult (*render_screen_to_world)(FoundryRenderVec2 screen, FoundryRenderVec2 *out);
    FoundryResult (*render_stats)(FoundryRenderStats *out);

    /* -- UI --------------------------------------------------------------------------- */

    FoundryResult (*ui_begin)(const FoundryUiRect *viewport);
    FoundryResult (*ui_end)(void);
    FoundryResult (*ui_push_id)(FoundryUiId id);
    FoundryResult (*ui_pop_id)(void);
    FoundryResult (*ui_begin_panel)(FoundryUiId id, const FoundryUiRect *bounds);
    FoundryResult (*ui_end_panel)(void);
    FoundryResult (*ui_begin_row)(FoundryUiId id, float height);
    FoundryResult (*ui_end_row)(void);
    FoundryResult (*ui_begin_scroll)(FoundryUiId id, const FoundryUiRect *bounds, float content);
    FoundryResult (*ui_end_scroll)(void);
    FoundryResult (*ui_label)(FoundryStr text);
    FoundryResult (*ui_button)(FoundryUiId id, FoundryStr text, FoundryBool *out);
    FoundryResult (*ui_checkbox)(FoundryUiId id, FoundryStr text, FoundryBool *checked,
                                 FoundryBool *changed);
    FoundryResult (*ui_slider)(FoundryUiId id, FoundryStr text, float *value, float min, float max,
                               FoundryBool *changed);
    FoundryResult (*ui_slider_int)(FoundryUiId id, FoundryStr text, int32_t *value, int32_t min,
                                   int32_t max, FoundryBool *changed);
    FoundryResult (*ui_separator)(void);
    FoundryResult (*ui_spacer)(float size);
    FoundryResult (*ui_collapsing_header)(FoundryUiId id, FoundryStr text, FoundryBool *open);
    FoundryResult (*ui_text_field)(FoundryUiId id, uint8_t *buffer, uint64_t capacity,
                                   uint64_t *length, FoundryBool *changed);
    FoundryResult (*ui_plot)(const float *samples, uint64_t count,
                             const FoundryUiPlotOptions *options);
    FoundryResult (*ui_style_get)(FoundryUiStyle *out);
    FoundryResult (*ui_style_set)(const FoundryUiStyle *style);
    FoundryResult (*ui_wants_keyboard)(FoundryBool *out);
    FoundryResult (*ui_wants_pointer)(FoundryBool *out);

    /* -- Audio ------------------------------------------------------------------------ */

    FoundryResult (*audio_play)(FoundryContentId id, float gain, float pan, float pitch,
                                FoundryBool looping, FoundryVoice *out);
    FoundryResult (*audio_stop)(FoundryVoice voice);
    FoundryResult (*audio_set_gain)(FoundryVoice voice, float gain);
    FoundryResult (*audio_set_pan)(FoundryVoice voice, float pan);
    FoundryResult (*audio_set_pitch)(FoundryVoice voice, float pitch);
    FoundryResult (*audio_set_master_gain)(float gain);

    /* -- Physics2d -------------------------------------------------------------------- */

    FoundryResult (*physics_create_body)(const FoundryPhysicsBodyDesc *desc, FoundryBody *out);
    FoundryResult (*physics_destroy_body)(FoundryBody body);
    FoundryResult (*physics_move_body)(FoundryBody body, FoundryPhysicsVec2 motion,
                                       FoundryPhysicsHit *hits, uint32_t capacity,
                                       FoundryPhysicsMoveResult *out);
    FoundryResult (*physics_query_point)(FoundryPhysicsVec2 point, uint32_t mask,
                                         FoundryPhysicsQueryHit *hits, uint32_t capacity,
                                         uint32_t *count, uint32_t *total);
    FoundryResult (*physics_query_aabb)(FoundryPhysicsVec2 min, FoundryPhysicsVec2 max,
                                        uint32_t mask, FoundryPhysicsQueryHit *hits,
                                        uint32_t capacity, uint32_t *count, uint32_t *total);
    FoundryResult (*physics_query_ray)(FoundryPhysicsVec2 from, FoundryPhysicsVec2 to,
                                       uint32_t mask, FoundryPhysicsHit *hits, uint32_t capacity,
                                       uint32_t *count, uint32_t *total);
    FoundryResult (*physics_body_contacts)(FoundryBody body, FoundryPhysicsQueryHit *hits,
                                           uint32_t capacity, uint32_t *count, uint32_t *total);
} FoundryApi_v1;

/*
 * ABI v2 is a separate flat table. Its common entries deliberately repeat v1 in the same
 * relative order; it is queried as version 2 and is never obtained by casting a v1 table.
 * The v1 declaration above remains frozen.
 */
typedef struct FoundryApi_v2 {
    /* Always 2, and `sizeof(FoundryApi_v2)` as the host built it. Both are redundant with
     * `get_api`, and both are here for the case the query cannot reach: a crash dump on a
     * player's machine, where the one thing worth knowing is whether the mod was built
     * against this header. Eight bytes, and every other answer involves asking the player to
     * reproduce something. */
    uint32_t version;
    uint32_t size;

    /* -- Results and logging ----------------------------------------------------------- */

    /* The name of a result code — "FOUNDRY_ERR_NOT_FOUND" — so a mod can log legibly without
     * shipping its own copy of the table and letting it go stale. Empty for a code this host
     * has never issued, which is the honest answer rather than an invented one. Always
     * available: it needs no subsystem. */
    FoundryStr (*result_name)(FoundryResult result);

    /* Writes one line to the engine's log, tagged with the mod's own scope. Available on a
     * host with no subsystems at all, deliberately: a mod refusing itself has to be able to
     * say why. */
    FoundryResult (*log_write)(FoundryMod self, FoundryLogLevel level, FoundryStr message);

    /* Walks the in-memory log ring, oldest first, from a cursor starting at
     * FOUNDRY_CURSOR_BEGIN. Returns FOUNDRY_END when there is nothing more. */
    FoundryResult (*log_next)(FoundryCursor *cursor, FoundryLogRecord *out);

    /* -- Content identity -------------------------------------------------------------- */

    /* Hashes a `namespace:name` string, validating its shape first — the same validation the
     * content compiler applies, so a string this refuses would never have compiled either.
     * `foundry_content_id` in this header hashes without validating; this is the checked
     * form, and needs no subsystem. */
    FoundryResult (*id_from_string)(FoundryStr text, FoundryContentId *out);

    /* The spelling of an id, borrowed from the package that supplied it. FOUNDRY_ERR_NOT_FOUND
     * when nothing loaded carries that id: a hash cannot be reversed, so an id nobody spells
     * has no name to give. */
    FoundryResult (*id_to_string)(FoundryContentId id, FoundryStr *out);

    /* The same spelling, copied into the caller's buffer, for a mod that needs the bytes past
     * the call. Writes `*needed` with the length whether or not it fitted and returns
     * FOUNDRY_ERR_LIMIT rather than truncating — silent truncation of a name is how a mod
     * ships with a bug nobody can see. `buffer` may be NULL when `capacity` is 0, which is
     * how a caller asks for the length alone. */
    FoundryResult (*id_copy_string)(FoundryContentId id, uint8_t *buffer, uint64_t capacity,
                                    uint64_t *needed);

    /* -- The frame --------------------------------------------------------------------- */

    /* The engine's frame counter, which is what a log line's `frame` stamp lines up with. */
    FoundryResult (*frame_index)(uint64_t *out);

    /* Wall-clock length of the previous frame. **Presentation only.** Simulation time is the
     * tick, never this: a mod that integrates motion against a wall clock has made its own
     * behaviour depend on how fast the machine is. */
    FoundryResult (*frame_delta_ns)(uint64_t *out);

    /* Total simulated time, which is an exact multiple of the tick and is therefore the same
     * number on every machine that ran the same ticks. */
    FoundryResult (*elapsed_ns)(uint64_t *out);

    /* The exact length of one simulation step. Nanoseconds rather than a rate in hertz,
     * because the engine's timestep is an exact rational and a rounded rate would not
     * reproduce it. */
    FoundryResult (*tick_delta_ns)(uint64_t *out);

    /* -- The profiler ------------------------------------------------------------------ */

    /* Opens a named timing span, so a mod's own work appears in the profiler beside the
     * engine's. Strictly nested, and every span a mod opens it must close. */
    FoundryResult (*scope_begin)(FoundryStr name);

    /* Closes the innermost span this mod opened. FOUNDRY_ERR_REFUSED when none is open,
     * rather than closing one the engine or the game opened. */
    FoundryResult (*scope_end)(void);

    /* -- Memory ------------------------------------------------------------------------ */

    /* Opens a named counter in the engine's memory report. The name is copied. */
    FoundryResult (*memory_counter_open)(FoundryMod self, FoundryStr name,
                                         FoundryMemoryCounter *out);

    /* Publishes a mod's own numbers into a counter it opened. */
    FoundryResult (*memory_counter_set)(FoundryMemoryCounter counter,
                                        const FoundryMemoryStats *stats);

    /* -- Content ----------------------------------------------------------------------- */

    /* Bumped whenever content changes under the program — a hot reload, a package added.
     * **The one signal a mod needs**: anything derived from content, including every record
     * handle and every borrowed string, is derived again when this moves. */
    FoundryResult (*content_generation)(uint64_t *out);

    /* The record a content id names, after every package has been merged and every override
     * applied. What a mod gets is the definition that *won*, which is the same one the game
     * sees — there is no privileged view. */
    FoundryResult (*content_find)(FoundryContentId id, FoundryRecord *out);

    /* Every record, in merge order. */
    FoundryResult (*content_next)(FoundryCursor *cursor, FoundryRecord *out);

    /* Every record of one schema, in merge order. How a mod finds "all the items" without
     * knowing what any package called them. */
    FoundryResult (*content_next_of_schema)(FoundrySchemaId schema, FoundryCursor *cursor,
                                            FoundryRecord *out);

    /* -- Reading a record -------------------------------------------------------------- */

    /*
     * A record is read by asking its schema what each field is and then calling the matching
     * reader. That is how a mod reads a record type it has never heard of — including one
     * another mod declared — and it is what the debug overlay's inspector already does.
     *
     * A field a record does not carry answers FOUNDRY_ERR_NOT_FOUND, which is different from
     * a field that is not in the schema at all (FOUNDRY_ERR_INVALID_ARGUMENT) and different
     * again from asking for it with the wrong reader (also INVALID_ARGUMENT). A record
     * written against an older version of its schema answers newer fields with their
     * declared defaults, which is what makes a schema able to grow.
     */

    /* A nested block has no identity of its own — that is what nested means — so `record_id`,
     * `record_name` and `record_package` answer FOUNDRY_ERR_NOT_FOUND for one. */
    FoundryResult (*record_id)(FoundryRecord record, FoundryContentId *out);
    FoundryResult (*record_name)(FoundryRecord record, FoundryStr *out);
    FoundryResult (*record_schema)(FoundryRecord record, FoundrySchemaId *out);
    FoundryResult (*record_package)(FoundryRecord record, FoundryPackage *out);

    FoundryResult (*record_field_count)(FoundryRecord record, uint32_t *out);
    FoundryResult (*record_field_index)(FoundryRecord record, FoundryStr name, uint32_t *out);
    FoundryResult (*record_field_name)(FoundryRecord record, uint32_t field, FoundryStr *out);
    FoundryResult (*record_field_type)(FoundryRecord record, uint32_t field,
                                       FoundryFieldType *out);
    /* Whether the record actually carries a value for the field, as opposed to the field
     * being absent. A missing optional field and a field set to its default are different
     * things, and collapsing them would make "this item drops nothing" and "this item's drop
     * was never specified" indistinguishable. */
    FoundryResult (*record_field_present)(FoundryRecord record, uint32_t field,
                                          FoundryBool *out);

    FoundryResult (*record_get_bool)(FoundryRecord record, uint32_t field, FoundryBool *out);
    /* Every signed integer field, widened. What the file stores is what the schema declared;
     * this is what covers all of them. */
    FoundryResult (*record_get_i64)(FoundryRecord record, uint32_t field, int64_t *out);
    FoundryResult (*record_get_u64)(FoundryRecord record, uint32_t field, uint64_t *out);
    FoundryResult (*record_get_f32)(FoundryRecord record, uint32_t field, float *out);
    /* Borrowed from the package's own bytes, and not NUL-terminated. */
    FoundryResult (*record_get_string)(FoundryRecord record, uint32_t field, FoundryStr *out);
    /* The second of the two calls in `_v1` that copy rather than borrow. Same rules as
     * `id_copy_string`: `needed` is always written, and too small is a refusal. */
    FoundryResult (*record_copy_string)(FoundryRecord record, uint32_t field, uint8_t *buffer,
                                        uint64_t capacity, uint64_t *needed);
    FoundryResult (*record_get_id)(FoundryRecord record, uint32_t field, FoundryContentId *out);

    /* An inline struct, as something that answers the same field calls one level down. This
     * composes to any depth and needs no path language invented for the boundary.
     *
     * The view it hands back is borrowed like everything else here, and it is borrowed from a
     * ring: it stays valid until enough further views have been opened to recycle its slot,
     * and a recycled one answers FOUNDRY_ERR_INVALID_HANDLE rather than reading whatever now
     * sits there. Reading a record never needs more than a few at once. */
    FoundryResult (*record_nested)(FoundryRecord record, uint32_t field, FoundryRecord *out);

    FoundryResult (*record_list_len)(FoundryRecord record, uint32_t field, uint32_t *out);
    FoundryResult (*record_list_get_i64)(FoundryRecord record, uint32_t field, uint32_t index,
                                         int64_t *out);
    FoundryResult (*record_list_get_f32)(FoundryRecord record, uint32_t field, uint32_t index,
                                         float *out);
    FoundryResult (*record_list_get_string)(FoundryRecord record, uint32_t field,
                                            uint32_t index, FoundryStr *out);
    FoundryResult (*record_list_get_id)(FoundryRecord record, uint32_t field, uint32_t index,
                                        FoundryContentId *out);
    FoundryResult (*record_list_nested)(FoundryRecord record, uint32_t field, uint32_t index,
                                        FoundryRecord *out);

    /* -- Packages ---------------------------------------------------------------------- */

    FoundryResult (*package_count)(uint32_t *out);
    /* Every loaded package, **in load order**, which is the order overrides were applied in
     * and therefore the only order worth walking them in. */
    FoundryResult (*package_next)(FoundryCursor *cursor, FoundryPackage *out);
    FoundryResult (*package_find)(FoundryContentId id, FoundryPackage *out);
    FoundryResult (*package_id)(FoundryPackage package, FoundryContentId *out);
    FoundryResult (*package_name)(FoundryPackage package, FoundryStr *out);
    FoundryResult (*package_version)(FoundryPackage package, uint32_t *out);
    /* Position in the load order. Zero is package zero — the engine's own content, loaded
     * through the same path a mod's is. */
    FoundryResult (*package_order)(FoundryPackage package, uint32_t *out);

    /* -- Schemas ----------------------------------------------------------------------- */

    FoundryResult (*schema_count)(uint32_t *out);
    FoundryResult (*schema_next)(FoundryCursor *cursor, FoundrySchema *out);
    FoundryResult (*schema_find)(FoundrySchemaId id, FoundrySchema *out);
    FoundryResult (*schema_id)(FoundrySchema schema, FoundrySchemaId *out);
    FoundryResult (*schema_version)(FoundrySchema schema, uint32_t *out);
    FoundryResult (*schema_field_count)(FoundrySchema schema, uint32_t *out);
    FoundryResult (*schema_field_name)(FoundrySchema schema, uint32_t field, FoundryStr *out);
    FoundryResult (*schema_field_type)(FoundrySchema schema, uint32_t field,
                                       FoundryFieldType *out);

    /* -- Assets ------------------------------------------------------------------------ */

    /* Loads an asset if it is not loaded, and adds a reference either way. **This is the one
     * reference count a mod owns**, and the one thing in `_v1` a mod must balance: an asset
     * acquired and never released stays in memory for the life of the process. */
    FoundryResult (*asset_acquire)(FoundryContentId id, FoundryAsset *out);
    FoundryResult (*asset_release)(FoundryAsset asset);
    /* Finds one already loaded, without acquiring it. */
    FoundryResult (*asset_find)(FoundryContentId id, FoundryAsset *out);
    FoundryResult (*asset_next)(FoundryCursor *cursor, FoundryAsset *out);
    FoundryResult (*asset_content_id)(FoundryAsset asset, FoundryContentId *out);
    FoundryResult (*asset_schema)(FoundryAsset asset, FoundrySchemaId *out);
    /* Zero means evictable, not freed — a real answer to "why is this still in memory". */
    FoundryResult (*asset_refcount)(FoundryAsset asset, uint32_t *out);

    /* -- Scene ------------------------------------------------------------------------- */

    /* Registers the in-memory half of a component whose schema the mod's content package
     * already declared. Registration is startup-only, like the engine's own component types. */
    FoundryResult (*world_register_component)(FoundryMod self,
                                              const FoundryComponentDesc *desc,
                                              FoundryComponentType *out);
    FoundryResult (*world_find_component_type)(FoundrySchemaId schema,
                                               FoundryComponentType *out);
    /* Registered types, in registration order. A changed registry invalidates the cursor. */
    FoundryResult (*world_component_type_next)(FoundryCursor *cursor,
                                                FoundryComponentType *out);
    FoundryResult (*world_component_type_schema)(FoundryComponentType type,
                                                  FoundrySchemaId *out);
    FoundryResult (*world_component_type_name)(FoundryComponentType type, FoundryStr *out);
    FoundryResult (*world_component_type_size)(FoundryComponentType type, uint32_t *out);
    FoundryResult (*world_component_type_alignment)(FoundryComponentType type, uint32_t *out);
    /* How many entities have one — the number a query over this type would visit, not a
     * count of registered types. */
    FoundryResult (*world_component_type_count)(FoundryComponentType type, uint32_t *out);
    /* Whether a save carries it, which is also whether `world_read_component` can show it.
     * False for a type registered through `world_register_component`: raw C storage has no
     * serialized form the engine could invent for it. */
    FoundryResult (*world_component_type_savable)(FoundryComponentType type,
                                                   FoundryBool *out);

    FoundryResult (*world_create_entity)(FoundryEntity *out);
    FoundryResult (*world_destroy_entity)(FoundryEntity entity);
    FoundryResult (*world_contains)(FoundryEntity entity, FoundryBool *out);
    FoundryResult (*world_entity_count)(uint32_t *out);
    /* Live entities, in slot-index order. A structural change invalidates the cursor. */
    FoundryResult (*world_next_entity)(FoundryCursor *cursor, FoundryEntity *out);

    /* `initial` is either NULL with zero size (construct or zero initialize), or exactly
     * the registered component size. Its bytes are copied before this call returns. */
    FoundryResult (*world_add_component)(FoundryEntity entity, FoundryComponentType type,
                                         const void *initial, uint32_t initial_size);
    FoundryResult (*world_remove_component)(FoundryEntity entity, FoundryComponentType type);
    FoundryResult (*world_has_component)(FoundryEntity entity, FoundryComponentType type,
                                         FoundryBool *out);

    FoundryResult (*world_register_system)(FoundryMod self, const FoundrySystemDesc *desc);
    /* Opens a query over one or more component types. The returned cursor names the query
     * until it ends, is recycled, or the world changes shape. A type the world does not
     * know is FOUNDRY_ERR_INVALID_HANDLE rather than a walk that quietly matches nothing.
     *
     * Iteration is driven by the FIRST named type, so name the most selective one first. */
    FoundryResult (*world_query_begin)(const FoundryComponentType *types, uint32_t count,
                                       FoundryCursor *out);
    FoundryResult (*world_query_next)(FoundryCursor *cursor, FoundryEntity *out);

    /* `entity_template` rather than `template`, which is a C++ keyword: this header has to
     * compile as C++ too, and a parameter name is documentation rather than ABI. */
    FoundryResult (*world_spawn)(FoundryContentId entity_template, FoundryEntity *out);
    FoundryResult (*world_spawn_scene)(FoundryContentId scene, uint32_t *out);
    /* Schema-described data for any savable component, read through the type's own
     * serializer rather than by casting its bytes — so it works for a type this build was
     * never compiled against. FOUNDRY_ERR_UNSUPPORTED for a type with no serializer, which
     * today means every type registered through `world_register_component`.
     *
     * The record is borrowed FOR THE CURRENT FRAME ONLY, and is the one borrow at this
     * boundary with that lifetime: it is serialized into the frame arena rather than read
     * out of a loaded package. Using it on a later frame is FOUNDRY_ERR_INVALID_HANDLE. */
    FoundryResult (*world_read_component)(FoundryEntity entity, FoundryComponentType type,
                                          FoundryRecord *out);
    /* The one raw-storage fast path: only the mod that registered `type` receives it, and
     * the pointer is invalid after the next structural world mutation. A marker type — one
     * registered with size zero — yields NULL and a size of zero, which is FOUNDRY_OK. */
    FoundryResult (*world_component_bytes)(FoundryMod self, FoundryEntity entity,
                                           FoundryComponentType type, void **out,
                                           uint32_t *size);

    /* -- Render2d --------------------------------------------------------------------- */

    FoundryResult (*render_texture_of_asset)(FoundryAsset asset, FoundryTexture *out);
    FoundryResult (*render_destroy_texture)(FoundryTexture texture);
    FoundryResult (*render_draw_sprite)(const FoundryRenderSprite *sprite);
    FoundryResult (*render_draw_text)(const FoundryRenderFont *font, FoundryStr text,
                                      const FoundryRenderTextOptions *options);
    FoundryResult (*render_add_view)(const FoundryRenderViewDesc *desc, FoundryView *out);
    FoundryResult (*render_select_view)(FoundryView view);
    FoundryResult (*render_camera_get)(FoundryRenderCamera *out);
    FoundryResult (*render_camera_set)(const FoundryRenderCamera *camera);
    FoundryResult (*render_world_to_screen)(FoundryRenderVec2 world, FoundryRenderVec2 *out);
    FoundryResult (*render_screen_to_world)(FoundryRenderVec2 screen, FoundryRenderVec2 *out);
    FoundryResult (*render_stats)(FoundryRenderStats *out);

    /* -- UI --------------------------------------------------------------------------- */

    FoundryResult (*ui_begin)(const FoundryUiRect *viewport);
    FoundryResult (*ui_end)(void);
    FoundryResult (*ui_push_id)(FoundryUiId id);
    FoundryResult (*ui_pop_id)(void);
    FoundryResult (*ui_begin_panel)(FoundryUiId id, const FoundryUiRect *bounds);
    FoundryResult (*ui_end_panel)(void);
    FoundryResult (*ui_begin_row)(FoundryUiId id, float height);
    FoundryResult (*ui_end_row)(void);
    FoundryResult (*ui_begin_scroll)(FoundryUiId id, const FoundryUiRect *bounds, float content);
    FoundryResult (*ui_end_scroll)(void);
    FoundryResult (*ui_label)(FoundryStr text);
    FoundryResult (*ui_button)(FoundryUiId id, FoundryStr text, FoundryBool *out);
    FoundryResult (*ui_checkbox)(FoundryUiId id, FoundryStr text, FoundryBool *checked,
                                 FoundryBool *changed);
    FoundryResult (*ui_slider)(FoundryUiId id, FoundryStr text, float *value, float min, float max,
                               FoundryBool *changed);
    FoundryResult (*ui_slider_int)(FoundryUiId id, FoundryStr text, int32_t *value, int32_t min,
                                   int32_t max, FoundryBool *changed);
    FoundryResult (*ui_separator)(void);
    FoundryResult (*ui_spacer)(float size);
    FoundryResult (*ui_collapsing_header)(FoundryUiId id, FoundryStr text, FoundryBool *open);
    FoundryResult (*ui_text_field)(FoundryUiId id, uint8_t *buffer, uint64_t capacity,
                                   uint64_t *length, FoundryBool *changed);
    FoundryResult (*ui_plot)(const float *samples, uint64_t count,
                             const FoundryUiPlotOptions *options);
    FoundryResult (*ui_style_get)(FoundryUiStyle *out);
    FoundryResult (*ui_style_set)(const FoundryUiStyle *style);
    FoundryResult (*ui_wants_keyboard)(FoundryBool *out);
    FoundryResult (*ui_wants_pointer)(FoundryBool *out);

    /* -- Audio ------------------------------------------------------------------------ */

    FoundryResult (*audio_play)(FoundryContentId id, float gain, float pan, float pitch,
                                FoundryBool looping, FoundryVoice *out);
    FoundryResult (*audio_stop)(FoundryVoice voice);
    FoundryResult (*audio_set_gain)(FoundryVoice voice, float gain);
    FoundryResult (*audio_set_pan)(FoundryVoice voice, float pan);
    FoundryResult (*audio_set_pitch)(FoundryVoice voice, float pitch);
    FoundryResult (*audio_set_master_gain)(float gain);

    /* -- Physics2d -------------------------------------------------------------------- */

    FoundryResult (*physics_create_body)(const FoundryPhysicsBodyDesc *desc, FoundryBody *out);
    FoundryResult (*physics_destroy_body)(FoundryBody body);
    FoundryResult (*physics_move_body)(FoundryBody body, FoundryPhysicsVec2 motion,
                                       FoundryPhysicsHit *hits, uint32_t capacity,
                                       FoundryPhysicsMoveResult *out);
    FoundryResult (*physics_query_point)(FoundryPhysicsVec2 point, uint32_t mask,
                                         FoundryPhysicsQueryHit *hits, uint32_t capacity,
                                         uint32_t *count, uint32_t *total);
    FoundryResult (*physics_query_aabb)(FoundryPhysicsVec2 min, FoundryPhysicsVec2 max,
                                        uint32_t mask, FoundryPhysicsQueryHit *hits,
                                        uint32_t capacity, uint32_t *count, uint32_t *total);
    FoundryResult (*physics_query_ray)(FoundryPhysicsVec2 from, FoundryPhysicsVec2 to,
                                       uint32_t mask, FoundryPhysicsHit *hits, uint32_t capacity,
                                       uint32_t *count, uint32_t *total);
    FoundryResult (*physics_body_contacts)(FoundryBody body, FoundryPhysicsQueryHit *hits,
                                           uint32_t capacity, uint32_t *count, uint32_t *total);
    /* Copies one `foundry:script` payload made by the host's exact built-in source
     * loader. `needed` and `revision` are required and are written for a valid asset
     * even when capacity is too small; that case returns FOUNDRY_ERR_LIMIT and copies
     * nothing. `(NULL, 0)` is the sizing probe. A successful copy has exactly `needed`
     * bytes and no terminator. Balance the asset reference with `asset_release`.
     *
     * A stale handle is FOUNDRY_ERR_INVALID_HANDLE. Another asset kind or loader is
     * FOUNDRY_ERR_UNSUPPORTED. An absent engine or source loader is
     * FOUNDRY_ERR_UNAVAILABLE. */
    FoundryResult (*script_source_copy)(FoundryAsset asset, uint8_t *buffer,
                                        uint64_t capacity, uint64_t *needed,
                                        uint64_t *revision);
} FoundryApi_v2;


/* == Authoring (v4) ==================================================================== */

/*
 * The values the authoring surface crosses with (ADR-0042, `editor.md` §9).
 *
 * **Numbers cross as text here, and that is deliberate.** The simulation side of this API
 * reads an `f32` because that is what a sprite's position is. An *author* typing
 * 9007199254740993 into a `u64` field is not describing a sprite, and a boundary that sent
 * it through a float would silently change it. So an authoring scalar carries its canonical
 * decimal spelling plus the field type the schema declares, and the exact value survives in
 * both directions. No v1-v3 call changes; this is a second representation for a second job.
 *
 * **Unset, default and present are three states.** FoundryAuthorNodeInfo carries `authored`
 * and `presence` separately for that reason: a field the source does not write, whose schema
 * has a default, is neither missing nor set, and a form that could not tell them apart would
 * write defaults into files nobody asked it to.
 */

/* Whether a field must be written, may be, or reads as something when it is not.
 * FOUNDRY_AUTHOR_ELEMENT is the fourth because a list element has no declaration of its own,
 * so asking whether it is optional is a question with no answer. */
typedef enum FoundryAuthorPresence {
    FOUNDRY_AUTHOR_REQUIRED = 0,
    FOUNDRY_AUTHOR_OPTIONAL = 1,
    FOUNDRY_AUTHOR_DEFAULT = 2,
    FOUNDRY_AUTHOR_ELEMENT = 3
} FoundryAuthorPresence;

typedef enum FoundryAuthorSeverity {
    FOUNDRY_AUTHOR_ERROR = 0,
    FOUNDRY_AUTHOR_WARNING = 1,
    FOUNDRY_AUTHOR_NOTE = 2
} FoundryAuthorSeverity;

/* Which tree a node came from. A client shows a dependency definition differently from its
 * own draft, and the same calls read both. */
typedef enum FoundryAuthorNodeRoot {
    /* A record in one of this workspace's source documents. Editable. */
    FOUNDRY_AUTHOR_ROOT_SOURCE = 0,
    /* A definition in a host-granted dependency package. Read-only. */
    FOUNDRY_AUTHOR_ROOT_DEPENDENCY = 1,
    /* A record in the runtime snapshot the last preview activation published. Read-only. */
    FOUNDRY_AUTHOR_ROOT_PREVIEW = 2,
    /* A schema's declared default, walked as a value. Read-only. */
    FOUNDRY_AUTHOR_ROOT_DEFAULT = 3
} FoundryAuthorNodeRoot;

typedef enum FoundryAuthorPreviewOutcome {
    FOUNDRY_AUTHOR_PREVIEW_NONE = 0,
    FOUNDRY_AUTHOR_PREVIEW_ACTIVE = 1,
    FOUNDRY_AUTHOR_PREVIEW_FAILED = 2
} FoundryAuthorPreviewOutcome;

typedef enum FoundryAuthorSaveOutcome {
    /* The draft already matched the file; nothing was written. */
    FOUNDRY_AUTHOR_SAVE_UNCHANGED = 0,
    FOUNDRY_AUTHOR_SAVE_PUBLISHED = 1,
    FOUNDRY_AUTHOR_SAVE_FAILED = 2
} FoundryAuthorSaveOutcome;

typedef enum FoundryAuthorSaveFailure {
    FOUNDRY_AUTHOR_SAVE_OK = 0,
    FOUNDRY_AUTHOR_SAVE_EXTERNAL_CHANGE = 1,
    FOUNDRY_AUTHOR_SAVE_DOCUMENT_BUDGET = 2,
    FOUNDRY_AUTHOR_SAVE_IO_FAILED = 3,
    FOUNDRY_AUTHOR_SAVE_OUT_OF_MEMORY = 4
} FoundryAuthorSaveFailure;

typedef enum FoundryAuthorExportKind {
    /* The compiled package and the assets the compiler produced. */
    FOUNDRY_AUTHOR_EXPORT_COMPILED = 0,
    /* The complete runtime tree, ordinary assets included. */
    FOUNDRY_AUTHOR_EXPORT_RUNTIME = 1
} FoundryAuthorExportKind;

/* What a workspace is, and what may be done with it right now. */
typedef struct FoundryAuthorWorkspaceInfo {
    uint64_t revision;
    /* The package's `namespace:name` from its manifest. Empty when there is no readable
     * manifest, which is a state rather than a failure: it is where a new package starts. */
    FoundryStr package_name;
    uint32_t package_version;
    uint32_t document_count;
    uint32_t dependency_count;
    uint32_t build_count;
    /* Entries in the last operation's diagnostic snapshot, and how many that operation did
     * not record because its cap was reached. */
    uint32_t diagnostic_count;
    uint32_t suppressed_diagnostics;
    uint32_t export_count;
    FoundryBool can_edit;
    FoundryBool can_save;
    FoundryBool can_build;
    FoundryBool can_preview;
    FoundryBool dirty;
    FoundryBool externally_changed;
    FoundryBool can_undo;
    FoundryBool can_redo;
    FoundryBool history_truncated;
    FoundryBool has_manifest;
    uint8_t reserved[10];
} FoundryAuthorWorkspaceInfo;

/* The bounds this workspace was configured with, so a client can say why something was
 * refused instead of guessing. */
typedef struct FoundryAuthorLimits {
    uint64_t max_source_bytes;
    uint64_t max_total_source_bytes;
    uint64_t max_document_bytes;
    uint64_t max_history_bytes;
    uint64_t max_snapshot_bytes;
    uint32_t max_history_commands;
    uint32_t max_live_builds;
    uint32_t max_sources;
    uint32_t max_diagnostics;
    uint32_t max_nesting_depth;
    uint32_t max_list_elements;
} FoundryAuthorLimits;

typedef struct FoundryAuthorDocumentInfo {
    /* The document's package-relative name, which is also its identity to the compiler. */
    FoundryStr path;
    uint64_t source_bytes;
    uint32_t index;
    uint32_t reserved0;
    FoundryBool dirty;
    /* False for a document created in memory whose create-if-absent save has not run. */
    FoundryBool on_disk;
    FoundryBool externally_changed;
    FoundryBool parseable;
    /* Typed commands may touch it. An incomplete draft is still editable; an unknown schema
     * or an unsupported directive is not. */
    FoundryBool editable;
    uint8_t reserved[3];
} FoundryAuthorDocumentInfo;

/* One node of a record, in whichever tree it came from. */
typedef struct FoundryAuthorNodeInfo {
    /* The field's declared name, or the record's spelling at a root. Empty for a list
     * element. */
    FoundryStr name;
    /* The record's content id at a root; zero below one. */
    FoundryContentId id;
    /* The record's schema at a root; zero below one. */
    FoundrySchemaId schema;
    /* FoundryFieldType. */
    int32_t field_type;
    /* FoundryAuthorPresence. */
    int32_t presence;
    /* Fields of a nested block, elements of a list, zero for a scalar. A nested block's
     * count is its schema's even when nothing has been written into it. */
    uint32_t child_count;
    /* The field index or list position this node has in its parent; zero at a root. */
    uint32_t index;
    /* FoundryAuthorNodeRoot. */
    int32_t root;
    /* Which document a source node belongs to, or which dependency package a dependency
     * node came from. Zero for the other roots. */
    uint32_t container;
    /* Whether the source or the stored record actually carries this node, as distinct from
     * the schema having a default for it. */
    FoundryBool authored;
    FoundryBool is_root;
    FoundryBool is_list;
    /* False for every read-only root: a command naming such a node is refused. */
    FoundryBool writable;
    /* How many selectors were followed to reach this node. Zero at a root. */
    uint8_t depth;
    uint8_t reserved[3];
} FoundryAuthorNodeInfo;

/* One node of a schema declaration: a schema, one of its fields, a nested field, or a
 * list's element type. */
typedef struct FoundryAuthorSchemaNodeInfo {
    /* The schema's `namespace:name` at a root, the field's name below one, empty for a
     * list's element type. */
    FoundryStr name;
    FoundrySchemaId schema;
    /* FoundryFieldType. At a root this is FOUNDRY_FIELD_NESTED, because a record is laid
     * out exactly like one. */
    int32_t field_type;
    /* FoundryAuthorPresence. */
    int32_t presence;
    uint32_t child_count;
    /* The schema version that introduced this field. Zero at a root. */
    uint32_t since;
    /* The schema's own version at a root. Zero below one. */
    uint32_t version;
    uint32_t index;
    FoundryBool is_root;
    /* Whether author_schema_node_default has a value to hand back. */
    FoundryBool has_default;
    FoundryBool is_list_element;
    uint8_t reserved[5];
} FoundryAuthorSchemaNodeInfo;

/*
 * A scalar crossing in either direction.
 *
 * In: `field_type` is what the caller believes the schema declares and is checked against
 * it; `text` carries the spelling and `boolean` the value of a boolean. An empty container
 * is FOUNDRY_FIELD_NESTED or FOUNDRY_FIELD_LIST with empty text, which is how "add the
 * optional block" and "start a list" are said.
 *
 * Out: `text` is **borrowed**, and a formatted number lives only until the next scalar read.
 * `id` carries the hash even when no spelling could be recovered for it.
 */
typedef struct FoundryAuthorValue {
    /* FoundryFieldType. */
    int32_t field_type;
    FoundryBool boolean;
    uint8_t reserved[3];
    /* The content id of an `id` value. Ignored on the way in, where the spelling is what a
     * source file has to contain. */
    FoundryContentId id;
    /* Canonical decimal for a number, the bytes themselves for a string, the
     * `namespace:name` spelling for an id, empty for a boolean and an empty container. */
    FoundryStr text;
} FoundryAuthorValue;

/* One host-granted dependency package. */
typedef struct FoundryAuthorPackageInfo {
    FoundryStr name;
    /* The path the host named it by. Diagnostics only: a path never means identity. */
    FoundryStr path;
    FoundryContentId id;
    uint32_t version;
    uint32_t record_count;
    uint32_t index;
    uint32_t reserved;
} FoundryAuthorPackageInfo;

/* What one accepted command did. */
typedef struct FoundryAuthorEdit {
    uint64_t revision;
    FoundryDocument document;
    /* Where a client should put the selection afterwards, already re-resolved against the
     * new revision. Null when the command removed what it was pointing at. */
    FoundrySourceNode selection;
    FoundryContentId record;
    FoundryBool has_record;
    uint8_t reserved[7];
} FoundryAuthorEdit;

typedef struct FoundryAuthorSaveResult {
    uint64_t revision;
    FoundryDocument document;
    /* FoundryAuthorSaveOutcome. */
    int32_t outcome;
    /* FoundryAuthorSaveFailure. */
    int32_t failure;
    /* True when the bytes and the entry naming them were both flushed. False means the bytes
     * are in place and readable with weaker crash durability — not "failed, retry". */
    FoundryBool durable;
    /* False means the cooperating-writer token could not safely be removed, and a later save
     * will be refused until its owner recovers it. */
    FoundryBool lock_released;
    uint8_t reserved[6];
} FoundryAuthorSaveResult;

typedef struct FoundryAuthorSaveAll {
    uint64_t revision;
    uint32_t entry_count;
    uint32_t published_count;
    FoundryBool lock_released;
    /* False when the run stopped at a failure. Files already published stay published and
     * the rest stay dirty: Save All is a prefix, never a transaction. */
    FoundryBool complete;
    uint8_t reserved[6];
} FoundryAuthorSaveAll;

typedef struct FoundryAuthorSaveEntry {
    FoundryStr path;
    FoundryDocument document;
    int32_t outcome;
    int32_t failure;
    FoundryBool durable;
    uint8_t reserved[7];
} FoundryAuthorSaveEntry;

/* One entry of the last operation's diagnostic snapshot. */
typedef struct FoundryAuthorDiagnostic {
    /* The workspace revision the operation ran at, so a client can tell a fresh diagnostic
     * from one it has already shown. */
    uint64_t revision;
    /* The package-relative source name, or the name of whatever else was being read. */
    FoundryStr file;
    FoundryStr message;
    /* The offending line, captured when the diagnostic was made. */
    FoundryStr source_line;
    /* The secondary message that explains the first. */
    FoundryStr note;
    FoundryStr note_file;
    uint32_t line;
    uint32_t column;
    /* How many bytes the caret run covers. At least one. */
    uint32_t length;
    /* FoundryAuthorSeverity. */
    int32_t severity;
    uint32_t note_line;
    uint32_t note_column;
    /* How many diagnostics this operation did not record because its cap was reached. The
     * same number on every entry: it describes the snapshot, not the entry. */
    uint32_t suppressed;
    FoundryBool has_note;
    uint8_t reserved[3];
} FoundryAuthorDiagnostic;

typedef struct FoundryAuthorBuildInfo {
    /* The workspace revision the build was made at. */
    uint64_t revision;
    FoundryStr package_name;
    uint64_t package_bytes;
    uint32_t package_version;
    uint32_t reserved;
} FoundryAuthorBuildInfo;

typedef struct FoundryAuthorPreviewInfo {
    /* The content generation the host published. */
    uint64_t content_generation;
    /* The workspace revision the previewed build was made at. */
    uint64_t build_revision;
    FoundryBuild build;
    /* FoundryAuthorPreviewOutcome. */
    int32_t outcome;
    /* Whether this host granted preview at all. Editing, saving and building work without
     * it. */
    FoundryBool available;
    uint8_t reserved[3];
} FoundryAuthorPreviewInfo;

/* One destination a host will let a build be written to. A client names a destination by
 * number and never by path. */
typedef struct FoundryAuthorExportInfo {
    FoundryStr name;
    uint32_t index;
    /* FoundryAuthorExportKind. */
    int32_t kind;
    FoundryBool has_assets;
    uint8_t reserved[7];
} FoundryAuthorExportInfo;

/* ABI v3 repeats v2 byte-for-byte and appends M14 mod management and game UI. */
typedef struct FoundryApi_v3 {
    /* Always 3, and `sizeof(FoundryApi_v3)` as the host built it. Both are redundant with
     * `get_api`, and both are here for the case the query cannot reach: a crash dump on a
     * player's machine, where the one thing worth knowing is whether the mod was built
     * against this header. Eight bytes, and every other answer involves asking the player to
     * reproduce something. */
    uint32_t version;
    uint32_t size;

    /* -- Results and logging ----------------------------------------------------------- */

    /* The name of a result code — "FOUNDRY_ERR_NOT_FOUND" — so a mod can log legibly without
     * shipping its own copy of the table and letting it go stale. Empty for a code this host
     * has never issued, which is the honest answer rather than an invented one. Always
     * available: it needs no subsystem. */
    FoundryStr (*result_name)(FoundryResult result);

    /* Writes one line to the engine's log, tagged with the mod's own scope. Available on a
     * host with no subsystems at all, deliberately: a mod refusing itself has to be able to
     * say why. */
    FoundryResult (*log_write)(FoundryMod self, FoundryLogLevel level, FoundryStr message);

    /* Walks the in-memory log ring, oldest first, from a cursor starting at
     * FOUNDRY_CURSOR_BEGIN. Returns FOUNDRY_END when there is nothing more. */
    FoundryResult (*log_next)(FoundryCursor *cursor, FoundryLogRecord *out);

    /* -- Content identity -------------------------------------------------------------- */

    /* Hashes a `namespace:name` string, validating its shape first — the same validation the
     * content compiler applies, so a string this refuses would never have compiled either.
     * `foundry_content_id` in this header hashes without validating; this is the checked
     * form, and needs no subsystem. */
    FoundryResult (*id_from_string)(FoundryStr text, FoundryContentId *out);

    /* The spelling of an id, borrowed from the package that supplied it. FOUNDRY_ERR_NOT_FOUND
     * when nothing loaded carries that id: a hash cannot be reversed, so an id nobody spells
     * has no name to give. */
    FoundryResult (*id_to_string)(FoundryContentId id, FoundryStr *out);

    /* The same spelling, copied into the caller's buffer, for a mod that needs the bytes past
     * the call. Writes `*needed` with the length whether or not it fitted and returns
     * FOUNDRY_ERR_LIMIT rather than truncating — silent truncation of a name is how a mod
     * ships with a bug nobody can see. `buffer` may be NULL when `capacity` is 0, which is
     * how a caller asks for the length alone. */
    FoundryResult (*id_copy_string)(FoundryContentId id, uint8_t *buffer, uint64_t capacity,
                                    uint64_t *needed);

    /* -- The frame --------------------------------------------------------------------- */

    /* The engine's frame counter, which is what a log line's `frame` stamp lines up with. */
    FoundryResult (*frame_index)(uint64_t *out);

    /* Wall-clock length of the previous frame. **Presentation only.** Simulation time is the
     * tick, never this: a mod that integrates motion against a wall clock has made its own
     * behaviour depend on how fast the machine is. */
    FoundryResult (*frame_delta_ns)(uint64_t *out);

    /* Total simulated time, which is an exact multiple of the tick and is therefore the same
     * number on every machine that ran the same ticks. */
    FoundryResult (*elapsed_ns)(uint64_t *out);

    /* The exact length of one simulation step. Nanoseconds rather than a rate in hertz,
     * because the engine's timestep is an exact rational and a rounded rate would not
     * reproduce it. */
    FoundryResult (*tick_delta_ns)(uint64_t *out);

    /* -- The profiler ------------------------------------------------------------------ */

    /* Opens a named timing span, so a mod's own work appears in the profiler beside the
     * engine's. Strictly nested, and every span a mod opens it must close. */
    FoundryResult (*scope_begin)(FoundryStr name);

    /* Closes the innermost span this mod opened. FOUNDRY_ERR_REFUSED when none is open,
     * rather than closing one the engine or the game opened. */
    FoundryResult (*scope_end)(void);

    /* -- Memory ------------------------------------------------------------------------ */

    /* Opens a named counter in the engine's memory report. The name is copied. */
    FoundryResult (*memory_counter_open)(FoundryMod self, FoundryStr name,
                                         FoundryMemoryCounter *out);

    /* Publishes a mod's own numbers into a counter it opened. */
    FoundryResult (*memory_counter_set)(FoundryMemoryCounter counter,
                                        const FoundryMemoryStats *stats);

    /* -- Content ----------------------------------------------------------------------- */

    /* Bumped whenever content changes under the program — a hot reload, a package added.
     * **The one signal a mod needs**: anything derived from content, including every record
     * handle and every borrowed string, is derived again when this moves. */
    FoundryResult (*content_generation)(uint64_t *out);

    /* The record a content id names, after every package has been merged and every override
     * applied. What a mod gets is the definition that *won*, which is the same one the game
     * sees — there is no privileged view. */
    FoundryResult (*content_find)(FoundryContentId id, FoundryRecord *out);

    /* Every record, in merge order. */
    FoundryResult (*content_next)(FoundryCursor *cursor, FoundryRecord *out);

    /* Every record of one schema, in merge order. How a mod finds "all the items" without
     * knowing what any package called them. */
    FoundryResult (*content_next_of_schema)(FoundrySchemaId schema, FoundryCursor *cursor,
                                            FoundryRecord *out);

    /* -- Reading a record -------------------------------------------------------------- */

    /*
     * A record is read by asking its schema what each field is and then calling the matching
     * reader. That is how a mod reads a record type it has never heard of — including one
     * another mod declared — and it is what the debug overlay's inspector already does.
     *
     * A field a record does not carry answers FOUNDRY_ERR_NOT_FOUND, which is different from
     * a field that is not in the schema at all (FOUNDRY_ERR_INVALID_ARGUMENT) and different
     * again from asking for it with the wrong reader (also INVALID_ARGUMENT). A record
     * written against an older version of its schema answers newer fields with their
     * declared defaults, which is what makes a schema able to grow.
     */

    /* A nested block has no identity of its own — that is what nested means — so `record_id`,
     * `record_name` and `record_package` answer FOUNDRY_ERR_NOT_FOUND for one. */
    FoundryResult (*record_id)(FoundryRecord record, FoundryContentId *out);
    FoundryResult (*record_name)(FoundryRecord record, FoundryStr *out);
    FoundryResult (*record_schema)(FoundryRecord record, FoundrySchemaId *out);
    FoundryResult (*record_package)(FoundryRecord record, FoundryPackage *out);

    FoundryResult (*record_field_count)(FoundryRecord record, uint32_t *out);
    FoundryResult (*record_field_index)(FoundryRecord record, FoundryStr name, uint32_t *out);
    FoundryResult (*record_field_name)(FoundryRecord record, uint32_t field, FoundryStr *out);
    FoundryResult (*record_field_type)(FoundryRecord record, uint32_t field,
                                       FoundryFieldType *out);
    /* Whether the record actually carries a value for the field, as opposed to the field
     * being absent. A missing optional field and a field set to its default are different
     * things, and collapsing them would make "this item drops nothing" and "this item's drop
     * was never specified" indistinguishable. */
    FoundryResult (*record_field_present)(FoundryRecord record, uint32_t field,
                                          FoundryBool *out);

    FoundryResult (*record_get_bool)(FoundryRecord record, uint32_t field, FoundryBool *out);
    /* Every signed integer field, widened. What the file stores is what the schema declared;
     * this is what covers all of them. */
    FoundryResult (*record_get_i64)(FoundryRecord record, uint32_t field, int64_t *out);
    FoundryResult (*record_get_u64)(FoundryRecord record, uint32_t field, uint64_t *out);
    FoundryResult (*record_get_f32)(FoundryRecord record, uint32_t field, float *out);
    /* Borrowed from the package's own bytes, and not NUL-terminated. */
    FoundryResult (*record_get_string)(FoundryRecord record, uint32_t field, FoundryStr *out);
    /* The second of the two calls in `_v1` that copy rather than borrow. Same rules as
     * `id_copy_string`: `needed` is always written, and too small is a refusal. */
    FoundryResult (*record_copy_string)(FoundryRecord record, uint32_t field, uint8_t *buffer,
                                        uint64_t capacity, uint64_t *needed);
    FoundryResult (*record_get_id)(FoundryRecord record, uint32_t field, FoundryContentId *out);

    /* An inline struct, as something that answers the same field calls one level down. This
     * composes to any depth and needs no path language invented for the boundary.
     *
     * The view it hands back is borrowed like everything else here, and it is borrowed from a
     * ring: it stays valid until enough further views have been opened to recycle its slot,
     * and a recycled one answers FOUNDRY_ERR_INVALID_HANDLE rather than reading whatever now
     * sits there. Reading a record never needs more than a few at once. */
    FoundryResult (*record_nested)(FoundryRecord record, uint32_t field, FoundryRecord *out);

    FoundryResult (*record_list_len)(FoundryRecord record, uint32_t field, uint32_t *out);
    FoundryResult (*record_list_get_i64)(FoundryRecord record, uint32_t field, uint32_t index,
                                         int64_t *out);
    FoundryResult (*record_list_get_f32)(FoundryRecord record, uint32_t field, uint32_t index,
                                         float *out);
    FoundryResult (*record_list_get_string)(FoundryRecord record, uint32_t field,
                                            uint32_t index, FoundryStr *out);
    FoundryResult (*record_list_get_id)(FoundryRecord record, uint32_t field, uint32_t index,
                                        FoundryContentId *out);
    FoundryResult (*record_list_nested)(FoundryRecord record, uint32_t field, uint32_t index,
                                        FoundryRecord *out);

    /* -- Packages ---------------------------------------------------------------------- */

    FoundryResult (*package_count)(uint32_t *out);
    /* Every loaded package, **in load order**, which is the order overrides were applied in
     * and therefore the only order worth walking them in. */
    FoundryResult (*package_next)(FoundryCursor *cursor, FoundryPackage *out);
    FoundryResult (*package_find)(FoundryContentId id, FoundryPackage *out);
    FoundryResult (*package_id)(FoundryPackage package, FoundryContentId *out);
    FoundryResult (*package_name)(FoundryPackage package, FoundryStr *out);
    FoundryResult (*package_version)(FoundryPackage package, uint32_t *out);
    /* Position in the load order. Zero is package zero — the engine's own content, loaded
     * through the same path a mod's is. */
    FoundryResult (*package_order)(FoundryPackage package, uint32_t *out);

    /* -- Schemas ----------------------------------------------------------------------- */

    FoundryResult (*schema_count)(uint32_t *out);
    FoundryResult (*schema_next)(FoundryCursor *cursor, FoundrySchema *out);
    FoundryResult (*schema_find)(FoundrySchemaId id, FoundrySchema *out);
    FoundryResult (*schema_id)(FoundrySchema schema, FoundrySchemaId *out);
    FoundryResult (*schema_version)(FoundrySchema schema, uint32_t *out);
    FoundryResult (*schema_field_count)(FoundrySchema schema, uint32_t *out);
    FoundryResult (*schema_field_name)(FoundrySchema schema, uint32_t field, FoundryStr *out);
    FoundryResult (*schema_field_type)(FoundrySchema schema, uint32_t field,
                                       FoundryFieldType *out);

    /* -- Assets ------------------------------------------------------------------------ */

    /* Loads an asset if it is not loaded, and adds a reference either way. **This is the one
     * reference count a mod owns**, and the one thing in `_v1` a mod must balance: an asset
     * acquired and never released stays in memory for the life of the process. */
    FoundryResult (*asset_acquire)(FoundryContentId id, FoundryAsset *out);
    FoundryResult (*asset_release)(FoundryAsset asset);
    /* Finds one already loaded, without acquiring it. */
    FoundryResult (*asset_find)(FoundryContentId id, FoundryAsset *out);
    FoundryResult (*asset_next)(FoundryCursor *cursor, FoundryAsset *out);
    FoundryResult (*asset_content_id)(FoundryAsset asset, FoundryContentId *out);
    FoundryResult (*asset_schema)(FoundryAsset asset, FoundrySchemaId *out);
    /* Zero means evictable, not freed — a real answer to "why is this still in memory". */
    FoundryResult (*asset_refcount)(FoundryAsset asset, uint32_t *out);

    /* -- Scene ------------------------------------------------------------------------- */

    /* Registers the in-memory half of a component whose schema the mod's content package
     * already declared. Registration is startup-only, like the engine's own component types. */
    FoundryResult (*world_register_component)(FoundryMod self,
                                              const FoundryComponentDesc *desc,
                                              FoundryComponentType *out);
    FoundryResult (*world_find_component_type)(FoundrySchemaId schema,
                                               FoundryComponentType *out);
    /* Registered types, in registration order. A changed registry invalidates the cursor. */
    FoundryResult (*world_component_type_next)(FoundryCursor *cursor,
                                                FoundryComponentType *out);
    FoundryResult (*world_component_type_schema)(FoundryComponentType type,
                                                  FoundrySchemaId *out);
    FoundryResult (*world_component_type_name)(FoundryComponentType type, FoundryStr *out);
    FoundryResult (*world_component_type_size)(FoundryComponentType type, uint32_t *out);
    FoundryResult (*world_component_type_alignment)(FoundryComponentType type, uint32_t *out);
    /* How many entities have one — the number a query over this type would visit, not a
     * count of registered types. */
    FoundryResult (*world_component_type_count)(FoundryComponentType type, uint32_t *out);
    /* Whether a save carries it, which is also whether `world_read_component` can show it.
     * False for a type registered through `world_register_component`: raw C storage has no
     * serialized form the engine could invent for it. */
    FoundryResult (*world_component_type_savable)(FoundryComponentType type,
                                                   FoundryBool *out);

    FoundryResult (*world_create_entity)(FoundryEntity *out);
    FoundryResult (*world_destroy_entity)(FoundryEntity entity);
    FoundryResult (*world_contains)(FoundryEntity entity, FoundryBool *out);
    FoundryResult (*world_entity_count)(uint32_t *out);
    /* Live entities, in slot-index order. A structural change invalidates the cursor. */
    FoundryResult (*world_next_entity)(FoundryCursor *cursor, FoundryEntity *out);

    /* `initial` is either NULL with zero size (construct or zero initialize), or exactly
     * the registered component size. Its bytes are copied before this call returns. */
    FoundryResult (*world_add_component)(FoundryEntity entity, FoundryComponentType type,
                                         const void *initial, uint32_t initial_size);
    FoundryResult (*world_remove_component)(FoundryEntity entity, FoundryComponentType type);
    FoundryResult (*world_has_component)(FoundryEntity entity, FoundryComponentType type,
                                         FoundryBool *out);

    FoundryResult (*world_register_system)(FoundryMod self, const FoundrySystemDesc *desc);
    /* Opens a query over one or more component types. The returned cursor names the query
     * until it ends, is recycled, or the world changes shape. A type the world does not
     * know is FOUNDRY_ERR_INVALID_HANDLE rather than a walk that quietly matches nothing.
     *
     * Iteration is driven by the FIRST named type, so name the most selective one first. */
    FoundryResult (*world_query_begin)(const FoundryComponentType *types, uint32_t count,
                                       FoundryCursor *out);
    FoundryResult (*world_query_next)(FoundryCursor *cursor, FoundryEntity *out);

    /* `entity_template` rather than `template`, which is a C++ keyword: this header has to
     * compile as C++ too, and a parameter name is documentation rather than ABI. */
    FoundryResult (*world_spawn)(FoundryContentId entity_template, FoundryEntity *out);
    FoundryResult (*world_spawn_scene)(FoundryContentId scene, uint32_t *out);
    /* Schema-described data for any savable component, read through the type's own
     * serializer rather than by casting its bytes — so it works for a type this build was
     * never compiled against. FOUNDRY_ERR_UNSUPPORTED for a type with no serializer, which
     * today means every type registered through `world_register_component`.
     *
     * The record is borrowed FOR THE CURRENT FRAME ONLY, and is the one borrow at this
     * boundary with that lifetime: it is serialized into the frame arena rather than read
     * out of a loaded package. Using it on a later frame is FOUNDRY_ERR_INVALID_HANDLE. */
    FoundryResult (*world_read_component)(FoundryEntity entity, FoundryComponentType type,
                                          FoundryRecord *out);
    /* The one raw-storage fast path: only the mod that registered `type` receives it, and
     * the pointer is invalid after the next structural world mutation. A marker type — one
     * registered with size zero — yields NULL and a size of zero, which is FOUNDRY_OK. */
    FoundryResult (*world_component_bytes)(FoundryMod self, FoundryEntity entity,
                                           FoundryComponentType type, void **out,
                                           uint32_t *size);

    /* -- Render2d --------------------------------------------------------------------- */

    FoundryResult (*render_texture_of_asset)(FoundryAsset asset, FoundryTexture *out);
    FoundryResult (*render_destroy_texture)(FoundryTexture texture);
    FoundryResult (*render_draw_sprite)(const FoundryRenderSprite *sprite);
    FoundryResult (*render_draw_text)(const FoundryRenderFont *font, FoundryStr text,
                                      const FoundryRenderTextOptions *options);
    FoundryResult (*render_add_view)(const FoundryRenderViewDesc *desc, FoundryView *out);
    FoundryResult (*render_select_view)(FoundryView view);
    FoundryResult (*render_camera_get)(FoundryRenderCamera *out);
    FoundryResult (*render_camera_set)(const FoundryRenderCamera *camera);
    FoundryResult (*render_world_to_screen)(FoundryRenderVec2 world, FoundryRenderVec2 *out);
    FoundryResult (*render_screen_to_world)(FoundryRenderVec2 screen, FoundryRenderVec2 *out);
    FoundryResult (*render_stats)(FoundryRenderStats *out);

    /* -- UI --------------------------------------------------------------------------- */

    FoundryResult (*ui_begin)(const FoundryUiRect *viewport);
    FoundryResult (*ui_end)(void);
    FoundryResult (*ui_push_id)(FoundryUiId id);
    FoundryResult (*ui_pop_id)(void);
    FoundryResult (*ui_begin_panel)(FoundryUiId id, const FoundryUiRect *bounds);
    FoundryResult (*ui_end_panel)(void);
    FoundryResult (*ui_begin_row)(FoundryUiId id, float height);
    FoundryResult (*ui_end_row)(void);
    FoundryResult (*ui_begin_scroll)(FoundryUiId id, const FoundryUiRect *bounds, float content);
    FoundryResult (*ui_end_scroll)(void);
    FoundryResult (*ui_label)(FoundryStr text);
    FoundryResult (*ui_button)(FoundryUiId id, FoundryStr text, FoundryBool *out);
    FoundryResult (*ui_checkbox)(FoundryUiId id, FoundryStr text, FoundryBool *checked,
                                 FoundryBool *changed);
    FoundryResult (*ui_slider)(FoundryUiId id, FoundryStr text, float *value, float min, float max,
                               FoundryBool *changed);
    FoundryResult (*ui_slider_int)(FoundryUiId id, FoundryStr text, int32_t *value, int32_t min,
                                   int32_t max, FoundryBool *changed);
    FoundryResult (*ui_separator)(void);
    FoundryResult (*ui_spacer)(float size);
    FoundryResult (*ui_collapsing_header)(FoundryUiId id, FoundryStr text, FoundryBool *open);
    FoundryResult (*ui_text_field)(FoundryUiId id, uint8_t *buffer, uint64_t capacity,
                                   uint64_t *length, FoundryBool *changed);
    FoundryResult (*ui_plot)(const float *samples, uint64_t count,
                             const FoundryUiPlotOptions *options);
    FoundryResult (*ui_style_get)(FoundryUiStyle *out);
    FoundryResult (*ui_style_set)(const FoundryUiStyle *style);
    FoundryResult (*ui_wants_keyboard)(FoundryBool *out);
    FoundryResult (*ui_wants_pointer)(FoundryBool *out);

    /* -- Audio ------------------------------------------------------------------------ */

    FoundryResult (*audio_play)(FoundryContentId id, float gain, float pan, float pitch,
                                FoundryBool looping, FoundryVoice *out);
    FoundryResult (*audio_stop)(FoundryVoice voice);
    FoundryResult (*audio_set_gain)(FoundryVoice voice, float gain);
    FoundryResult (*audio_set_pan)(FoundryVoice voice, float pan);
    FoundryResult (*audio_set_pitch)(FoundryVoice voice, float pitch);
    FoundryResult (*audio_set_master_gain)(float gain);

    /* -- Physics2d -------------------------------------------------------------------- */

    FoundryResult (*physics_create_body)(const FoundryPhysicsBodyDesc *desc, FoundryBody *out);
    FoundryResult (*physics_destroy_body)(FoundryBody body);
    FoundryResult (*physics_move_body)(FoundryBody body, FoundryPhysicsVec2 motion,
                                       FoundryPhysicsHit *hits, uint32_t capacity,
                                       FoundryPhysicsMoveResult *out);
    FoundryResult (*physics_query_point)(FoundryPhysicsVec2 point, uint32_t mask,
                                         FoundryPhysicsQueryHit *hits, uint32_t capacity,
                                         uint32_t *count, uint32_t *total);
    FoundryResult (*physics_query_aabb)(FoundryPhysicsVec2 min, FoundryPhysicsVec2 max,
                                        uint32_t mask, FoundryPhysicsQueryHit *hits,
                                        uint32_t capacity, uint32_t *count, uint32_t *total);
    FoundryResult (*physics_query_ray)(FoundryPhysicsVec2 from, FoundryPhysicsVec2 to,
                                       uint32_t mask, FoundryPhysicsHit *hits, uint32_t capacity,
                                       uint32_t *count, uint32_t *total);
    FoundryResult (*physics_body_contacts)(FoundryBody body, FoundryPhysicsQueryHit *hits,
                                           uint32_t capacity, uint32_t *count, uint32_t *total);
    /* Copies one `foundry:script` payload made by the host's exact built-in source
     * loader. `needed` and `revision` are required and are written for a valid asset
     * even when capacity is too small; that case returns FOUNDRY_ERR_LIMIT and copies
     * nothing. `(NULL, 0)` is the sizing probe. A successful copy has exactly `needed`
     * bytes and no terminator. Balance the asset reference with `asset_release`.
     *
     * A stale handle is FOUNDRY_ERR_INVALID_HANDLE. Another asset kind or loader is
     * FOUNDRY_ERR_UNSUPPORTED. An absent engine or source loader is
     * FOUNDRY_ERR_UNAVAILABLE. */
    FoundryResult (*script_source_copy)(FoundryAsset asset, uint8_t *buffer,
                                        uint64_t capacity, uint64_t *needed,
                                        uint64_t *revision);

    /* -- Mod management (v3) ---------------------------------------------------------- */

    /*
     * What a player has installed and chosen, answered when the host supplied its mod set.
     * A host that did not answers FOUNDRY_ERR_UNAVAILABLE to every call here.
     *
     * **Nothing here changes the running game.** A selection applies at the next start
     * (ADR-0040): this session keeps the packages it started with, which is what `loaded`
     * reports, while everything named `pending` describes the next start.
     *
     * Every walk's cursor is refused with FOUNDRY_ERR_INVALID_ARGUMENT after a successful
     * change, and every borrowed string lasts until one. Start the walk again.
     */

    /* Every copy of every package found, duplicates included: each folder the host searches,
     * in the host's order, and each folder's packages sorted by file name. */
    FoundryResult (*mods_installed_next)(FoundryCursor *cursor, FoundryModInfo *out);
    /* The player's list, in the player's order, which is the order `mods_move` edits. The
     * next start loads it in this order wherever dependencies allow. */
    FoundryResult (*mods_pending_next)(FoundryCursor *cursor, FoundryModPending *out);
    /* The dependencies of `package`, in its manifest's order. Asked of the copy the next start
     * would load, or of the first copy found when none would. FOUNDRY_ERR_NOT_FOUND when no
     * copy is installed. */
    FoundryResult (*mods_requirement_next)(FoundryContentId package, FoundryCursor *cursor,
                                           FoundryModRequirement *out);
    /* Every record `package` provides that another package in the pending order provides
     * too, sorted by the record's spelling. `package` won when it is `winner`. Nothing, not
     * an error, for a package that would not load. */
    FoundryResult (*mods_conflict_next)(FoundryContentId package, FoundryCursor *cursor,
                                        FoundryModConflict *out);
    /* Every package in the pending order that provides `record`, in load order; the last is
     * the winner. Nothing for a record no package provides. */
    FoundryResult (*mods_provider_next)(FoundryContentId record, FoundryCursor *cursor,
                                        FoundryModProvider *out);
    /* Every profile, by key, including ones whose files cannot be used. */
    FoundryResult (*mods_profile_next)(FoundryCursor *cursor, FoundryModProfile *out);
    FoundryResult (*mods_profile_active)(FoundryModProfileState *out);

    /*
     * Changes. **Each one answers FOUNDRY_ERR_REFUSED unless the host granted writes** when
     * it supplied the set. A host that shows its own mod screen grants them; one without a
     * screen has no reason to. The grant is the host's, made once, and not per mod.
     *
     * Consent to run a package's native code is not here and never will be: it is the
     * player's, given on the host's own screen, and no code can grant it to itself.
     */

    /* Enables a package at the end of the player's list, or removes it from the list. Either
     * is a no-op when already so. A required package is FOUNDRY_ERR_REFUSED, and enabling an
     * id that no installed package or profile has ever named is FOUNDRY_ERR_NOT_FOUND. */
    FoundryResult (*mods_set_enabled)(FoundryContentId id, FoundryBool enabled);
    /* Moves an enabled package to index `to` of the player's list, clamped to its end. Any
     * index is accepted: `pending_position` shows where dependencies let it land.
     * FOUNDRY_ERR_NOT_FOUND when the player has not enabled it. */
    FoundryResult (*mods_move)(FoundryContentId id, uint32_t to);
    /* Discards every pending change, the pending profile included. */
    FoundryResult (*mods_revert)(void);
    /* Writes the pending selection into the pending profile and makes it the one the next
     * start uses. FOUNDRY_ERR_UNAVAILABLE when the host keeps no profiles.
     * FOUNDRY_ERR_INTERNAL when the profile was written but the host could not record that
     * the next start should use it. */
    FoundryResult (*mods_apply)(void);
    /* Profiles. A name is 1 to 64 bytes of UTF-8 without control characters, or
     * FOUNDRY_ERR_INVALID_ARGUMENT. Create and copy write at once, under the smallest
     * unused key, select nothing, and answer FOUNDRY_ERR_LIMIT past 64 profiles. A copy of
     * the pending profile includes its unapplied changes. */
    FoundryResult (*mods_profile_create)(FoundryStr name, uint32_t *out);
    FoundryResult (*mods_profile_copy)(uint32_t source, FoundryStr name, uint32_t *out);
    /* Written at once. */
    FoundryResult (*mods_profile_rename)(uint32_t key, FoundryStr name);
    /* FOUNDRY_ERR_REFUSED for the saved or the pending profile, so the last one never goes. */
    FoundryResult (*mods_profile_delete)(uint32_t key);
    /* Makes `key` the pending profile and its list the pending list, dropping unapplied
     * changes. FOUNDRY_ERR_REFUSED for a profile whose file cannot be used. */
    FoundryResult (*mods_profile_select)(uint32_t key);

    /* -- Content themes and the game widget set (v3) ------------------------------------ */

    /*
     * A theme is content: a `foundry:ui_theme` record naming an atlas, a font, sizes,
     * colours, nine-slice patches and named icons. Any package may override it.
     *
     * Resolving one returns a handle the host owns, with the theme's textures held. There is
     * no release: the host keeps up to 16 at once and lets them all go when
     * `content_generation` moves, after which each handle is FOUNDRY_ERR_INVALID_HANDLE and
     * the theme stack is emptied. Resolve again then; the same id returns the same handle
     * until it does.
     *
     * FOUNDRY_ERR_NOT_FOUND for an id no package provides, and FOUNDRY_ERR_REFUSED for a
     * record of another schema or a theme whose fields fail validation, which the host's log
     * names. FOUNDRY_ERR_REFUSED inside a frame.
     */
    FoundryResult (*ui_theme_resolve)(FoundryContentId id, FoundryTheme *out);
    /* Makes a theme's style and skin the context's for the frames that follow, up to 8
     * deep; `ui_theme_pop` restores what was there. **Only between frames**: one frame is
     * drawn with one font and one atlas, so both answer FOUNDRY_ERR_REFUSED inside one. */
    FoundryResult (*ui_theme_push)(FoundryTheme theme);
    FoundryResult (*ui_theme_pop)(void);
    /* Everything described inside is drawn faded and takes no hover, press or focus, while
     * still keeping the pointer from reaching the game. Nests. `ui_end` closes any left
     * open and answers FOUNDRY_ERR_REFUSED. */
    FoundryResult (*ui_begin_disabled)(void);
    FoundryResult (*ui_end_disabled)(void);
    /* The part of the current region not yet used: `x` and `y` are where the next widget
     * goes. How a caller finds where the rows of a reorder list begin. */
    FoundryResult (*ui_region_remaining)(FoundryUiRect *out);
    /* A row of tabs. `*selected` is the tab drawn selected on the way in, below `count`, and
     * the one to draw next frame on the way out. At most 256. A tab's identity is `id` and
     * its index, never its label. */
    FoundryResult (*ui_tabs)(FoundryUiId id, const FoundryStr *labels, uint32_t count,
                             uint32_t *selected);
    /* A full-width row that knows whether it is selected. `*clicked` on a completed click. */
    FoundryResult (*ui_selectable)(FoundryUiId id, FoundryStr text, FoundryBool selected,
                                   FoundryBool *clicked);
    /* Reorder grips over `count` rows the caller has already described in a vertical
     * region, each one line high and separated by the style's spacing. `bounds` covers them
     * all, from where the first began. Dragging a grip draws an insertion line, may leave the
     * list, and completes a move on release. */
    FoundryResult (*ui_reorder_list)(FoundryUiId id, const FoundryUiRect *bounds,
                                     uint32_t count, FoundryUiReorderMove *out);
    /* A button that moves row `index` of `count` one way. It draws disabled, and never
     * completes a move, when that move is impossible. */
    FoundryResult (*ui_reorder_button)(FoundryUiId id, FoundryStr text, uint32_t index,
                                       uint32_t count, FoundryUiReorderDirection direction,
                                       FoundryUiReorderMove *out);
    /* The pushed theme's icon called `name`, drawn at `size`. `*found` is false for a name
     * the theme lacks, and the space is kept anyway, so an absent optional icon moves no
     * column after it. Both icon and image answer FOUNDRY_ERR_REFUSED in a frame with no
     * theme pushed around it: an atlas is only ever the pushed theme's. */
    FoundryResult (*ui_icon)(FoundryStr name, FoundryUiVec2 size, FoundryUiColor tint,
                             FoundryBool *found);
    /* A region of the pushed theme's atlas, drawn at `size`. */
    FoundryResult (*ui_image)(const FoundryUiImageSource *source, FoundryUiVec2 size,
                              FoundryUiColor tint);
} FoundryApi_v3;

/* ABI v4 repeats v3 byte-for-byte and appends M15 authoring (ADR-0042). */
typedef struct FoundryApi_v4 {
    /* Always 4, and `sizeof(FoundryApi_v4)` as the host built it. Both are redundant with
     * `get_api`, and both are here for the case the query cannot reach: a crash dump on a
     * player's machine, where the one thing worth knowing is whether the mod was built
     * against this header. Eight bytes, and every other answer involves asking the player to
     * reproduce something. */
    uint32_t version;
    uint32_t size;

    /* -- Results and logging ----------------------------------------------------------- */

    /* The name of a result code — "FOUNDRY_ERR_NOT_FOUND" — so a mod can log legibly without
     * shipping its own copy of the table and letting it go stale. Empty for a code this host
     * has never issued, which is the honest answer rather than an invented one. Always
     * available: it needs no subsystem. */
    FoundryStr (*result_name)(FoundryResult result);

    /* Writes one line to the engine's log, tagged with the mod's own scope. Available on a
     * host with no subsystems at all, deliberately: a mod refusing itself has to be able to
     * say why. */
    FoundryResult (*log_write)(FoundryMod self, FoundryLogLevel level, FoundryStr message);

    /* Walks the in-memory log ring, oldest first, from a cursor starting at
     * FOUNDRY_CURSOR_BEGIN. Returns FOUNDRY_END when there is nothing more. */
    FoundryResult (*log_next)(FoundryCursor *cursor, FoundryLogRecord *out);

    /* -- Content identity -------------------------------------------------------------- */

    /* Hashes a `namespace:name` string, validating its shape first — the same validation the
     * content compiler applies, so a string this refuses would never have compiled either.
     * `foundry_content_id` in this header hashes without validating; this is the checked
     * form, and needs no subsystem. */
    FoundryResult (*id_from_string)(FoundryStr text, FoundryContentId *out);

    /* The spelling of an id, borrowed from the package that supplied it. FOUNDRY_ERR_NOT_FOUND
     * when nothing loaded carries that id: a hash cannot be reversed, so an id nobody spells
     * has no name to give. */
    FoundryResult (*id_to_string)(FoundryContentId id, FoundryStr *out);

    /* The same spelling, copied into the caller's buffer, for a mod that needs the bytes past
     * the call. Writes `*needed` with the length whether or not it fitted and returns
     * FOUNDRY_ERR_LIMIT rather than truncating — silent truncation of a name is how a mod
     * ships with a bug nobody can see. `buffer` may be NULL when `capacity` is 0, which is
     * how a caller asks for the length alone. */
    FoundryResult (*id_copy_string)(FoundryContentId id, uint8_t *buffer, uint64_t capacity,
                                    uint64_t *needed);

    /* -- The frame --------------------------------------------------------------------- */

    /* The engine's frame counter, which is what a log line's `frame` stamp lines up with. */
    FoundryResult (*frame_index)(uint64_t *out);

    /* Wall-clock length of the previous frame. **Presentation only.** Simulation time is the
     * tick, never this: a mod that integrates motion against a wall clock has made its own
     * behaviour depend on how fast the machine is. */
    FoundryResult (*frame_delta_ns)(uint64_t *out);

    /* Total simulated time, which is an exact multiple of the tick and is therefore the same
     * number on every machine that ran the same ticks. */
    FoundryResult (*elapsed_ns)(uint64_t *out);

    /* The exact length of one simulation step. Nanoseconds rather than a rate in hertz,
     * because the engine's timestep is an exact rational and a rounded rate would not
     * reproduce it. */
    FoundryResult (*tick_delta_ns)(uint64_t *out);

    /* -- The profiler ------------------------------------------------------------------ */

    /* Opens a named timing span, so a mod's own work appears in the profiler beside the
     * engine's. Strictly nested, and every span a mod opens it must close. */
    FoundryResult (*scope_begin)(FoundryStr name);

    /* Closes the innermost span this mod opened. FOUNDRY_ERR_REFUSED when none is open,
     * rather than closing one the engine or the game opened. */
    FoundryResult (*scope_end)(void);

    /* -- Memory ------------------------------------------------------------------------ */

    /* Opens a named counter in the engine's memory report. The name is copied. */
    FoundryResult (*memory_counter_open)(FoundryMod self, FoundryStr name,
                                         FoundryMemoryCounter *out);

    /* Publishes a mod's own numbers into a counter it opened. */
    FoundryResult (*memory_counter_set)(FoundryMemoryCounter counter,
                                        const FoundryMemoryStats *stats);

    /* -- Content ----------------------------------------------------------------------- */

    /* Bumped whenever content changes under the program — a hot reload, a package added.
     * **The one signal a mod needs**: anything derived from content, including every record
     * handle and every borrowed string, is derived again when this moves. */
    FoundryResult (*content_generation)(uint64_t *out);

    /* The record a content id names, after every package has been merged and every override
     * applied. What a mod gets is the definition that *won*, which is the same one the game
     * sees — there is no privileged view. */
    FoundryResult (*content_find)(FoundryContentId id, FoundryRecord *out);

    /* Every record, in merge order. */
    FoundryResult (*content_next)(FoundryCursor *cursor, FoundryRecord *out);

    /* Every record of one schema, in merge order. How a mod finds "all the items" without
     * knowing what any package called them. */
    FoundryResult (*content_next_of_schema)(FoundrySchemaId schema, FoundryCursor *cursor,
                                            FoundryRecord *out);

    /* -- Reading a record -------------------------------------------------------------- */

    /*
     * A record is read by asking its schema what each field is and then calling the matching
     * reader. That is how a mod reads a record type it has never heard of — including one
     * another mod declared — and it is what the debug overlay's inspector already does.
     *
     * A field a record does not carry answers FOUNDRY_ERR_NOT_FOUND, which is different from
     * a field that is not in the schema at all (FOUNDRY_ERR_INVALID_ARGUMENT) and different
     * again from asking for it with the wrong reader (also INVALID_ARGUMENT). A record
     * written against an older version of its schema answers newer fields with their
     * declared defaults, which is what makes a schema able to grow.
     */

    /* A nested block has no identity of its own — that is what nested means — so `record_id`,
     * `record_name` and `record_package` answer FOUNDRY_ERR_NOT_FOUND for one. */
    FoundryResult (*record_id)(FoundryRecord record, FoundryContentId *out);
    FoundryResult (*record_name)(FoundryRecord record, FoundryStr *out);
    FoundryResult (*record_schema)(FoundryRecord record, FoundrySchemaId *out);
    FoundryResult (*record_package)(FoundryRecord record, FoundryPackage *out);

    FoundryResult (*record_field_count)(FoundryRecord record, uint32_t *out);
    FoundryResult (*record_field_index)(FoundryRecord record, FoundryStr name, uint32_t *out);
    FoundryResult (*record_field_name)(FoundryRecord record, uint32_t field, FoundryStr *out);
    FoundryResult (*record_field_type)(FoundryRecord record, uint32_t field,
                                       FoundryFieldType *out);
    /* Whether the record actually carries a value for the field, as opposed to the field
     * being absent. A missing optional field and a field set to its default are different
     * things, and collapsing them would make "this item drops nothing" and "this item's drop
     * was never specified" indistinguishable. */
    FoundryResult (*record_field_present)(FoundryRecord record, uint32_t field,
                                          FoundryBool *out);

    FoundryResult (*record_get_bool)(FoundryRecord record, uint32_t field, FoundryBool *out);
    /* Every signed integer field, widened. What the file stores is what the schema declared;
     * this is what covers all of them. */
    FoundryResult (*record_get_i64)(FoundryRecord record, uint32_t field, int64_t *out);
    FoundryResult (*record_get_u64)(FoundryRecord record, uint32_t field, uint64_t *out);
    FoundryResult (*record_get_f32)(FoundryRecord record, uint32_t field, float *out);
    /* Borrowed from the package's own bytes, and not NUL-terminated. */
    FoundryResult (*record_get_string)(FoundryRecord record, uint32_t field, FoundryStr *out);
    /* The second of the two calls in `_v1` that copy rather than borrow. Same rules as
     * `id_copy_string`: `needed` is always written, and too small is a refusal. */
    FoundryResult (*record_copy_string)(FoundryRecord record, uint32_t field, uint8_t *buffer,
                                        uint64_t capacity, uint64_t *needed);
    FoundryResult (*record_get_id)(FoundryRecord record, uint32_t field, FoundryContentId *out);

    /* An inline struct, as something that answers the same field calls one level down. This
     * composes to any depth and needs no path language invented for the boundary.
     *
     * The view it hands back is borrowed like everything else here, and it is borrowed from a
     * ring: it stays valid until enough further views have been opened to recycle its slot,
     * and a recycled one answers FOUNDRY_ERR_INVALID_HANDLE rather than reading whatever now
     * sits there. Reading a record never needs more than a few at once. */
    FoundryResult (*record_nested)(FoundryRecord record, uint32_t field, FoundryRecord *out);

    FoundryResult (*record_list_len)(FoundryRecord record, uint32_t field, uint32_t *out);
    FoundryResult (*record_list_get_i64)(FoundryRecord record, uint32_t field, uint32_t index,
                                         int64_t *out);
    FoundryResult (*record_list_get_f32)(FoundryRecord record, uint32_t field, uint32_t index,
                                         float *out);
    FoundryResult (*record_list_get_string)(FoundryRecord record, uint32_t field,
                                            uint32_t index, FoundryStr *out);
    FoundryResult (*record_list_get_id)(FoundryRecord record, uint32_t field, uint32_t index,
                                        FoundryContentId *out);
    FoundryResult (*record_list_nested)(FoundryRecord record, uint32_t field, uint32_t index,
                                        FoundryRecord *out);

    /* -- Packages ---------------------------------------------------------------------- */

    FoundryResult (*package_count)(uint32_t *out);
    /* Every loaded package, **in load order**, which is the order overrides were applied in
     * and therefore the only order worth walking them in. */
    FoundryResult (*package_next)(FoundryCursor *cursor, FoundryPackage *out);
    FoundryResult (*package_find)(FoundryContentId id, FoundryPackage *out);
    FoundryResult (*package_id)(FoundryPackage package, FoundryContentId *out);
    FoundryResult (*package_name)(FoundryPackage package, FoundryStr *out);
    FoundryResult (*package_version)(FoundryPackage package, uint32_t *out);
    /* Position in the load order. Zero is package zero — the engine's own content, loaded
     * through the same path a mod's is. */
    FoundryResult (*package_order)(FoundryPackage package, uint32_t *out);

    /* -- Schemas ----------------------------------------------------------------------- */

    FoundryResult (*schema_count)(uint32_t *out);
    FoundryResult (*schema_next)(FoundryCursor *cursor, FoundrySchema *out);
    FoundryResult (*schema_find)(FoundrySchemaId id, FoundrySchema *out);
    FoundryResult (*schema_id)(FoundrySchema schema, FoundrySchemaId *out);
    FoundryResult (*schema_version)(FoundrySchema schema, uint32_t *out);
    FoundryResult (*schema_field_count)(FoundrySchema schema, uint32_t *out);
    FoundryResult (*schema_field_name)(FoundrySchema schema, uint32_t field, FoundryStr *out);
    FoundryResult (*schema_field_type)(FoundrySchema schema, uint32_t field,
                                       FoundryFieldType *out);

    /* -- Assets ------------------------------------------------------------------------ */

    /* Loads an asset if it is not loaded, and adds a reference either way. **This is the one
     * reference count a mod owns**, and the one thing in `_v1` a mod must balance: an asset
     * acquired and never released stays in memory for the life of the process. */
    FoundryResult (*asset_acquire)(FoundryContentId id, FoundryAsset *out);
    FoundryResult (*asset_release)(FoundryAsset asset);
    /* Finds one already loaded, without acquiring it. */
    FoundryResult (*asset_find)(FoundryContentId id, FoundryAsset *out);
    FoundryResult (*asset_next)(FoundryCursor *cursor, FoundryAsset *out);
    FoundryResult (*asset_content_id)(FoundryAsset asset, FoundryContentId *out);
    FoundryResult (*asset_schema)(FoundryAsset asset, FoundrySchemaId *out);
    /* Zero means evictable, not freed — a real answer to "why is this still in memory". */
    FoundryResult (*asset_refcount)(FoundryAsset asset, uint32_t *out);

    /* -- Scene ------------------------------------------------------------------------- */

    /* Registers the in-memory half of a component whose schema the mod's content package
     * already declared. Registration is startup-only, like the engine's own component types. */
    FoundryResult (*world_register_component)(FoundryMod self,
                                              const FoundryComponentDesc *desc,
                                              FoundryComponentType *out);
    FoundryResult (*world_find_component_type)(FoundrySchemaId schema,
                                               FoundryComponentType *out);
    /* Registered types, in registration order. A changed registry invalidates the cursor. */
    FoundryResult (*world_component_type_next)(FoundryCursor *cursor,
                                                FoundryComponentType *out);
    FoundryResult (*world_component_type_schema)(FoundryComponentType type,
                                                  FoundrySchemaId *out);
    FoundryResult (*world_component_type_name)(FoundryComponentType type, FoundryStr *out);
    FoundryResult (*world_component_type_size)(FoundryComponentType type, uint32_t *out);
    FoundryResult (*world_component_type_alignment)(FoundryComponentType type, uint32_t *out);
    /* How many entities have one — the number a query over this type would visit, not a
     * count of registered types. */
    FoundryResult (*world_component_type_count)(FoundryComponentType type, uint32_t *out);
    /* Whether a save carries it, which is also whether `world_read_component` can show it.
     * False for a type registered through `world_register_component`: raw C storage has no
     * serialized form the engine could invent for it. */
    FoundryResult (*world_component_type_savable)(FoundryComponentType type,
                                                   FoundryBool *out);

    FoundryResult (*world_create_entity)(FoundryEntity *out);
    FoundryResult (*world_destroy_entity)(FoundryEntity entity);
    FoundryResult (*world_contains)(FoundryEntity entity, FoundryBool *out);
    FoundryResult (*world_entity_count)(uint32_t *out);
    /* Live entities, in slot-index order. A structural change invalidates the cursor. */
    FoundryResult (*world_next_entity)(FoundryCursor *cursor, FoundryEntity *out);

    /* `initial` is either NULL with zero size (construct or zero initialize), or exactly
     * the registered component size. Its bytes are copied before this call returns. */
    FoundryResult (*world_add_component)(FoundryEntity entity, FoundryComponentType type,
                                         const void *initial, uint32_t initial_size);
    FoundryResult (*world_remove_component)(FoundryEntity entity, FoundryComponentType type);
    FoundryResult (*world_has_component)(FoundryEntity entity, FoundryComponentType type,
                                         FoundryBool *out);

    FoundryResult (*world_register_system)(FoundryMod self, const FoundrySystemDesc *desc);
    /* Opens a query over one or more component types. The returned cursor names the query
     * until it ends, is recycled, or the world changes shape. A type the world does not
     * know is FOUNDRY_ERR_INVALID_HANDLE rather than a walk that quietly matches nothing.
     *
     * Iteration is driven by the FIRST named type, so name the most selective one first. */
    FoundryResult (*world_query_begin)(const FoundryComponentType *types, uint32_t count,
                                       FoundryCursor *out);
    FoundryResult (*world_query_next)(FoundryCursor *cursor, FoundryEntity *out);

    /* `entity_template` rather than `template`, which is a C++ keyword: this header has to
     * compile as C++ too, and a parameter name is documentation rather than ABI. */
    FoundryResult (*world_spawn)(FoundryContentId entity_template, FoundryEntity *out);
    FoundryResult (*world_spawn_scene)(FoundryContentId scene, uint32_t *out);
    /* Schema-described data for any savable component, read through the type's own
     * serializer rather than by casting its bytes — so it works for a type this build was
     * never compiled against. FOUNDRY_ERR_UNSUPPORTED for a type with no serializer, which
     * today means every type registered through `world_register_component`.
     *
     * The record is borrowed FOR THE CURRENT FRAME ONLY, and is the one borrow at this
     * boundary with that lifetime: it is serialized into the frame arena rather than read
     * out of a loaded package. Using it on a later frame is FOUNDRY_ERR_INVALID_HANDLE. */
    FoundryResult (*world_read_component)(FoundryEntity entity, FoundryComponentType type,
                                          FoundryRecord *out);
    /* The one raw-storage fast path: only the mod that registered `type` receives it, and
     * the pointer is invalid after the next structural world mutation. A marker type — one
     * registered with size zero — yields NULL and a size of zero, which is FOUNDRY_OK. */
    FoundryResult (*world_component_bytes)(FoundryMod self, FoundryEntity entity,
                                           FoundryComponentType type, void **out,
                                           uint32_t *size);

    /* -- Render2d --------------------------------------------------------------------- */

    FoundryResult (*render_texture_of_asset)(FoundryAsset asset, FoundryTexture *out);
    FoundryResult (*render_destroy_texture)(FoundryTexture texture);
    FoundryResult (*render_draw_sprite)(const FoundryRenderSprite *sprite);
    FoundryResult (*render_draw_text)(const FoundryRenderFont *font, FoundryStr text,
                                      const FoundryRenderTextOptions *options);
    FoundryResult (*render_add_view)(const FoundryRenderViewDesc *desc, FoundryView *out);
    FoundryResult (*render_select_view)(FoundryView view);
    FoundryResult (*render_camera_get)(FoundryRenderCamera *out);
    FoundryResult (*render_camera_set)(const FoundryRenderCamera *camera);
    FoundryResult (*render_world_to_screen)(FoundryRenderVec2 world, FoundryRenderVec2 *out);
    FoundryResult (*render_screen_to_world)(FoundryRenderVec2 screen, FoundryRenderVec2 *out);
    FoundryResult (*render_stats)(FoundryRenderStats *out);

    /* -- UI --------------------------------------------------------------------------- */

    FoundryResult (*ui_begin)(const FoundryUiRect *viewport);
    FoundryResult (*ui_end)(void);
    FoundryResult (*ui_push_id)(FoundryUiId id);
    FoundryResult (*ui_pop_id)(void);
    FoundryResult (*ui_begin_panel)(FoundryUiId id, const FoundryUiRect *bounds);
    FoundryResult (*ui_end_panel)(void);
    FoundryResult (*ui_begin_row)(FoundryUiId id, float height);
    FoundryResult (*ui_end_row)(void);
    FoundryResult (*ui_begin_scroll)(FoundryUiId id, const FoundryUiRect *bounds, float content);
    FoundryResult (*ui_end_scroll)(void);
    FoundryResult (*ui_label)(FoundryStr text);
    FoundryResult (*ui_button)(FoundryUiId id, FoundryStr text, FoundryBool *out);
    FoundryResult (*ui_checkbox)(FoundryUiId id, FoundryStr text, FoundryBool *checked,
                                 FoundryBool *changed);
    FoundryResult (*ui_slider)(FoundryUiId id, FoundryStr text, float *value, float min, float max,
                               FoundryBool *changed);
    FoundryResult (*ui_slider_int)(FoundryUiId id, FoundryStr text, int32_t *value, int32_t min,
                                   int32_t max, FoundryBool *changed);
    FoundryResult (*ui_separator)(void);
    FoundryResult (*ui_spacer)(float size);
    FoundryResult (*ui_collapsing_header)(FoundryUiId id, FoundryStr text, FoundryBool *open);
    FoundryResult (*ui_text_field)(FoundryUiId id, uint8_t *buffer, uint64_t capacity,
                                   uint64_t *length, FoundryBool *changed);
    FoundryResult (*ui_plot)(const float *samples, uint64_t count,
                             const FoundryUiPlotOptions *options);
    FoundryResult (*ui_style_get)(FoundryUiStyle *out);
    FoundryResult (*ui_style_set)(const FoundryUiStyle *style);
    FoundryResult (*ui_wants_keyboard)(FoundryBool *out);
    FoundryResult (*ui_wants_pointer)(FoundryBool *out);

    /* -- Audio ------------------------------------------------------------------------ */

    FoundryResult (*audio_play)(FoundryContentId id, float gain, float pan, float pitch,
                                FoundryBool looping, FoundryVoice *out);
    FoundryResult (*audio_stop)(FoundryVoice voice);
    FoundryResult (*audio_set_gain)(FoundryVoice voice, float gain);
    FoundryResult (*audio_set_pan)(FoundryVoice voice, float pan);
    FoundryResult (*audio_set_pitch)(FoundryVoice voice, float pitch);
    FoundryResult (*audio_set_master_gain)(float gain);

    /* -- Physics2d -------------------------------------------------------------------- */

    FoundryResult (*physics_create_body)(const FoundryPhysicsBodyDesc *desc, FoundryBody *out);
    FoundryResult (*physics_destroy_body)(FoundryBody body);
    FoundryResult (*physics_move_body)(FoundryBody body, FoundryPhysicsVec2 motion,
                                       FoundryPhysicsHit *hits, uint32_t capacity,
                                       FoundryPhysicsMoveResult *out);
    FoundryResult (*physics_query_point)(FoundryPhysicsVec2 point, uint32_t mask,
                                         FoundryPhysicsQueryHit *hits, uint32_t capacity,
                                         uint32_t *count, uint32_t *total);
    FoundryResult (*physics_query_aabb)(FoundryPhysicsVec2 min, FoundryPhysicsVec2 max,
                                        uint32_t mask, FoundryPhysicsQueryHit *hits,
                                        uint32_t capacity, uint32_t *count, uint32_t *total);
    FoundryResult (*physics_query_ray)(FoundryPhysicsVec2 from, FoundryPhysicsVec2 to,
                                       uint32_t mask, FoundryPhysicsHit *hits, uint32_t capacity,
                                       uint32_t *count, uint32_t *total);
    FoundryResult (*physics_body_contacts)(FoundryBody body, FoundryPhysicsQueryHit *hits,
                                           uint32_t capacity, uint32_t *count, uint32_t *total);
    /* Copies one `foundry:script` payload made by the host's exact built-in source
     * loader. `needed` and `revision` are required and are written for a valid asset
     * even when capacity is too small; that case returns FOUNDRY_ERR_LIMIT and copies
     * nothing. `(NULL, 0)` is the sizing probe. A successful copy has exactly `needed`
     * bytes and no terminator. Balance the asset reference with `asset_release`.
     *
     * A stale handle is FOUNDRY_ERR_INVALID_HANDLE. Another asset kind or loader is
     * FOUNDRY_ERR_UNSUPPORTED. An absent engine or source loader is
     * FOUNDRY_ERR_UNAVAILABLE. */
    FoundryResult (*script_source_copy)(FoundryAsset asset, uint8_t *buffer,
                                        uint64_t capacity, uint64_t *needed,
                                        uint64_t *revision);

    /* -- Mod management (v3) ---------------------------------------------------------- */

    /*
     * What a player has installed and chosen, answered when the host supplied its mod set.
     * A host that did not answers FOUNDRY_ERR_UNAVAILABLE to every call here.
     *
     * **Nothing here changes the running game.** A selection applies at the next start
     * (ADR-0040): this session keeps the packages it started with, which is what `loaded`
     * reports, while everything named `pending` describes the next start.
     *
     * Every walk's cursor is refused with FOUNDRY_ERR_INVALID_ARGUMENT after a successful
     * change, and every borrowed string lasts until one. Start the walk again.
     */

    /* Every copy of every package found, duplicates included: each folder the host searches,
     * in the host's order, and each folder's packages sorted by file name. */
    FoundryResult (*mods_installed_next)(FoundryCursor *cursor, FoundryModInfo *out);
    /* The player's list, in the player's order, which is the order `mods_move` edits. The
     * next start loads it in this order wherever dependencies allow. */
    FoundryResult (*mods_pending_next)(FoundryCursor *cursor, FoundryModPending *out);
    /* The dependencies of `package`, in its manifest's order. Asked of the copy the next start
     * would load, or of the first copy found when none would. FOUNDRY_ERR_NOT_FOUND when no
     * copy is installed. */
    FoundryResult (*mods_requirement_next)(FoundryContentId package, FoundryCursor *cursor,
                                           FoundryModRequirement *out);
    /* Every record `package` provides that another package in the pending order provides
     * too, sorted by the record's spelling. `package` won when it is `winner`. Nothing, not
     * an error, for a package that would not load. */
    FoundryResult (*mods_conflict_next)(FoundryContentId package, FoundryCursor *cursor,
                                        FoundryModConflict *out);
    /* Every package in the pending order that provides `record`, in load order; the last is
     * the winner. Nothing for a record no package provides. */
    FoundryResult (*mods_provider_next)(FoundryContentId record, FoundryCursor *cursor,
                                        FoundryModProvider *out);
    /* Every profile, by key, including ones whose files cannot be used. */
    FoundryResult (*mods_profile_next)(FoundryCursor *cursor, FoundryModProfile *out);
    FoundryResult (*mods_profile_active)(FoundryModProfileState *out);

    /*
     * Changes. **Each one answers FOUNDRY_ERR_REFUSED unless the host granted writes** when
     * it supplied the set. A host that shows its own mod screen grants them; one without a
     * screen has no reason to. The grant is the host's, made once, and not per mod.
     *
     * Consent to run a package's native code is not here and never will be: it is the
     * player's, given on the host's own screen, and no code can grant it to itself.
     */

    /* Enables a package at the end of the player's list, or removes it from the list. Either
     * is a no-op when already so. A required package is FOUNDRY_ERR_REFUSED, and enabling an
     * id that no installed package or profile has ever named is FOUNDRY_ERR_NOT_FOUND. */
    FoundryResult (*mods_set_enabled)(FoundryContentId id, FoundryBool enabled);
    /* Moves an enabled package to index `to` of the player's list, clamped to its end. Any
     * index is accepted: `pending_position` shows where dependencies let it land.
     * FOUNDRY_ERR_NOT_FOUND when the player has not enabled it. */
    FoundryResult (*mods_move)(FoundryContentId id, uint32_t to);
    /* Discards every pending change, the pending profile included. */
    FoundryResult (*mods_revert)(void);
    /* Writes the pending selection into the pending profile and makes it the one the next
     * start uses. FOUNDRY_ERR_UNAVAILABLE when the host keeps no profiles.
     * FOUNDRY_ERR_INTERNAL when the profile was written but the host could not record that
     * the next start should use it. */
    FoundryResult (*mods_apply)(void);
    /* Profiles. A name is 1 to 64 bytes of UTF-8 without control characters, or
     * FOUNDRY_ERR_INVALID_ARGUMENT. Create and copy write at once, under the smallest
     * unused key, select nothing, and answer FOUNDRY_ERR_LIMIT past 64 profiles. A copy of
     * the pending profile includes its unapplied changes. */
    FoundryResult (*mods_profile_create)(FoundryStr name, uint32_t *out);
    FoundryResult (*mods_profile_copy)(uint32_t source, FoundryStr name, uint32_t *out);
    /* Written at once. */
    FoundryResult (*mods_profile_rename)(uint32_t key, FoundryStr name);
    /* FOUNDRY_ERR_REFUSED for the saved or the pending profile, so the last one never goes. */
    FoundryResult (*mods_profile_delete)(uint32_t key);
    /* Makes `key` the pending profile and its list the pending list, dropping unapplied
     * changes. FOUNDRY_ERR_REFUSED for a profile whose file cannot be used. */
    FoundryResult (*mods_profile_select)(uint32_t key);

    /* -- Content themes and the game widget set (v3) ------------------------------------ */

    /*
     * A theme is content: a `foundry:ui_theme` record naming an atlas, a font, sizes,
     * colours, nine-slice patches and named icons. Any package may override it.
     *
     * Resolving one returns a handle the host owns, with the theme's textures held. There is
     * no release: the host keeps up to 16 at once and lets them all go when
     * `content_generation` moves, after which each handle is FOUNDRY_ERR_INVALID_HANDLE and
     * the theme stack is emptied. Resolve again then; the same id returns the same handle
     * until it does.
     *
     * FOUNDRY_ERR_NOT_FOUND for an id no package provides, and FOUNDRY_ERR_REFUSED for a
     * record of another schema or a theme whose fields fail validation, which the host's log
     * names. FOUNDRY_ERR_REFUSED inside a frame.
     */
    FoundryResult (*ui_theme_resolve)(FoundryContentId id, FoundryTheme *out);
    /* Makes a theme's style and skin the context's for the frames that follow, up to 8
     * deep; `ui_theme_pop` restores what was there. **Only between frames**: one frame is
     * drawn with one font and one atlas, so both answer FOUNDRY_ERR_REFUSED inside one. */
    FoundryResult (*ui_theme_push)(FoundryTheme theme);
    FoundryResult (*ui_theme_pop)(void);
    /* Everything described inside is drawn faded and takes no hover, press or focus, while
     * still keeping the pointer from reaching the game. Nests. `ui_end` closes any left
     * open and answers FOUNDRY_ERR_REFUSED. */
    FoundryResult (*ui_begin_disabled)(void);
    FoundryResult (*ui_end_disabled)(void);
    /* The part of the current region not yet used: `x` and `y` are where the next widget
     * goes. How a caller finds where the rows of a reorder list begin. */
    FoundryResult (*ui_region_remaining)(FoundryUiRect *out);
    /* A row of tabs. `*selected` is the tab drawn selected on the way in, below `count`, and
     * the one to draw next frame on the way out. At most 256. A tab's identity is `id` and
     * its index, never its label. */
    FoundryResult (*ui_tabs)(FoundryUiId id, const FoundryStr *labels, uint32_t count,
                             uint32_t *selected);
    /* A full-width row that knows whether it is selected. `*clicked` on a completed click. */
    FoundryResult (*ui_selectable)(FoundryUiId id, FoundryStr text, FoundryBool selected,
                                   FoundryBool *clicked);
    /* Reorder grips over `count` rows the caller has already described in a vertical
     * region, each one line high and separated by the style's spacing. `bounds` covers them
     * all, from where the first began. Dragging a grip draws an insertion line, may leave the
     * list, and completes a move on release. */
    FoundryResult (*ui_reorder_list)(FoundryUiId id, const FoundryUiRect *bounds,
                                     uint32_t count, FoundryUiReorderMove *out);
    /* A button that moves row `index` of `count` one way. It draws disabled, and never
     * completes a move, when that move is impossible. */
    FoundryResult (*ui_reorder_button)(FoundryUiId id, FoundryStr text, uint32_t index,
                                       uint32_t count, FoundryUiReorderDirection direction,
                                       FoundryUiReorderMove *out);
    /* The pushed theme's icon called `name`, drawn at `size`. `*found` is false for a name
     * the theme lacks, and the space is kept anyway, so an absent optional icon moves no
     * column after it. Both icon and image answer FOUNDRY_ERR_REFUSED in a frame with no
     * theme pushed around it: an atlas is only ever the pushed theme's. */
    FoundryResult (*ui_icon)(FoundryStr name, FoundryUiVec2 size, FoundryUiColor tint,
                             FoundryBool *found);
    /* A region of the pushed theme's atlas, drawn at `size`. */
    FoundryResult (*ui_image)(const FoundryUiImageSource *source, FoundryUiVec2 size,
                              FoundryUiColor tint);

    /* -- Authoring: workspaces (v4, ADR-0042) ------------------------------------------ */

    /* The workspaces this host granted, in a stable order. Nothing here opens one: a
     * workspace is a directory the application decided to grant, and a client that could
     * name a path would be a client with a private path into the filesystem. */
    FoundryResult (*author_workspace_next)(FoundryCursor *cursor, FoundryWorkspace *out);
    FoundryResult (*author_workspace_info)(FoundryWorkspace workspace,
                                           FoundryAuthorWorkspaceInfo *out);
    FoundryResult (*author_workspace_revision)(FoundryWorkspace workspace, uint64_t *out);
    /* The bounds this workspace was configured with, so a FOUNDRY_ERR_LIMIT can be
     * explained rather than guessed at. */
    FoundryResult (*author_workspace_limits)(FoundryWorkspace workspace,
                                             FoundryAuthorLimits *out);

    /* -- Authoring: documents ---------------------------------------------------------- */

    FoundryResult (*author_document_next)(FoundryWorkspace workspace, FoundryCursor *cursor,
                                          FoundryDocument *out);
    FoundryResult (*author_document_info)(FoundryDocument document,
                                          FoundryAuthorDocumentInfo *out);
    /* A new `.fdt` file, named relative to the package root, in a directory that already
     * exists. It lives in memory until a save publishes it. */
    FoundryResult (*author_document_create)(FoundryWorkspace workspace,
                                            uint64_t expected_revision, FoundryStr path,
                                            FoundryDocument *out);
    /* Adopt the bytes on disk. Refused while the draft is dirty: discard first, which is a
     * separate deliberate action. Both answer FOUNDRY_OK with the unchanged revision when
     * there was nothing to do. */
    FoundryResult (*author_document_refresh)(FoundryDocument document,
                                             uint64_t expected_revision, uint64_t *revision);
    /* Restore the last saved baseline and clear the history, as one revisioned action. */
    FoundryResult (*author_document_discard)(FoundryDocument document,
                                             uint64_t expected_revision, uint64_t *revision);
    FoundryResult (*author_document_copy_source)(FoundryDocument document, uint8_t *buffer,
                                                 uint64_t capacity, uint64_t *needed);

    /* -- Authoring: the schema tree ---------------------------------------------------- */

    /* Every schema an author may write in this package, by the spelling that goes in the
     * file: the engine's own, every dependency's, and every one this package declares. */
    FoundryResult (*author_schema_next)(FoundryWorkspace workspace, FoundryCursor *cursor,
                                        FoundrySchemaNode *out);
    FoundryResult (*author_schema_find)(FoundryWorkspace workspace, FoundryStr name,
                                        FoundrySchemaNode *out);
    FoundryResult (*author_schema_node_info)(FoundrySchemaNode node,
                                             FoundryAuthorSchemaNodeInfo *out);
    /* One field of a schema or of a nested block, or — for a list — its element type,
     * which is its one child. */
    FoundryResult (*author_schema_node_child)(FoundrySchemaNode node, uint32_t index,
                                              FoundrySchemaNode *out);
    /* The declared default as a traversable value, or FOUNDRY_ERR_NOT_FOUND. */
    FoundryResult (*author_schema_node_default)(FoundrySchemaNode node,
                                                FoundrySourceNode *out);

    /* -- Authoring: the source, dependency and preview trees --------------------------- */

    /* The record definitions written in this document. An imported record belongs to the
     * file it was written in and is walked there. */
    FoundryResult (*author_record_next)(FoundryDocument document, FoundryCursor *cursor,
                                        FoundrySourceNode *out);
    FoundryResult (*author_dependency_next)(FoundryWorkspace workspace, FoundryCursor *cursor,
                                            FoundryAuthorPackageInfo *out);
    FoundryResult (*author_dependency_record_next)(FoundryWorkspace workspace,
                                                   uint32_t package, FoundryCursor *cursor,
                                                   FoundrySourceNode *out);
    /* The records the last preview activation published, read through the same node calls
     * as a draft. FOUNDRY_ERR_UNAVAILABLE without a preview grant, FOUNDRY_ERR_NOT_FOUND
     * before anything has been activated. */
    FoundryResult (*author_preview_record_next)(FoundryWorkspace workspace,
                                                FoundryCursor *cursor,
                                                FoundrySourceNode *out);
    FoundryResult (*author_node_info)(FoundrySourceNode node, FoundryAuthorNodeInfo *out);
    FoundryResult (*author_node_child)(FoundrySourceNode node, uint32_t index,
                                       FoundrySourceNode *out);
    FoundryResult (*author_node_field)(FoundrySourceNode node, FoundryStr name,
                                       FoundrySourceNode *out);
    /* The exact value, as text plus its declared type. FOUNDRY_ERR_UNSUPPORTED for a
     * container, which `author_node_info` already describes. */
    FoundryResult (*author_node_scalar)(FoundrySourceNode node, FoundryAuthorValue *out);
    /* The same text, into the caller's buffer: what to use rather than keeping a borrow. */
    FoundryResult (*author_node_copy_text)(FoundrySourceNode node, uint8_t *buffer,
                                           uint64_t capacity, uint64_t *needed);

    /* -- Authoring: commands ----------------------------------------------------------- */

    /*
     * Every command carries the revision the caller believes it is editing, and a stale one
     * is FOUNDRY_ERR_REFUSED with nothing changed. Each is atomic in memory: a failure
     * leaves the old bytes, the old revision and the whole history intact.
     *
     * Each also invalidates **every** outstanding node handle, including ones it did not
     * touch, because a node is a position in a parse and the command replaced the parse.
     */
    FoundryResult (*author_record_create)(FoundryDocument document, uint64_t expected_revision,
                                          FoundryStr schema, FoundryStr id,
                                          FoundryAuthorEdit *out);
    FoundryResult (*author_record_duplicate)(FoundrySourceNode record,
                                             FoundryDocument destination,
                                             uint64_t expected_revision, FoundryStr id,
                                             FoundryAuthorEdit *out);
    /* A whole-record override of a read-only dependency definition, copied exactly. A
     * future upstream field is not merged into it later; the client says so. */
    FoundryResult (*author_record_override)(FoundrySourceNode dependency_record,
                                            FoundryDocument destination,
                                            uint64_t expected_revision,
                                            FoundryAuthorEdit *out);
    FoundryResult (*author_record_delete)(FoundrySourceNode record, uint64_t expected_revision,
                                          FoundryAuthorEdit *out);
    FoundryResult (*author_value_set)(FoundrySourceNode node, uint64_t expected_revision,
                                      const FoundryAuthorValue *value, FoundryAuthorEdit *out);
    FoundryResult (*author_value_unset)(FoundrySourceNode node, uint64_t expected_revision,
                                        FoundryAuthorEdit *out);
    FoundryResult (*author_list_insert)(FoundrySourceNode list, uint64_t expected_revision,
                                        uint32_t index, const FoundryAuthorValue *value,
                                        FoundryAuthorEdit *out);
    FoundryResult (*author_list_remove)(FoundrySourceNode list, uint64_t expected_revision,
                                        uint32_t index, FoundryAuthorEdit *out);
    FoundryResult (*author_list_move)(FoundrySourceNode list, uint64_t expected_revision,
                                      uint32_t from, uint32_t to, FoundryAuthorEdit *out);
    FoundryResult (*author_undo)(FoundryWorkspace workspace, uint64_t expected_revision,
                                 FoundryAuthorEdit *out);
    FoundryResult (*author_redo)(FoundryWorkspace workspace, uint64_t expected_revision,
                                 FoundryAuthorEdit *out);

    /* -- Authoring: persistence -------------------------------------------------------- */

    /* One file, published atomically. `durable` and `outcome` are separate answers: a
     * publication that succeeded with weaker crash durability is not a failure. */
    FoundryResult (*author_save_document)(FoundryDocument document, uint64_t expected_revision,
                                          FoundryAuthorSaveResult *out);
    /* Every dirty file, in stable relative-name order, stopping at the first failure. */
    FoundryResult (*author_save_all)(FoundryWorkspace workspace, uint64_t expected_revision,
                                     FoundryAuthorSaveAll *out);
    /* What the last save-all did, file by file. */
    FoundryResult (*author_save_entry_next)(FoundryWorkspace workspace, FoundryCursor *cursor,
                                            FoundryAuthorSaveEntry *out);

    /* -- Authoring: diagnostics -------------------------------------------------------- */

    /* Compile the current drafts without keeping anything. The diagnostics are the answer;
     * the result code says only whether the attempt could be made. */
    FoundryResult (*author_validate)(FoundryWorkspace workspace, uint64_t expected_revision);
    /* The last operation's diagnostic snapshot, readable until the next operation replaces
     * it. Nothing here requires scraping a log. */
    FoundryResult (*author_diagnostic_next)(FoundryWorkspace workspace, FoundryCursor *cursor,
                                            FoundryAuthorDiagnostic *out);

    /* -- Authoring: products ----------------------------------------------------------- */

    /* Compile the **saved** bytes into a private candidate. Refused while any document is
     * dirty or has changed on disk. A successful build is kept until it is released. */
    FoundryResult (*author_build)(FoundryWorkspace workspace, uint64_t expected_revision,
                                  FoundryBuild *out);
    FoundryResult (*author_build_info)(FoundryBuild build, FoundryAuthorBuildInfo *out);
    /* Refused while a preview is holding this build: releasing deletes the files the
     * loaded content is reading. */
    FoundryResult (*author_build_release)(FoundryBuild build);
    FoundryResult (*author_export_next)(FoundryWorkspace workspace, FoundryCursor *cursor,
                                        FoundryAuthorExportInfo *out);
    /* Write a build to one of the destinations the host configured, by its number. Files
     * are replaced one at a time and `*written` says how many were, so a partial
     * publication is reported rather than implied. */
    FoundryResult (*author_build_export)(FoundryBuild build, uint32_t destination,
                                         uint32_t *written);
    /* Ask the host to make this build the loaded content. FOUNDRY_ERR_UNAVAILABLE where the
     * host granted no preview; FOUNDRY_ERR_REFUSED when it declined, in which case whatever
     * was loaded before still is. */
    FoundryResult (*author_preview_activate)(FoundryBuild build);
    FoundryResult (*author_preview_info)(FoundryWorkspace workspace,
                                         FoundryAuthorPreviewInfo *out);
} FoundryApi_v4;


/* == Networking (v5) =================================================================== */

/*
 * The values the networking surface crosses with (networking.md §8 and its Step 5
 * Resolution). The host builds the service, its grants and credentials, and pumps it; a
 * consumer of this table creates sessions only by a grant the host published, and never
 * names an address, a file or a key.
 *
 * Enumerations are `int32_t` with these values. Two arrive from the caller — a channel's
 * direction and delivery, and a disconnect reason — and are validated as numbers.
 */

#define FOUNDRY_NET_SERVER 1
#define FOUNDRY_NET_CLIENT 2

#define FOUNDRY_NET_CLIENT_TO_SERVER 1
#define FOUNDRY_NET_SERVER_TO_CLIENT 2
#define FOUNDRY_NET_BIDIRECTIONAL 3

/* A reliable channel carries every message, in order. A latest-state channel is the one
 * that carries baselines and complete state, server to client; a newer state replaces one
 * not yet sent. */
#define FOUNDRY_NET_RELIABLE 1
#define FOUNDRY_NET_LATEST_STATE 2

#define FOUNDRY_NET_SESSION_CONFIGURING 1
#define FOUNDRY_NET_SESSION_RUNNING 2

#define FOUNDRY_NET_PEER_CONNECTING 1
#define FOUNDRY_NET_PEER_AUTHENTICATING 2
#define FOUNDRY_NET_PEER_NEGOTIATING 3
#define FOUNDRY_NET_PEER_SYNCHRONIZING 4
#define FOUNDRY_NET_PEER_ACTIVE 5
#define FOUNDRY_NET_PEER_CLOSING 6

#define FOUNDRY_NET_EVENT_ADMITTED 1
#define FOUNDRY_NET_EVENT_ACTIVATED 2
#define FOUNDRY_NET_EVENT_ENDED 3

#define FOUNDRY_NET_DELIVERY_BASELINE 1
#define FOUNDRY_NET_DELIVERY_STATE 2
#define FOUNDRY_NET_DELIVERY_MESSAGE 3

/* Why a connection ended. The ending's `code` is, by kind: LOCAL and PEER_DISCONNECTED, a
 * disconnect reason; REFUSED and REFUSED_BY_PEER, a refusal reason with `index` naming the
 * first entry that differed; TIMED_OUT, a deadline; PROTOCOL, a fault; TRANSPORT, a
 * transport failure. The others carry no code. */
#define FOUNDRY_NET_ENDING_LOCAL 1
#define FOUNDRY_NET_ENDING_PEER_DISCONNECTED 2
#define FOUNDRY_NET_ENDING_PEER_CLOSED 3
#define FOUNDRY_NET_ENDING_REFUSED 4
#define FOUNDRY_NET_ENDING_REFUSED_BY_PEER 5
#define FOUNDRY_NET_ENDING_REVOKED 6
#define FOUNDRY_NET_ENDING_ROTATED 7
#define FOUNDRY_NET_ENDING_TIMED_OUT 8
#define FOUNDRY_NET_ENDING_PROTOCOL 9
#define FOUNDRY_NET_ENDING_TRANSPORT 10
#define FOUNDRY_NET_ENDING_OVERLOADED 11

/* Disconnect reasons: what `net_peer_disconnect` takes, and what a peer said. */
#define FOUNDRY_NET_DISCONNECT_CLOSED 1
#define FOUNDRY_NET_DISCONNECT_PROTOCOL 2
#define FOUNDRY_NET_DISCONNECT_POLICY 3
#define FOUNDRY_NET_DISCONNECT_TIMEOUT 4
#define FOUNDRY_NET_DISCONNECT_CAPACITY 5
#define FOUNDRY_NET_DISCONNECT_APPLICATION 6

#define FOUNDRY_NET_REFUSAL_GENERIC 1
#define FOUNDRY_NET_REFUSAL_VERSION 2
#define FOUNDRY_NET_REFUSAL_APPLICATION 3
#define FOUNDRY_NET_REFUSAL_COMPATIBILITY 4
#define FOUNDRY_NET_REFUSAL_CATALOGUE 5
#define FOUNDRY_NET_REFUSAL_CHANNEL 6
#define FOUNDRY_NET_REFUSAL_CAPACITY 7
#define FOUNDRY_NET_REFUSAL_POLICY 8
#define FOUNDRY_NET_REFUSAL_TIMEOUT 9
/* A refusal that names no entry. */
#define FOUNDRY_NET_NO_INDEX 0xFFFFu

#define FOUNDRY_NET_DEADLINE_ADMISSION 1
#define FOUNDRY_NET_DEADLINE_INITIAL_SYNC 2
#define FOUNDRY_NET_DEADLINE_NO_PROGRESS 3
#define FOUNDRY_NET_DEADLINE_WRITE_STALL 4

#define FOUNDRY_NET_FAULT_MALFORMED 1
#define FOUNDRY_NET_FAULT_UNEXPECTED 2
#define FOUNDRY_NET_FAULT_SEQUENCE 3
#define FOUNDRY_NET_FAULT_TRUNCATED 4
#define FOUNDRY_NET_FAULT_MISMATCH 5

/* Transport failures: a category, never a certificate's contents. */
#define FOUNDRY_NET_FAILURE_REFUSED 1
#define FOUNDRY_NET_FAILURE_UNREACHABLE_ADDRESS 2
#define FOUNDRY_NET_FAILURE_TIMED_OUT 3
#define FOUNDRY_NET_FAILURE_RESET 4
#define FOUNDRY_NET_FAILURE_CLOSED_EARLY 5
#define FOUNDRY_NET_FAILURE_TRUNCATED 6
#define FOUNDRY_NET_FAILURE_NETWORK_DOWN 7
#define FOUNDRY_NET_FAILURE_CARRIER 8
#define FOUNDRY_NET_FAILURE_CERTIFICATE_MISSING 9
#define FOUNDRY_NET_FAILURE_CERTIFICATE_UNTRUSTED 10
#define FOUNDRY_NET_FAILURE_CERTIFICATE_EXPIRED 11
#define FOUNDRY_NET_FAILURE_CERTIFICATE_NOT_YET_VALID 12
#define FOUNDRY_NET_FAILURE_CERTIFICATE_WRONG_USAGE 13
#define FOUNDRY_NET_FAILURE_CERTIFICATE_WRONG_NAME 14
#define FOUNDRY_NET_FAILURE_CERTIFICATE_REJECTED 15
#define FOUNDRY_NET_FAILURE_CERTIFICATE_CHAIN_TOO_LONG 16
#define FOUNDRY_NET_FAILURE_SERVER_KEY_MISMATCH 17
#define FOUNDRY_NET_FAILURE_PEER_REFUSED 18
#define FOUNDRY_NET_FAILURE_PROTOCOL 19
#define FOUNDRY_NET_FAILURE_HANDSHAKE_BUDGET 20
#define FOUNDRY_NET_FAILURE_TLS_MEMORY 21
#define FOUNDRY_NET_FAILURE_CLOCK_UNAVAILABLE 22
#define FOUNDRY_NET_FAILURE_INTERNAL 23

/* A numeric IPv4 endpoint, as a grant names it. */
typedef struct FoundryNetEndpoint {
    uint8_t address[4];
    uint16_t port;
    uint16_t reserved;
} FoundryNetEndpoint;

/* A grant as a consumer may see it: never its credentials. */
typedef struct FoundryNetGrantInfo {
    FoundryContentId id;
    /* FOUNDRY_NET_SERVER or FOUNDRY_NET_CLIENT. */
    int32_t role;
    uint32_t reserved;
    FoundryNetEndpoint endpoint;
} FoundryNetGrantInfo;

/* A runtime-registered channel: a namespaced id, a payload revision, a size limit, which
 * way it runs and how it delivers. The engine gives its bytes no meaning. */
typedef struct FoundryNetChannelDesc {
    FoundryContentId id;
    uint32_t revision;
    uint32_t max_payload_bytes;
    int32_t direction;
    int32_t delivery;
} FoundryNetChannelDesc;

typedef struct FoundryNetSessionInfo {
    FoundryContentId grant;
    int32_t role;
    int32_t state;
    /* The session epoch; 0 until a server listens or a client is admitted. */
    uint64_t epoch;
    uint16_t channels;
    /* Connections still authenticating, which are not yet peers. */
    uint16_t pending;
    uint16_t peers;
    FoundryBool listening;
    uint8_t reserved;
    /* Where a listening server is bound, the port the system chose included. */
    FoundryNetEndpoint listen_endpoint;
} FoundryNetSessionInfo;

/* A peer as a consumer may see it: its participant number within its session's epoch, and
 * nothing that identifies the player behind it. */
typedef struct FoundryNetPeerInfo {
    FoundryNetSession session;
    int32_t state;
    /* 0 until admitted. Never reused within a session. */
    uint32_t participant;
    uint64_t epoch;
} FoundryNetPeerInfo;

typedef struct FoundryNetEnding {
    int32_t kind;
    int32_t code;
    /* A refusal's first differing entry, or FOUNDRY_NET_NO_INDEX. */
    uint32_t index;
    uint32_t reserved;
} FoundryNetEnding;

/* A peer was admitted, activated or ended. Admission and activation carry the epoch; an
 * ending carries why. The peer handle is stale once its ending has been read and the
 * connection has closed. */
typedef struct FoundryNetEvent {
    FoundryNetSession session;
    FoundryNetPeer peer;
    int32_t kind;
    uint32_t participant;
    uint64_t epoch;
    FoundryNetEnding ending;
} FoundryNetEvent;

/* What a client receives: its baseline, then reliable messages in arrival order and the
 * newest untaken state. A baseline is acknowledged by its `sequence` and `tick`. */
typedef struct FoundryNetDelivery {
    int32_t kind;
    uint32_t bytes;
    FoundryContentId channel;
    /* The server tick a baseline or state was stamped with; 0 for a message. */
    uint64_t tick;
    uint64_t sequence;
} FoundryNetDelivery;

/* One command of a server tick's admitted batch. A batch is ordered by participant, then
 * by number — never by arrival — so batches recorded in order replay. */
typedef struct FoundryNetCommand {
    FoundryNetPeer peer;
    uint32_t participant;
    uint32_t bytes;
    /* Counted from 1 on its connection: the number `net_command_send` returned. */
    uint64_t number;
    FoundryContentId channel;
} FoundryNetCommand;

/* The whole service's counters. They name no session and no peer. */
typedef struct FoundryNetStats {
    uint32_t sessions;
    uint32_t peers;
    uint32_t pending;
    uint32_t queued_events;
    uint32_t reserved_events;
    uint32_t reserved;
    uint64_t accepted;
    uint64_t shed;
    uint64_t handshake_failures;
    uint64_t pending_timeouts;
    uint64_t denied;
    uint64_t duplicates;
    uint64_t capacity_refusals;
    uint64_t refused;
    uint64_t admitted;
    uint64_t activations;
    uint64_t baselines_sent;
    uint64_t commands_sent;
    uint64_t commands_received;
    uint64_t commands_admitted;
    uint64_t states_sent;
    uint64_t states_replaced;
    uint64_t frames_received;
    uint64_t frames_sent;
    uint64_t bytes_received;
    uint64_t bytes_sent;
} FoundryNetStats;

/* ABI v5 repeats v4 byte-for-byte and appends M16 networking (networking.md §8). */
typedef struct FoundryApi_v5 {
    /* Always 5, and `sizeof(FoundryApi_v5)` as the host built it. Both are redundant with
     * `get_api`, and both are here for the case the query cannot reach: a crash dump on a
     * player's machine, where the one thing worth knowing is whether the mod was built
     * against this header. Eight bytes, and every other answer involves asking the player to
     * reproduce something. */
    uint32_t version;
    uint32_t size;

    /* -- Results and logging ----------------------------------------------------------- */

    /* The name of a result code — "FOUNDRY_ERR_NOT_FOUND" — so a mod can log legibly without
     * shipping its own copy of the table and letting it go stale. Empty for a code this host
     * has never issued, which is the honest answer rather than an invented one. Always
     * available: it needs no subsystem. */
    FoundryStr (*result_name)(FoundryResult result);

    /* Writes one line to the engine's log, tagged with the mod's own scope. Available on a
     * host with no subsystems at all, deliberately: a mod refusing itself has to be able to
     * say why. */
    FoundryResult (*log_write)(FoundryMod self, FoundryLogLevel level, FoundryStr message);

    /* Walks the in-memory log ring, oldest first, from a cursor starting at
     * FOUNDRY_CURSOR_BEGIN. Returns FOUNDRY_END when there is nothing more. */
    FoundryResult (*log_next)(FoundryCursor *cursor, FoundryLogRecord *out);

    /* -- Content identity -------------------------------------------------------------- */

    /* Hashes a `namespace:name` string, validating its shape first — the same validation the
     * content compiler applies, so a string this refuses would never have compiled either.
     * `foundry_content_id` in this header hashes without validating; this is the checked
     * form, and needs no subsystem. */
    FoundryResult (*id_from_string)(FoundryStr text, FoundryContentId *out);

    /* The spelling of an id, borrowed from the package that supplied it. FOUNDRY_ERR_NOT_FOUND
     * when nothing loaded carries that id: a hash cannot be reversed, so an id nobody spells
     * has no name to give. */
    FoundryResult (*id_to_string)(FoundryContentId id, FoundryStr *out);

    /* The same spelling, copied into the caller's buffer, for a mod that needs the bytes past
     * the call. Writes `*needed` with the length whether or not it fitted and returns
     * FOUNDRY_ERR_LIMIT rather than truncating — silent truncation of a name is how a mod
     * ships with a bug nobody can see. `buffer` may be NULL when `capacity` is 0, which is
     * how a caller asks for the length alone. */
    FoundryResult (*id_copy_string)(FoundryContentId id, uint8_t *buffer, uint64_t capacity,
                                    uint64_t *needed);

    /* -- The frame --------------------------------------------------------------------- */

    /* The engine's frame counter, which is what a log line's `frame` stamp lines up with. */
    FoundryResult (*frame_index)(uint64_t *out);

    /* Wall-clock length of the previous frame. **Presentation only.** Simulation time is the
     * tick, never this: a mod that integrates motion against a wall clock has made its own
     * behaviour depend on how fast the machine is. */
    FoundryResult (*frame_delta_ns)(uint64_t *out);

    /* Total simulated time, which is an exact multiple of the tick and is therefore the same
     * number on every machine that ran the same ticks. */
    FoundryResult (*elapsed_ns)(uint64_t *out);

    /* The exact length of one simulation step. Nanoseconds rather than a rate in hertz,
     * because the engine's timestep is an exact rational and a rounded rate would not
     * reproduce it. */
    FoundryResult (*tick_delta_ns)(uint64_t *out);

    /* -- The profiler ------------------------------------------------------------------ */

    /* Opens a named timing span, so a mod's own work appears in the profiler beside the
     * engine's. Strictly nested, and every span a mod opens it must close. */
    FoundryResult (*scope_begin)(FoundryStr name);

    /* Closes the innermost span this mod opened. FOUNDRY_ERR_REFUSED when none is open,
     * rather than closing one the engine or the game opened. */
    FoundryResult (*scope_end)(void);

    /* -- Memory ------------------------------------------------------------------------ */

    /* Opens a named counter in the engine's memory report. The name is copied. */
    FoundryResult (*memory_counter_open)(FoundryMod self, FoundryStr name,
                                         FoundryMemoryCounter *out);

    /* Publishes a mod's own numbers into a counter it opened. */
    FoundryResult (*memory_counter_set)(FoundryMemoryCounter counter,
                                        const FoundryMemoryStats *stats);

    /* -- Content ----------------------------------------------------------------------- */

    /* Bumped whenever content changes under the program — a hot reload, a package added.
     * **The one signal a mod needs**: anything derived from content, including every record
     * handle and every borrowed string, is derived again when this moves. */
    FoundryResult (*content_generation)(uint64_t *out);

    /* The record a content id names, after every package has been merged and every override
     * applied. What a mod gets is the definition that *won*, which is the same one the game
     * sees — there is no privileged view. */
    FoundryResult (*content_find)(FoundryContentId id, FoundryRecord *out);

    /* Every record, in merge order. */
    FoundryResult (*content_next)(FoundryCursor *cursor, FoundryRecord *out);

    /* Every record of one schema, in merge order. How a mod finds "all the items" without
     * knowing what any package called them. */
    FoundryResult (*content_next_of_schema)(FoundrySchemaId schema, FoundryCursor *cursor,
                                            FoundryRecord *out);

    /* -- Reading a record -------------------------------------------------------------- */

    /*
     * A record is read by asking its schema what each field is and then calling the matching
     * reader. That is how a mod reads a record type it has never heard of — including one
     * another mod declared — and it is what the debug overlay's inspector already does.
     *
     * A field a record does not carry answers FOUNDRY_ERR_NOT_FOUND, which is different from
     * a field that is not in the schema at all (FOUNDRY_ERR_INVALID_ARGUMENT) and different
     * again from asking for it with the wrong reader (also INVALID_ARGUMENT). A record
     * written against an older version of its schema answers newer fields with their
     * declared defaults, which is what makes a schema able to grow.
     */

    /* A nested block has no identity of its own — that is what nested means — so `record_id`,
     * `record_name` and `record_package` answer FOUNDRY_ERR_NOT_FOUND for one. */
    FoundryResult (*record_id)(FoundryRecord record, FoundryContentId *out);
    FoundryResult (*record_name)(FoundryRecord record, FoundryStr *out);
    FoundryResult (*record_schema)(FoundryRecord record, FoundrySchemaId *out);
    FoundryResult (*record_package)(FoundryRecord record, FoundryPackage *out);

    FoundryResult (*record_field_count)(FoundryRecord record, uint32_t *out);
    FoundryResult (*record_field_index)(FoundryRecord record, FoundryStr name, uint32_t *out);
    FoundryResult (*record_field_name)(FoundryRecord record, uint32_t field, FoundryStr *out);
    FoundryResult (*record_field_type)(FoundryRecord record, uint32_t field,
                                       FoundryFieldType *out);
    /* Whether the record actually carries a value for the field, as opposed to the field
     * being absent. A missing optional field and a field set to its default are different
     * things, and collapsing them would make "this item drops nothing" and "this item's drop
     * was never specified" indistinguishable. */
    FoundryResult (*record_field_present)(FoundryRecord record, uint32_t field,
                                          FoundryBool *out);

    FoundryResult (*record_get_bool)(FoundryRecord record, uint32_t field, FoundryBool *out);
    /* Every signed integer field, widened. What the file stores is what the schema declared;
     * this is what covers all of them. */
    FoundryResult (*record_get_i64)(FoundryRecord record, uint32_t field, int64_t *out);
    FoundryResult (*record_get_u64)(FoundryRecord record, uint32_t field, uint64_t *out);
    FoundryResult (*record_get_f32)(FoundryRecord record, uint32_t field, float *out);
    /* Borrowed from the package's own bytes, and not NUL-terminated. */
    FoundryResult (*record_get_string)(FoundryRecord record, uint32_t field, FoundryStr *out);
    /* The second of the two calls in `_v1` that copy rather than borrow. Same rules as
     * `id_copy_string`: `needed` is always written, and too small is a refusal. */
    FoundryResult (*record_copy_string)(FoundryRecord record, uint32_t field, uint8_t *buffer,
                                        uint64_t capacity, uint64_t *needed);
    FoundryResult (*record_get_id)(FoundryRecord record, uint32_t field, FoundryContentId *out);

    /* An inline struct, as something that answers the same field calls one level down. This
     * composes to any depth and needs no path language invented for the boundary.
     *
     * The view it hands back is borrowed like everything else here, and it is borrowed from a
     * ring: it stays valid until enough further views have been opened to recycle its slot,
     * and a recycled one answers FOUNDRY_ERR_INVALID_HANDLE rather than reading whatever now
     * sits there. Reading a record never needs more than a few at once. */
    FoundryResult (*record_nested)(FoundryRecord record, uint32_t field, FoundryRecord *out);

    FoundryResult (*record_list_len)(FoundryRecord record, uint32_t field, uint32_t *out);
    FoundryResult (*record_list_get_i64)(FoundryRecord record, uint32_t field, uint32_t index,
                                         int64_t *out);
    FoundryResult (*record_list_get_f32)(FoundryRecord record, uint32_t field, uint32_t index,
                                         float *out);
    FoundryResult (*record_list_get_string)(FoundryRecord record, uint32_t field,
                                            uint32_t index, FoundryStr *out);
    FoundryResult (*record_list_get_id)(FoundryRecord record, uint32_t field, uint32_t index,
                                        FoundryContentId *out);
    FoundryResult (*record_list_nested)(FoundryRecord record, uint32_t field, uint32_t index,
                                        FoundryRecord *out);

    /* -- Packages ---------------------------------------------------------------------- */

    FoundryResult (*package_count)(uint32_t *out);
    /* Every loaded package, **in load order**, which is the order overrides were applied in
     * and therefore the only order worth walking them in. */
    FoundryResult (*package_next)(FoundryCursor *cursor, FoundryPackage *out);
    FoundryResult (*package_find)(FoundryContentId id, FoundryPackage *out);
    FoundryResult (*package_id)(FoundryPackage package, FoundryContentId *out);
    FoundryResult (*package_name)(FoundryPackage package, FoundryStr *out);
    FoundryResult (*package_version)(FoundryPackage package, uint32_t *out);
    /* Position in the load order. Zero is package zero — the engine's own content, loaded
     * through the same path a mod's is. */
    FoundryResult (*package_order)(FoundryPackage package, uint32_t *out);

    /* -- Schemas ----------------------------------------------------------------------- */

    FoundryResult (*schema_count)(uint32_t *out);
    FoundryResult (*schema_next)(FoundryCursor *cursor, FoundrySchema *out);
    FoundryResult (*schema_find)(FoundrySchemaId id, FoundrySchema *out);
    FoundryResult (*schema_id)(FoundrySchema schema, FoundrySchemaId *out);
    FoundryResult (*schema_version)(FoundrySchema schema, uint32_t *out);
    FoundryResult (*schema_field_count)(FoundrySchema schema, uint32_t *out);
    FoundryResult (*schema_field_name)(FoundrySchema schema, uint32_t field, FoundryStr *out);
    FoundryResult (*schema_field_type)(FoundrySchema schema, uint32_t field,
                                       FoundryFieldType *out);

    /* -- Assets ------------------------------------------------------------------------ */

    /* Loads an asset if it is not loaded, and adds a reference either way. **This is the one
     * reference count a mod owns**, and the one thing in `_v1` a mod must balance: an asset
     * acquired and never released stays in memory for the life of the process. */
    FoundryResult (*asset_acquire)(FoundryContentId id, FoundryAsset *out);
    FoundryResult (*asset_release)(FoundryAsset asset);
    /* Finds one already loaded, without acquiring it. */
    FoundryResult (*asset_find)(FoundryContentId id, FoundryAsset *out);
    FoundryResult (*asset_next)(FoundryCursor *cursor, FoundryAsset *out);
    FoundryResult (*asset_content_id)(FoundryAsset asset, FoundryContentId *out);
    FoundryResult (*asset_schema)(FoundryAsset asset, FoundrySchemaId *out);
    /* Zero means evictable, not freed — a real answer to "why is this still in memory". */
    FoundryResult (*asset_refcount)(FoundryAsset asset, uint32_t *out);

    /* -- Scene ------------------------------------------------------------------------- */

    /* Registers the in-memory half of a component whose schema the mod's content package
     * already declared. Registration is startup-only, like the engine's own component types. */
    FoundryResult (*world_register_component)(FoundryMod self,
                                              const FoundryComponentDesc *desc,
                                              FoundryComponentType *out);
    FoundryResult (*world_find_component_type)(FoundrySchemaId schema,
                                               FoundryComponentType *out);
    /* Registered types, in registration order. A changed registry invalidates the cursor. */
    FoundryResult (*world_component_type_next)(FoundryCursor *cursor,
                                                FoundryComponentType *out);
    FoundryResult (*world_component_type_schema)(FoundryComponentType type,
                                                  FoundrySchemaId *out);
    FoundryResult (*world_component_type_name)(FoundryComponentType type, FoundryStr *out);
    FoundryResult (*world_component_type_size)(FoundryComponentType type, uint32_t *out);
    FoundryResult (*world_component_type_alignment)(FoundryComponentType type, uint32_t *out);
    /* How many entities have one — the number a query over this type would visit, not a
     * count of registered types. */
    FoundryResult (*world_component_type_count)(FoundryComponentType type, uint32_t *out);
    /* Whether a save carries it, which is also whether `world_read_component` can show it.
     * False for a type registered through `world_register_component`: raw C storage has no
     * serialized form the engine could invent for it. */
    FoundryResult (*world_component_type_savable)(FoundryComponentType type,
                                                   FoundryBool *out);

    FoundryResult (*world_create_entity)(FoundryEntity *out);
    FoundryResult (*world_destroy_entity)(FoundryEntity entity);
    FoundryResult (*world_contains)(FoundryEntity entity, FoundryBool *out);
    FoundryResult (*world_entity_count)(uint32_t *out);
    /* Live entities, in slot-index order. A structural change invalidates the cursor. */
    FoundryResult (*world_next_entity)(FoundryCursor *cursor, FoundryEntity *out);

    /* `initial` is either NULL with zero size (construct or zero initialize), or exactly
     * the registered component size. Its bytes are copied before this call returns. */
    FoundryResult (*world_add_component)(FoundryEntity entity, FoundryComponentType type,
                                         const void *initial, uint32_t initial_size);
    FoundryResult (*world_remove_component)(FoundryEntity entity, FoundryComponentType type);
    FoundryResult (*world_has_component)(FoundryEntity entity, FoundryComponentType type,
                                         FoundryBool *out);

    FoundryResult (*world_register_system)(FoundryMod self, const FoundrySystemDesc *desc);
    /* Opens a query over one or more component types. The returned cursor names the query
     * until it ends, is recycled, or the world changes shape. A type the world does not
     * know is FOUNDRY_ERR_INVALID_HANDLE rather than a walk that quietly matches nothing.
     *
     * Iteration is driven by the FIRST named type, so name the most selective one first. */
    FoundryResult (*world_query_begin)(const FoundryComponentType *types, uint32_t count,
                                       FoundryCursor *out);
    FoundryResult (*world_query_next)(FoundryCursor *cursor, FoundryEntity *out);

    /* `entity_template` rather than `template`, which is a C++ keyword: this header has to
     * compile as C++ too, and a parameter name is documentation rather than ABI. */
    FoundryResult (*world_spawn)(FoundryContentId entity_template, FoundryEntity *out);
    FoundryResult (*world_spawn_scene)(FoundryContentId scene, uint32_t *out);
    /* Schema-described data for any savable component, read through the type's own
     * serializer rather than by casting its bytes — so it works for a type this build was
     * never compiled against. FOUNDRY_ERR_UNSUPPORTED for a type with no serializer, which
     * today means every type registered through `world_register_component`.
     *
     * The record is borrowed FOR THE CURRENT FRAME ONLY, and is the one borrow at this
     * boundary with that lifetime: it is serialized into the frame arena rather than read
     * out of a loaded package. Using it on a later frame is FOUNDRY_ERR_INVALID_HANDLE. */
    FoundryResult (*world_read_component)(FoundryEntity entity, FoundryComponentType type,
                                          FoundryRecord *out);
    /* The one raw-storage fast path: only the mod that registered `type` receives it, and
     * the pointer is invalid after the next structural world mutation. A marker type — one
     * registered with size zero — yields NULL and a size of zero, which is FOUNDRY_OK. */
    FoundryResult (*world_component_bytes)(FoundryMod self, FoundryEntity entity,
                                           FoundryComponentType type, void **out,
                                           uint32_t *size);

    /* -- Render2d --------------------------------------------------------------------- */

    FoundryResult (*render_texture_of_asset)(FoundryAsset asset, FoundryTexture *out);
    FoundryResult (*render_destroy_texture)(FoundryTexture texture);
    FoundryResult (*render_draw_sprite)(const FoundryRenderSprite *sprite);
    FoundryResult (*render_draw_text)(const FoundryRenderFont *font, FoundryStr text,
                                      const FoundryRenderTextOptions *options);
    FoundryResult (*render_add_view)(const FoundryRenderViewDesc *desc, FoundryView *out);
    FoundryResult (*render_select_view)(FoundryView view);
    FoundryResult (*render_camera_get)(FoundryRenderCamera *out);
    FoundryResult (*render_camera_set)(const FoundryRenderCamera *camera);
    FoundryResult (*render_world_to_screen)(FoundryRenderVec2 world, FoundryRenderVec2 *out);
    FoundryResult (*render_screen_to_world)(FoundryRenderVec2 screen, FoundryRenderVec2 *out);
    FoundryResult (*render_stats)(FoundryRenderStats *out);

    /* -- UI --------------------------------------------------------------------------- */

    FoundryResult (*ui_begin)(const FoundryUiRect *viewport);
    FoundryResult (*ui_end)(void);
    FoundryResult (*ui_push_id)(FoundryUiId id);
    FoundryResult (*ui_pop_id)(void);
    FoundryResult (*ui_begin_panel)(FoundryUiId id, const FoundryUiRect *bounds);
    FoundryResult (*ui_end_panel)(void);
    FoundryResult (*ui_begin_row)(FoundryUiId id, float height);
    FoundryResult (*ui_end_row)(void);
    FoundryResult (*ui_begin_scroll)(FoundryUiId id, const FoundryUiRect *bounds, float content);
    FoundryResult (*ui_end_scroll)(void);
    FoundryResult (*ui_label)(FoundryStr text);
    FoundryResult (*ui_button)(FoundryUiId id, FoundryStr text, FoundryBool *out);
    FoundryResult (*ui_checkbox)(FoundryUiId id, FoundryStr text, FoundryBool *checked,
                                 FoundryBool *changed);
    FoundryResult (*ui_slider)(FoundryUiId id, FoundryStr text, float *value, float min, float max,
                               FoundryBool *changed);
    FoundryResult (*ui_slider_int)(FoundryUiId id, FoundryStr text, int32_t *value, int32_t min,
                                   int32_t max, FoundryBool *changed);
    FoundryResult (*ui_separator)(void);
    FoundryResult (*ui_spacer)(float size);
    FoundryResult (*ui_collapsing_header)(FoundryUiId id, FoundryStr text, FoundryBool *open);
    FoundryResult (*ui_text_field)(FoundryUiId id, uint8_t *buffer, uint64_t capacity,
                                   uint64_t *length, FoundryBool *changed);
    FoundryResult (*ui_plot)(const float *samples, uint64_t count,
                             const FoundryUiPlotOptions *options);
    FoundryResult (*ui_style_get)(FoundryUiStyle *out);
    FoundryResult (*ui_style_set)(const FoundryUiStyle *style);
    FoundryResult (*ui_wants_keyboard)(FoundryBool *out);
    FoundryResult (*ui_wants_pointer)(FoundryBool *out);

    /* -- Audio ------------------------------------------------------------------------ */

    FoundryResult (*audio_play)(FoundryContentId id, float gain, float pan, float pitch,
                                FoundryBool looping, FoundryVoice *out);
    FoundryResult (*audio_stop)(FoundryVoice voice);
    FoundryResult (*audio_set_gain)(FoundryVoice voice, float gain);
    FoundryResult (*audio_set_pan)(FoundryVoice voice, float pan);
    FoundryResult (*audio_set_pitch)(FoundryVoice voice, float pitch);
    FoundryResult (*audio_set_master_gain)(float gain);

    /* -- Physics2d -------------------------------------------------------------------- */

    FoundryResult (*physics_create_body)(const FoundryPhysicsBodyDesc *desc, FoundryBody *out);
    FoundryResult (*physics_destroy_body)(FoundryBody body);
    FoundryResult (*physics_move_body)(FoundryBody body, FoundryPhysicsVec2 motion,
                                       FoundryPhysicsHit *hits, uint32_t capacity,
                                       FoundryPhysicsMoveResult *out);
    FoundryResult (*physics_query_point)(FoundryPhysicsVec2 point, uint32_t mask,
                                         FoundryPhysicsQueryHit *hits, uint32_t capacity,
                                         uint32_t *count, uint32_t *total);
    FoundryResult (*physics_query_aabb)(FoundryPhysicsVec2 min, FoundryPhysicsVec2 max,
                                        uint32_t mask, FoundryPhysicsQueryHit *hits,
                                        uint32_t capacity, uint32_t *count, uint32_t *total);
    FoundryResult (*physics_query_ray)(FoundryPhysicsVec2 from, FoundryPhysicsVec2 to,
                                       uint32_t mask, FoundryPhysicsHit *hits, uint32_t capacity,
                                       uint32_t *count, uint32_t *total);
    FoundryResult (*physics_body_contacts)(FoundryBody body, FoundryPhysicsQueryHit *hits,
                                           uint32_t capacity, uint32_t *count, uint32_t *total);
    /* Copies one `foundry:script` payload made by the host's exact built-in source
     * loader. `needed` and `revision` are required and are written for a valid asset
     * even when capacity is too small; that case returns FOUNDRY_ERR_LIMIT and copies
     * nothing. `(NULL, 0)` is the sizing probe. A successful copy has exactly `needed`
     * bytes and no terminator. Balance the asset reference with `asset_release`.
     *
     * A stale handle is FOUNDRY_ERR_INVALID_HANDLE. Another asset kind or loader is
     * FOUNDRY_ERR_UNSUPPORTED. An absent engine or source loader is
     * FOUNDRY_ERR_UNAVAILABLE. */
    FoundryResult (*script_source_copy)(FoundryAsset asset, uint8_t *buffer,
                                        uint64_t capacity, uint64_t *needed,
                                        uint64_t *revision);

    /* -- Mod management (v3) ---------------------------------------------------------- */

    /*
     * What a player has installed and chosen, answered when the host supplied its mod set.
     * A host that did not answers FOUNDRY_ERR_UNAVAILABLE to every call here.
     *
     * **Nothing here changes the running game.** A selection applies at the next start
     * (ADR-0040): this session keeps the packages it started with, which is what `loaded`
     * reports, while everything named `pending` describes the next start.
     *
     * Every walk's cursor is refused with FOUNDRY_ERR_INVALID_ARGUMENT after a successful
     * change, and every borrowed string lasts until one. Start the walk again.
     */

    /* Every copy of every package found, duplicates included: each folder the host searches,
     * in the host's order, and each folder's packages sorted by file name. */
    FoundryResult (*mods_installed_next)(FoundryCursor *cursor, FoundryModInfo *out);
    /* The player's list, in the player's order, which is the order `mods_move` edits. The
     * next start loads it in this order wherever dependencies allow. */
    FoundryResult (*mods_pending_next)(FoundryCursor *cursor, FoundryModPending *out);
    /* The dependencies of `package`, in its manifest's order. Asked of the copy the next start
     * would load, or of the first copy found when none would. FOUNDRY_ERR_NOT_FOUND when no
     * copy is installed. */
    FoundryResult (*mods_requirement_next)(FoundryContentId package, FoundryCursor *cursor,
                                           FoundryModRequirement *out);
    /* Every record `package` provides that another package in the pending order provides
     * too, sorted by the record's spelling. `package` won when it is `winner`. Nothing, not
     * an error, for a package that would not load. */
    FoundryResult (*mods_conflict_next)(FoundryContentId package, FoundryCursor *cursor,
                                        FoundryModConflict *out);
    /* Every package in the pending order that provides `record`, in load order; the last is
     * the winner. Nothing for a record no package provides. */
    FoundryResult (*mods_provider_next)(FoundryContentId record, FoundryCursor *cursor,
                                        FoundryModProvider *out);
    /* Every profile, by key, including ones whose files cannot be used. */
    FoundryResult (*mods_profile_next)(FoundryCursor *cursor, FoundryModProfile *out);
    FoundryResult (*mods_profile_active)(FoundryModProfileState *out);

    /*
     * Changes. **Each one answers FOUNDRY_ERR_REFUSED unless the host granted writes** when
     * it supplied the set. A host that shows its own mod screen grants them; one without a
     * screen has no reason to. The grant is the host's, made once, and not per mod.
     *
     * Consent to run a package's native code is not here and never will be: it is the
     * player's, given on the host's own screen, and no code can grant it to itself.
     */

    /* Enables a package at the end of the player's list, or removes it from the list. Either
     * is a no-op when already so. A required package is FOUNDRY_ERR_REFUSED, and enabling an
     * id that no installed package or profile has ever named is FOUNDRY_ERR_NOT_FOUND. */
    FoundryResult (*mods_set_enabled)(FoundryContentId id, FoundryBool enabled);
    /* Moves an enabled package to index `to` of the player's list, clamped to its end. Any
     * index is accepted: `pending_position` shows where dependencies let it land.
     * FOUNDRY_ERR_NOT_FOUND when the player has not enabled it. */
    FoundryResult (*mods_move)(FoundryContentId id, uint32_t to);
    /* Discards every pending change, the pending profile included. */
    FoundryResult (*mods_revert)(void);
    /* Writes the pending selection into the pending profile and makes it the one the next
     * start uses. FOUNDRY_ERR_UNAVAILABLE when the host keeps no profiles.
     * FOUNDRY_ERR_INTERNAL when the profile was written but the host could not record that
     * the next start should use it. */
    FoundryResult (*mods_apply)(void);
    /* Profiles. A name is 1 to 64 bytes of UTF-8 without control characters, or
     * FOUNDRY_ERR_INVALID_ARGUMENT. Create and copy write at once, under the smallest
     * unused key, select nothing, and answer FOUNDRY_ERR_LIMIT past 64 profiles. A copy of
     * the pending profile includes its unapplied changes. */
    FoundryResult (*mods_profile_create)(FoundryStr name, uint32_t *out);
    FoundryResult (*mods_profile_copy)(uint32_t source, FoundryStr name, uint32_t *out);
    /* Written at once. */
    FoundryResult (*mods_profile_rename)(uint32_t key, FoundryStr name);
    /* FOUNDRY_ERR_REFUSED for the saved or the pending profile, so the last one never goes. */
    FoundryResult (*mods_profile_delete)(uint32_t key);
    /* Makes `key` the pending profile and its list the pending list, dropping unapplied
     * changes. FOUNDRY_ERR_REFUSED for a profile whose file cannot be used. */
    FoundryResult (*mods_profile_select)(uint32_t key);

    /* -- Content themes and the game widget set (v3) ------------------------------------ */

    /*
     * A theme is content: a `foundry:ui_theme` record naming an atlas, a font, sizes,
     * colours, nine-slice patches and named icons. Any package may override it.
     *
     * Resolving one returns a handle the host owns, with the theme's textures held. There is
     * no release: the host keeps up to 16 at once and lets them all go when
     * `content_generation` moves, after which each handle is FOUNDRY_ERR_INVALID_HANDLE and
     * the theme stack is emptied. Resolve again then; the same id returns the same handle
     * until it does.
     *
     * FOUNDRY_ERR_NOT_FOUND for an id no package provides, and FOUNDRY_ERR_REFUSED for a
     * record of another schema or a theme whose fields fail validation, which the host's log
     * names. FOUNDRY_ERR_REFUSED inside a frame.
     */
    FoundryResult (*ui_theme_resolve)(FoundryContentId id, FoundryTheme *out);
    /* Makes a theme's style and skin the context's for the frames that follow, up to 8
     * deep; `ui_theme_pop` restores what was there. **Only between frames**: one frame is
     * drawn with one font and one atlas, so both answer FOUNDRY_ERR_REFUSED inside one. */
    FoundryResult (*ui_theme_push)(FoundryTheme theme);
    FoundryResult (*ui_theme_pop)(void);
    /* Everything described inside is drawn faded and takes no hover, press or focus, while
     * still keeping the pointer from reaching the game. Nests. `ui_end` closes any left
     * open and answers FOUNDRY_ERR_REFUSED. */
    FoundryResult (*ui_begin_disabled)(void);
    FoundryResult (*ui_end_disabled)(void);
    /* The part of the current region not yet used: `x` and `y` are where the next widget
     * goes. How a caller finds where the rows of a reorder list begin. */
    FoundryResult (*ui_region_remaining)(FoundryUiRect *out);
    /* A row of tabs. `*selected` is the tab drawn selected on the way in, below `count`, and
     * the one to draw next frame on the way out. At most 256. A tab's identity is `id` and
     * its index, never its label. */
    FoundryResult (*ui_tabs)(FoundryUiId id, const FoundryStr *labels, uint32_t count,
                             uint32_t *selected);
    /* A full-width row that knows whether it is selected. `*clicked` on a completed click. */
    FoundryResult (*ui_selectable)(FoundryUiId id, FoundryStr text, FoundryBool selected,
                                   FoundryBool *clicked);
    /* Reorder grips over `count` rows the caller has already described in a vertical
     * region, each one line high and separated by the style's spacing. `bounds` covers them
     * all, from where the first began. Dragging a grip draws an insertion line, may leave the
     * list, and completes a move on release. */
    FoundryResult (*ui_reorder_list)(FoundryUiId id, const FoundryUiRect *bounds,
                                     uint32_t count, FoundryUiReorderMove *out);
    /* A button that moves row `index` of `count` one way. It draws disabled, and never
     * completes a move, when that move is impossible. */
    FoundryResult (*ui_reorder_button)(FoundryUiId id, FoundryStr text, uint32_t index,
                                       uint32_t count, FoundryUiReorderDirection direction,
                                       FoundryUiReorderMove *out);
    /* The pushed theme's icon called `name`, drawn at `size`. `*found` is false for a name
     * the theme lacks, and the space is kept anyway, so an absent optional icon moves no
     * column after it. Both icon and image answer FOUNDRY_ERR_REFUSED in a frame with no
     * theme pushed around it: an atlas is only ever the pushed theme's. */
    FoundryResult (*ui_icon)(FoundryStr name, FoundryUiVec2 size, FoundryUiColor tint,
                             FoundryBool *found);
    /* A region of the pushed theme's atlas, drawn at `size`. */
    FoundryResult (*ui_image)(const FoundryUiImageSource *source, FoundryUiVec2 size,
                              FoundryUiColor tint);

    /* -- Authoring: workspaces (v4, ADR-0042) ------------------------------------------ */

    /* The workspaces this host granted, in a stable order. Nothing here opens one: a
     * workspace is a directory the application decided to grant, and a client that could
     * name a path would be a client with a private path into the filesystem. */
    FoundryResult (*author_workspace_next)(FoundryCursor *cursor, FoundryWorkspace *out);
    FoundryResult (*author_workspace_info)(FoundryWorkspace workspace,
                                           FoundryAuthorWorkspaceInfo *out);
    FoundryResult (*author_workspace_revision)(FoundryWorkspace workspace, uint64_t *out);
    /* The bounds this workspace was configured with, so a FOUNDRY_ERR_LIMIT can be
     * explained rather than guessed at. */
    FoundryResult (*author_workspace_limits)(FoundryWorkspace workspace,
                                             FoundryAuthorLimits *out);

    /* -- Authoring: documents ---------------------------------------------------------- */

    FoundryResult (*author_document_next)(FoundryWorkspace workspace, FoundryCursor *cursor,
                                          FoundryDocument *out);
    FoundryResult (*author_document_info)(FoundryDocument document,
                                          FoundryAuthorDocumentInfo *out);
    /* A new `.fdt` file, named relative to the package root, in a directory that already
     * exists. It lives in memory until a save publishes it. */
    FoundryResult (*author_document_create)(FoundryWorkspace workspace,
                                            uint64_t expected_revision, FoundryStr path,
                                            FoundryDocument *out);
    /* Adopt the bytes on disk. Refused while the draft is dirty: discard first, which is a
     * separate deliberate action. Both answer FOUNDRY_OK with the unchanged revision when
     * there was nothing to do. */
    FoundryResult (*author_document_refresh)(FoundryDocument document,
                                             uint64_t expected_revision, uint64_t *revision);
    /* Restore the last saved baseline and clear the history, as one revisioned action. */
    FoundryResult (*author_document_discard)(FoundryDocument document,
                                             uint64_t expected_revision, uint64_t *revision);
    FoundryResult (*author_document_copy_source)(FoundryDocument document, uint8_t *buffer,
                                                 uint64_t capacity, uint64_t *needed);

    /* -- Authoring: the schema tree ---------------------------------------------------- */

    /* Every schema an author may write in this package, by the spelling that goes in the
     * file: the engine's own, every dependency's, and every one this package declares. */
    FoundryResult (*author_schema_next)(FoundryWorkspace workspace, FoundryCursor *cursor,
                                        FoundrySchemaNode *out);
    FoundryResult (*author_schema_find)(FoundryWorkspace workspace, FoundryStr name,
                                        FoundrySchemaNode *out);
    FoundryResult (*author_schema_node_info)(FoundrySchemaNode node,
                                             FoundryAuthorSchemaNodeInfo *out);
    /* One field of a schema or of a nested block, or — for a list — its element type,
     * which is its one child. */
    FoundryResult (*author_schema_node_child)(FoundrySchemaNode node, uint32_t index,
                                              FoundrySchemaNode *out);
    /* The declared default as a traversable value, or FOUNDRY_ERR_NOT_FOUND. */
    FoundryResult (*author_schema_node_default)(FoundrySchemaNode node,
                                                FoundrySourceNode *out);

    /* -- Authoring: the source, dependency and preview trees --------------------------- */

    /* The record definitions written in this document. An imported record belongs to the
     * file it was written in and is walked there. */
    FoundryResult (*author_record_next)(FoundryDocument document, FoundryCursor *cursor,
                                        FoundrySourceNode *out);
    FoundryResult (*author_dependency_next)(FoundryWorkspace workspace, FoundryCursor *cursor,
                                            FoundryAuthorPackageInfo *out);
    FoundryResult (*author_dependency_record_next)(FoundryWorkspace workspace,
                                                   uint32_t package, FoundryCursor *cursor,
                                                   FoundrySourceNode *out);
    /* The records the last preview activation published, read through the same node calls
     * as a draft. FOUNDRY_ERR_UNAVAILABLE without a preview grant, FOUNDRY_ERR_NOT_FOUND
     * before anything has been activated. */
    FoundryResult (*author_preview_record_next)(FoundryWorkspace workspace,
                                                FoundryCursor *cursor,
                                                FoundrySourceNode *out);
    FoundryResult (*author_node_info)(FoundrySourceNode node, FoundryAuthorNodeInfo *out);
    FoundryResult (*author_node_child)(FoundrySourceNode node, uint32_t index,
                                       FoundrySourceNode *out);
    FoundryResult (*author_node_field)(FoundrySourceNode node, FoundryStr name,
                                       FoundrySourceNode *out);
    /* The exact value, as text plus its declared type. FOUNDRY_ERR_UNSUPPORTED for a
     * container, which `author_node_info` already describes. */
    FoundryResult (*author_node_scalar)(FoundrySourceNode node, FoundryAuthorValue *out);
    /* The same text, into the caller's buffer: what to use rather than keeping a borrow. */
    FoundryResult (*author_node_copy_text)(FoundrySourceNode node, uint8_t *buffer,
                                           uint64_t capacity, uint64_t *needed);

    /* -- Authoring: commands ----------------------------------------------------------- */

    /*
     * Every command carries the revision the caller believes it is editing, and a stale one
     * is FOUNDRY_ERR_REFUSED with nothing changed. Each is atomic in memory: a failure
     * leaves the old bytes, the old revision and the whole history intact.
     *
     * Each also invalidates **every** outstanding node handle, including ones it did not
     * touch, because a node is a position in a parse and the command replaced the parse.
     */
    FoundryResult (*author_record_create)(FoundryDocument document, uint64_t expected_revision,
                                          FoundryStr schema, FoundryStr id,
                                          FoundryAuthorEdit *out);
    FoundryResult (*author_record_duplicate)(FoundrySourceNode record,
                                             FoundryDocument destination,
                                             uint64_t expected_revision, FoundryStr id,
                                             FoundryAuthorEdit *out);
    /* A whole-record override of a read-only dependency definition, copied exactly. A
     * future upstream field is not merged into it later; the client says so. */
    FoundryResult (*author_record_override)(FoundrySourceNode dependency_record,
                                            FoundryDocument destination,
                                            uint64_t expected_revision,
                                            FoundryAuthorEdit *out);
    FoundryResult (*author_record_delete)(FoundrySourceNode record, uint64_t expected_revision,
                                          FoundryAuthorEdit *out);
    FoundryResult (*author_value_set)(FoundrySourceNode node, uint64_t expected_revision,
                                      const FoundryAuthorValue *value, FoundryAuthorEdit *out);
    FoundryResult (*author_value_unset)(FoundrySourceNode node, uint64_t expected_revision,
                                        FoundryAuthorEdit *out);
    FoundryResult (*author_list_insert)(FoundrySourceNode list, uint64_t expected_revision,
                                        uint32_t index, const FoundryAuthorValue *value,
                                        FoundryAuthorEdit *out);
    FoundryResult (*author_list_remove)(FoundrySourceNode list, uint64_t expected_revision,
                                        uint32_t index, FoundryAuthorEdit *out);
    FoundryResult (*author_list_move)(FoundrySourceNode list, uint64_t expected_revision,
                                      uint32_t from, uint32_t to, FoundryAuthorEdit *out);
    FoundryResult (*author_undo)(FoundryWorkspace workspace, uint64_t expected_revision,
                                 FoundryAuthorEdit *out);
    FoundryResult (*author_redo)(FoundryWorkspace workspace, uint64_t expected_revision,
                                 FoundryAuthorEdit *out);

    /* -- Authoring: persistence -------------------------------------------------------- */

    /* One file, published atomically. `durable` and `outcome` are separate answers: a
     * publication that succeeded with weaker crash durability is not a failure. */
    FoundryResult (*author_save_document)(FoundryDocument document, uint64_t expected_revision,
                                          FoundryAuthorSaveResult *out);
    /* Every dirty file, in stable relative-name order, stopping at the first failure. */
    FoundryResult (*author_save_all)(FoundryWorkspace workspace, uint64_t expected_revision,
                                     FoundryAuthorSaveAll *out);
    /* What the last save-all did, file by file. */
    FoundryResult (*author_save_entry_next)(FoundryWorkspace workspace, FoundryCursor *cursor,
                                            FoundryAuthorSaveEntry *out);

    /* -- Authoring: diagnostics -------------------------------------------------------- */

    /* Compile the current drafts without keeping anything. The diagnostics are the answer;
     * the result code says only whether the attempt could be made. */
    FoundryResult (*author_validate)(FoundryWorkspace workspace, uint64_t expected_revision);
    /* The last operation's diagnostic snapshot, readable until the next operation replaces
     * it. Nothing here requires scraping a log. */
    FoundryResult (*author_diagnostic_next)(FoundryWorkspace workspace, FoundryCursor *cursor,
                                            FoundryAuthorDiagnostic *out);

    /* -- Authoring: products ----------------------------------------------------------- */

    /* Compile the **saved** bytes into a private candidate. Refused while any document is
     * dirty or has changed on disk. A successful build is kept until it is released. */
    FoundryResult (*author_build)(FoundryWorkspace workspace, uint64_t expected_revision,
                                  FoundryBuild *out);
    FoundryResult (*author_build_info)(FoundryBuild build, FoundryAuthorBuildInfo *out);
    /* Refused while a preview is holding this build: releasing deletes the files the
     * loaded content is reading. */
    FoundryResult (*author_build_release)(FoundryBuild build);
    FoundryResult (*author_export_next)(FoundryWorkspace workspace, FoundryCursor *cursor,
                                        FoundryAuthorExportInfo *out);
    /* Write a build to one of the destinations the host configured, by its number. Files
     * are replaced one at a time and `*written` says how many were, so a partial
     * publication is reported rather than implied. */
    FoundryResult (*author_build_export)(FoundryBuild build, uint32_t destination,
                                         uint32_t *written);
    /* Ask the host to make this build the loaded content. FOUNDRY_ERR_UNAVAILABLE where the
     * host granted no preview; FOUNDRY_ERR_REFUSED when it declined, in which case whatever
     * was loaded before still is. */
    FoundryResult (*author_preview_activate)(FoundryBuild build);
    FoundryResult (*author_preview_info)(FoundryWorkspace workspace,
                                         FoundryAuthorPreviewInfo *out);

    /* -- Networking: grants (v5) ------------------------------------------------------- */

    /*
     * Every call answers FOUNDRY_ERR_UNAVAILABLE where the host supplied no network service,
     * and FOUNDRY_ERR_REFUSED for a grant the host did not publish, or any handle into a
     * session on one. Pumping is the host's: nothing here waits or does network work.
     */

    /* The grants this host published, in the order it gave them. */
    FoundryResult (*net_grant_next)(FoundryCursor *cursor, FoundryNetGrantInfo *out);

    /* -- Networking: sessions ---------------------------------------------------------- */

    /* A session by grant, at most one per grant. FOUNDRY_ERR_NOT_FOUND for a grant the
     * service does not hold. */
    FoundryResult (*net_session_create)(FoundryContentId grant, FoundryNetSession *out);
    /* Ends it now: its listener, every peer and every event still queued for it. */
    FoundryResult (*net_session_close)(FoundryNetSession session);
    FoundryResult (*net_session_info)(FoundryNetSession session, FoundryNetSessionInfo *out);

    /* -- Networking: channels ---------------------------------------------------------- */

    /* While the session is configuring. Unique, bounded, and at most one latest-state
     * channel, which must run server to client. */
    FoundryResult (*net_channel_register)(FoundryNetSession session,
                                          const FoundryNetChannelDesc *desc);
    /* In registration order while configuring; in id order once frozen. */
    FoundryResult (*net_channel_next)(FoundryNetSession session, FoundryCursor *cursor,
                                      FoundryNetChannelDesc *out);

    /* -- Networking: starting ---------------------------------------------------------- */

    /* A server session listens at its grant's endpoint, freezing its channels. */
    FoundryResult (*net_session_listen)(FoundryNetSession session);
    /* A client session connects to its grant's server. It may connect again once its last
     * connection has ended, as a fresh participant. */
    FoundryResult (*net_session_connect)(FoundryNetSession session, FoundryNetPeer *out);

    /* -- Networking: peers ------------------------------------------------------------- */

    /* A session's peers in slot order. A connection added or removed during the walk makes
     * the cursor FOUNDRY_ERR_INVALID_ARGUMENT; begin again. */
    FoundryResult (*net_peer_next)(FoundryNetSession session, FoundryCursor *cursor,
                                   FoundryNetPeer *out);
    FoundryResult (*net_peer_info)(FoundryNetPeer peer, FoundryNetPeerInfo *out);
    /* `reason` is a FOUNDRY_NET_DISCONNECT_ value, told to the peer if it can still be. */
    FoundryResult (*net_peer_disconnect)(FoundryNetPeer peer, int32_t reason);

    /* -- Networking: events and statistics --------------------------------------------- */

    /* The oldest event of a published session; FOUNDRY_END when there is none. Every
     * connection's events were reserved when it could first produce them, so none is
     * dropped — and a consumer that stops reading them stops new peers being admitted. */
    FoundryResult (*net_event_next)(FoundryNetEvent *out);
    FoundryResult (*net_stats)(FoundryNetStats *out);

    /* -- Networking: initial state ----------------------------------------------------- */

    /* A server sends a synchronizing peer its one complete baseline, stamped with the tick
     * it describes, on the session's latest-state channel. Never replaced. */
    FoundryResult (*net_baseline_send)(FoundryNetPeer peer, uint64_t tick, const void *bytes,
                                       uint32_t size);
    /* A client acknowledges the baseline it took and applied, by the sequence and tick its
     * delivery named. Only this activates the peer. */
    FoundryResult (*net_baseline_acknowledge)(FoundryNetPeer peer, uint64_t sequence,
                                              uint64_t tick);

    /* -- Networking: sending ----------------------------------------------------------- */

    /* A server publishes a peer's newest complete state, copied. It replaces one not yet
     * sent, waits behind the baseline until activation, and may not go back in ticks. */
    FoundryResult (*net_state_publish)(FoundryNetPeer peer, uint64_t tick, const void *bytes,
                                       uint32_t size);
    /* A reliable message to an active peer, copied: from a client, a command. `*number`
     * counts from 1 on this connection. FOUNDRY_ERR_LIMIT when the queue is full; an
     * accepted message is never dropped, and is not proof the other side applied it. */
    FoundryResult (*net_command_send)(FoundryNetPeer peer, FoundryContentId channel,
                                      const void *bytes, uint32_t size, uint64_t *number);

    /* -- Networking: receiving --------------------------------------------------------- */

    /* What a client would take next, or FOUNDRY_END. FOUNDRY_ERR_REFUSED on a server,
     * whose commands arrive only as admitted batches. */
    FoundryResult (*net_delivery_next)(FoundryNetPeer peer, FoundryNetDelivery *out);
    /* Takes it, copying its payload. `*needed` is always set; a short buffer is
     * FOUNDRY_ERR_LIMIT and takes nothing. */
    FoundryResult (*net_delivery_take)(FoundryNetPeer peer, uint8_t *buffer, uint64_t capacity,
                                       uint64_t *needed, FoundryNetDelivery *out);

    /* -- Networking: admission --------------------------------------------------------- */

    /* Freezes a server session's commands for `tick`, which strictly increases, replacing
     * the previous batch: at most the per-peer budget from each active peer, ordered by
     * participant and then number. What is left waits for a later tick. */
    FoundryResult (*net_batch_admit)(FoundryNetSession session, uint64_t tick, uint32_t *count);
    FoundryResult (*net_batch_command)(FoundryNetSession session, uint32_t index,
                                       FoundryNetCommand *out);
    FoundryResult (*net_batch_copy)(FoundryNetSession session, uint32_t index, uint8_t *buffer,
                                    uint64_t capacity, uint64_t *needed);
} FoundryApi_v5;

/* M25 public3d.md §5–§9: column-major matrices, metres, radians, +Y up, -Z forward.
 * Light kind: 0 directional, 1 point, 2 spot. Shape: 0 sphere, 1 capsule, 2 box.
 * Body: 0 static, 1 kinematic. Parent mode: 0 local, 1 keep-world.
 * Unused shape members and reserved fields must be zero. Capsule half_height may be zero.
 * No light these calls make may cast a shadow: render3d_light_create_ex (v10) makes one that does.
 * A light of every kind, not only a spot, needs 0 <= inner_cone < outer_cone <= pi/2, each
 * colour channel in [0, 1], and intensity and range >= 0; a zeroed light is INVALID_ARGUMENT.
 * Mutations require an identified native callback scope and ownership; creation's self
 * must match that scope. Reads/queries need no caller. Stale = INVALID_HANDLE;
 * foreign or unscoped mutations = REFUSED. Character bodies cannot be changed through
 * body calls. Reading a hull/mesh body = UNSUPPORTED. Outputs change only on OK.
 * Query misses set hit=0 and a zero hit value. Overlap writes min(total, capacity), in
 * body-handle order; total reports truncation, capacity <= 4096. Native code is unsandboxed.
 */
typedef struct { uint64_t bits; } FoundryInstance;
typedef struct { uint64_t bits; } FoundryLight;
typedef struct { uint64_t bits; } FoundryBody3D;
typedef struct { uint64_t bits; } FoundryCharacter;

typedef struct FoundryVec3 {
    float x;
    float y;
    float z;
} FoundryVec3;

typedef struct FoundryQuat {
    float x;
    float y;
    float z;
    float w;
} FoundryQuat;

typedef struct FoundryMat4 {
    float elements[16];
} FoundryMat4;

typedef struct FoundryTransform {
    FoundryVec3 translation;
    FoundryQuat rotation;
    FoundryVec3 scale;
} FoundryTransform;

typedef struct FoundryPose3D {
    FoundryVec3 position;
    FoundryQuat rotation;
} FoundryPose3D;

typedef struct FoundryCamera3D {
    FoundryVec3 position;
    FoundryQuat rotation;
    float fov_y;
    float near;
    float far;
    uint32_t width;
    uint32_t height;
} FoundryCamera3D;

typedef struct FoundryLight3D {
    int32_t kind;
    FoundryVec3 color;
    float intensity;
    float range;
    float inner_cone;
    float outer_cone;
    FoundryVec3 position;
    FoundryQuat rotation;
    FoundryBool casts_shadow;
    uint8_t reserved[3];
} FoundryLight3D;

typedef struct FoundryShape3D {
    int32_t kind;
    float radius;
    float half_height;
    FoundryVec3 half_extents;
} FoundryShape3D;

typedef struct FoundryFilter3D {
    uint32_t mask;
    uint32_t reserved;
    FoundryBody3D ignore;
} FoundryFilter3D;

typedef struct FoundryBody3DDesc {
    FoundryShape3D shape;
    FoundryPose3D pose;
    int32_t kind;
    uint32_t layer;
    uint32_t mask;
    uint64_t user;
} FoundryBody3DDesc;

typedef struct FoundryRayHit3D {
    float distance;
    FoundryVec3 point;
    FoundryVec3 normal;
    FoundryVec3 surface_normal;
    FoundryBody3D body;
    uint64_t user;
    uint32_t triangle;
    FoundryBool started_inside;
    uint8_t reserved[3];
} FoundryRayHit3D;

typedef struct FoundryHit3D {
    float fraction;
    FoundryVec3 point;
    FoundryVec3 normal;
    FoundryVec3 surface_normal;
    FoundryBody3D body;
    uint64_t user;
    uint32_t triangle;
    FoundryBool started_inside;
    uint8_t reserved[3];
} FoundryHit3D;

typedef struct FoundryOverlap3D {
    FoundryBody3D body;
    uint64_t user;
    uint32_t triangle;
    uint32_t reserved;
} FoundryOverlap3D;

typedef struct FoundryCharacterConfig {
    float radius;
    float height;
    float max_slope;
    float step_height;
    float snap_distance;
    float max_move;
    uint32_t layer;
    uint32_t mask;
} FoundryCharacterConfig;

typedef struct FoundryCharacterMove {
    FoundryVec3 feet;
    FoundryVec3 ground_normal;
    FoundryBody3D ground_body;
    uint64_t ground_user;
    uint32_t ground_triangle;
    uint32_t walls;
    float stepped;
    FoundryBool grounded;
    FoundryBool ceiling;
    FoundryBool snapped;
    FoundryBool depenetrated;
    FoundryBool stuck;
    uint8_t reserved[7];
} FoundryCharacterMove;

/* v5 unchanged followed by 28 calls; version=6, size=sizeof(FoundryApi_v6). */
typedef struct FoundryApi_v6 {
    /* Always 6, and `sizeof(FoundryApi_v6)` as the host built it. Both are redundant with
     * `get_api`, and both are here for the case the query cannot reach: a crash dump on a
     * player's machine, where the one thing worth knowing is whether the mod was built
     * against this header. Eight bytes, and every other answer involves asking the player to
     * reproduce something. */
    uint32_t version;
    uint32_t size;

    /* -- Results and logging ----------------------------------------------------------- */

    /* The name of a result code — "FOUNDRY_ERR_NOT_FOUND" — so a mod can log legibly without
     * shipping its own copy of the table and letting it go stale. Empty for a code this host
     * has never issued, which is the honest answer rather than an invented one. Always
     * available: it needs no subsystem. */
    FoundryStr (*result_name)(FoundryResult result);

    /* Writes one line to the engine's log, tagged with the mod's own scope. Available on a
     * host with no subsystems at all, deliberately: a mod refusing itself has to be able to
     * say why. */
    FoundryResult (*log_write)(FoundryMod self, FoundryLogLevel level, FoundryStr message);

    /* Walks the in-memory log ring, oldest first, from a cursor starting at
     * FOUNDRY_CURSOR_BEGIN. Returns FOUNDRY_END when there is nothing more. */
    FoundryResult (*log_next)(FoundryCursor *cursor, FoundryLogRecord *out);

    /* -- Content identity -------------------------------------------------------------- */

    /* Hashes a `namespace:name` string, validating its shape first — the same validation the
     * content compiler applies, so a string this refuses would never have compiled either.
     * `foundry_content_id` in this header hashes without validating; this is the checked
     * form, and needs no subsystem. */
    FoundryResult (*id_from_string)(FoundryStr text, FoundryContentId *out);

    /* The spelling of an id, borrowed from the package that supplied it. FOUNDRY_ERR_NOT_FOUND
     * when nothing loaded carries that id: a hash cannot be reversed, so an id nobody spells
     * has no name to give. */
    FoundryResult (*id_to_string)(FoundryContentId id, FoundryStr *out);

    /* The same spelling, copied into the caller's buffer, for a mod that needs the bytes past
     * the call. Writes `*needed` with the length whether or not it fitted and returns
     * FOUNDRY_ERR_LIMIT rather than truncating — silent truncation of a name is how a mod
     * ships with a bug nobody can see. `buffer` may be NULL when `capacity` is 0, which is
     * how a caller asks for the length alone. */
    FoundryResult (*id_copy_string)(FoundryContentId id, uint8_t *buffer, uint64_t capacity,
                                    uint64_t *needed);

    /* -- The frame --------------------------------------------------------------------- */

    /* The engine's frame counter, which is what a log line's `frame` stamp lines up with. */
    FoundryResult (*frame_index)(uint64_t *out);

    /* Wall-clock length of the previous frame. **Presentation only.** Simulation time is the
     * tick, never this: a mod that integrates motion against a wall clock has made its own
     * behaviour depend on how fast the machine is. */
    FoundryResult (*frame_delta_ns)(uint64_t *out);

    /* Total simulated time, which is an exact multiple of the tick and is therefore the same
     * number on every machine that ran the same ticks. */
    FoundryResult (*elapsed_ns)(uint64_t *out);

    /* The exact length of one simulation step. Nanoseconds rather than a rate in hertz,
     * because the engine's timestep is an exact rational and a rounded rate would not
     * reproduce it. */
    FoundryResult (*tick_delta_ns)(uint64_t *out);

    /* -- The profiler ------------------------------------------------------------------ */

    /* Opens a named timing span, so a mod's own work appears in the profiler beside the
     * engine's. Strictly nested, and every span a mod opens it must close. */
    FoundryResult (*scope_begin)(FoundryStr name);

    /* Closes the innermost span this mod opened. FOUNDRY_ERR_REFUSED when none is open,
     * rather than closing one the engine or the game opened. */
    FoundryResult (*scope_end)(void);

    /* -- Memory ------------------------------------------------------------------------ */

    /* Opens a named counter in the engine's memory report. The name is copied. */
    FoundryResult (*memory_counter_open)(FoundryMod self, FoundryStr name,
                                         FoundryMemoryCounter *out);

    /* Publishes a mod's own numbers into a counter it opened. */
    FoundryResult (*memory_counter_set)(FoundryMemoryCounter counter,
                                        const FoundryMemoryStats *stats);

    /* -- Content ----------------------------------------------------------------------- */

    /* Bumped whenever content changes under the program — a hot reload, a package added.
     * **The one signal a mod needs**: anything derived from content, including every record
     * handle and every borrowed string, is derived again when this moves. */
    FoundryResult (*content_generation)(uint64_t *out);

    /* The record a content id names, after every package has been merged and every override
     * applied. What a mod gets is the definition that *won*, which is the same one the game
     * sees — there is no privileged view. */
    FoundryResult (*content_find)(FoundryContentId id, FoundryRecord *out);

    /* Every record, in merge order. */
    FoundryResult (*content_next)(FoundryCursor *cursor, FoundryRecord *out);

    /* Every record of one schema, in merge order. How a mod finds "all the items" without
     * knowing what any package called them. */
    FoundryResult (*content_next_of_schema)(FoundrySchemaId schema, FoundryCursor *cursor,
                                            FoundryRecord *out);

    /* -- Reading a record -------------------------------------------------------------- */

    /*
     * A record is read by asking its schema what each field is and then calling the matching
     * reader. That is how a mod reads a record type it has never heard of — including one
     * another mod declared — and it is what the debug overlay's inspector already does.
     *
     * A field a record does not carry answers FOUNDRY_ERR_NOT_FOUND, which is different from
     * a field that is not in the schema at all (FOUNDRY_ERR_INVALID_ARGUMENT) and different
     * again from asking for it with the wrong reader (also INVALID_ARGUMENT). A record
     * written against an older version of its schema answers newer fields with their
     * declared defaults, which is what makes a schema able to grow.
     */

    /* A nested block has no identity of its own — that is what nested means — so `record_id`,
     * `record_name` and `record_package` answer FOUNDRY_ERR_NOT_FOUND for one. */
    FoundryResult (*record_id)(FoundryRecord record, FoundryContentId *out);
    FoundryResult (*record_name)(FoundryRecord record, FoundryStr *out);
    FoundryResult (*record_schema)(FoundryRecord record, FoundrySchemaId *out);
    FoundryResult (*record_package)(FoundryRecord record, FoundryPackage *out);

    FoundryResult (*record_field_count)(FoundryRecord record, uint32_t *out);
    FoundryResult (*record_field_index)(FoundryRecord record, FoundryStr name, uint32_t *out);
    FoundryResult (*record_field_name)(FoundryRecord record, uint32_t field, FoundryStr *out);
    FoundryResult (*record_field_type)(FoundryRecord record, uint32_t field,
                                       FoundryFieldType *out);
    /* Whether the record actually carries a value for the field, as opposed to the field
     * being absent. A missing optional field and a field set to its default are different
     * things, and collapsing them would make "this item drops nothing" and "this item's drop
     * was never specified" indistinguishable. */
    FoundryResult (*record_field_present)(FoundryRecord record, uint32_t field,
                                          FoundryBool *out);

    FoundryResult (*record_get_bool)(FoundryRecord record, uint32_t field, FoundryBool *out);
    /* Every signed integer field, widened. What the file stores is what the schema declared;
     * this is what covers all of them. */
    FoundryResult (*record_get_i64)(FoundryRecord record, uint32_t field, int64_t *out);
    FoundryResult (*record_get_u64)(FoundryRecord record, uint32_t field, uint64_t *out);
    FoundryResult (*record_get_f32)(FoundryRecord record, uint32_t field, float *out);
    /* Borrowed from the package's own bytes, and not NUL-terminated. */
    FoundryResult (*record_get_string)(FoundryRecord record, uint32_t field, FoundryStr *out);
    /* The second of the two calls in `_v1` that copy rather than borrow. Same rules as
     * `id_copy_string`: `needed` is always written, and too small is a refusal. */
    FoundryResult (*record_copy_string)(FoundryRecord record, uint32_t field, uint8_t *buffer,
                                        uint64_t capacity, uint64_t *needed);
    FoundryResult (*record_get_id)(FoundryRecord record, uint32_t field, FoundryContentId *out);

    /* An inline struct, as something that answers the same field calls one level down. This
     * composes to any depth and needs no path language invented for the boundary.
     *
     * The view it hands back is borrowed like everything else here, and it is borrowed from a
     * ring: it stays valid until enough further views have been opened to recycle its slot,
     * and a recycled one answers FOUNDRY_ERR_INVALID_HANDLE rather than reading whatever now
     * sits there. Reading a record never needs more than a few at once. */
    FoundryResult (*record_nested)(FoundryRecord record, uint32_t field, FoundryRecord *out);

    FoundryResult (*record_list_len)(FoundryRecord record, uint32_t field, uint32_t *out);
    FoundryResult (*record_list_get_i64)(FoundryRecord record, uint32_t field, uint32_t index,
                                         int64_t *out);
    FoundryResult (*record_list_get_f32)(FoundryRecord record, uint32_t field, uint32_t index,
                                         float *out);
    FoundryResult (*record_list_get_string)(FoundryRecord record, uint32_t field,
                                            uint32_t index, FoundryStr *out);
    FoundryResult (*record_list_get_id)(FoundryRecord record, uint32_t field, uint32_t index,
                                        FoundryContentId *out);
    FoundryResult (*record_list_nested)(FoundryRecord record, uint32_t field, uint32_t index,
                                        FoundryRecord *out);

    /* -- Packages ---------------------------------------------------------------------- */

    FoundryResult (*package_count)(uint32_t *out);
    /* Every loaded package, **in load order**, which is the order overrides were applied in
     * and therefore the only order worth walking them in. */
    FoundryResult (*package_next)(FoundryCursor *cursor, FoundryPackage *out);
    FoundryResult (*package_find)(FoundryContentId id, FoundryPackage *out);
    FoundryResult (*package_id)(FoundryPackage package, FoundryContentId *out);
    FoundryResult (*package_name)(FoundryPackage package, FoundryStr *out);
    FoundryResult (*package_version)(FoundryPackage package, uint32_t *out);
    /* Position in the load order. Zero is package zero — the engine's own content, loaded
     * through the same path a mod's is. */
    FoundryResult (*package_order)(FoundryPackage package, uint32_t *out);

    /* -- Schemas ----------------------------------------------------------------------- */

    FoundryResult (*schema_count)(uint32_t *out);
    FoundryResult (*schema_next)(FoundryCursor *cursor, FoundrySchema *out);
    FoundryResult (*schema_find)(FoundrySchemaId id, FoundrySchema *out);
    FoundryResult (*schema_id)(FoundrySchema schema, FoundrySchemaId *out);
    FoundryResult (*schema_version)(FoundrySchema schema, uint32_t *out);
    FoundryResult (*schema_field_count)(FoundrySchema schema, uint32_t *out);
    FoundryResult (*schema_field_name)(FoundrySchema schema, uint32_t field, FoundryStr *out);
    FoundryResult (*schema_field_type)(FoundrySchema schema, uint32_t field,
                                       FoundryFieldType *out);

    /* -- Assets ------------------------------------------------------------------------ */

    /* Loads an asset if it is not loaded, and adds a reference either way. **This is the one
     * reference count a mod owns**, and the one thing in `_v1` a mod must balance: an asset
     * acquired and never released stays in memory for the life of the process. */
    FoundryResult (*asset_acquire)(FoundryContentId id, FoundryAsset *out);
    FoundryResult (*asset_release)(FoundryAsset asset);
    /* Finds one already loaded, without acquiring it. */
    FoundryResult (*asset_find)(FoundryContentId id, FoundryAsset *out);
    FoundryResult (*asset_next)(FoundryCursor *cursor, FoundryAsset *out);
    FoundryResult (*asset_content_id)(FoundryAsset asset, FoundryContentId *out);
    FoundryResult (*asset_schema)(FoundryAsset asset, FoundrySchemaId *out);
    /* Zero means evictable, not freed — a real answer to "why is this still in memory". */
    FoundryResult (*asset_refcount)(FoundryAsset asset, uint32_t *out);

    /* -- Scene ------------------------------------------------------------------------- */

    /* Registers the in-memory half of a component whose schema the mod's content package
     * already declared. Registration is startup-only, like the engine's own component types. */
    FoundryResult (*world_register_component)(FoundryMod self,
                                              const FoundryComponentDesc *desc,
                                              FoundryComponentType *out);
    FoundryResult (*world_find_component_type)(FoundrySchemaId schema,
                                               FoundryComponentType *out);
    /* Registered types, in registration order. A changed registry invalidates the cursor. */
    FoundryResult (*world_component_type_next)(FoundryCursor *cursor,
                                                FoundryComponentType *out);
    FoundryResult (*world_component_type_schema)(FoundryComponentType type,
                                                  FoundrySchemaId *out);
    FoundryResult (*world_component_type_name)(FoundryComponentType type, FoundryStr *out);
    FoundryResult (*world_component_type_size)(FoundryComponentType type, uint32_t *out);
    FoundryResult (*world_component_type_alignment)(FoundryComponentType type, uint32_t *out);
    /* How many entities have one — the number a query over this type would visit, not a
     * count of registered types. */
    FoundryResult (*world_component_type_count)(FoundryComponentType type, uint32_t *out);
    /* Whether a save carries it, which is also whether `world_read_component` can show it.
     * False for a type registered through `world_register_component`: raw C storage has no
     * serialized form the engine could invent for it. */
    FoundryResult (*world_component_type_savable)(FoundryComponentType type,
                                                   FoundryBool *out);

    FoundryResult (*world_create_entity)(FoundryEntity *out);
    FoundryResult (*world_destroy_entity)(FoundryEntity entity);
    FoundryResult (*world_contains)(FoundryEntity entity, FoundryBool *out);
    FoundryResult (*world_entity_count)(uint32_t *out);
    /* Live entities, in slot-index order. A structural change invalidates the cursor. */
    FoundryResult (*world_next_entity)(FoundryCursor *cursor, FoundryEntity *out);

    /* `initial` is either NULL with zero size (construct or zero initialize), or exactly
     * the registered component size. Its bytes are copied before this call returns. */
    FoundryResult (*world_add_component)(FoundryEntity entity, FoundryComponentType type,
                                         const void *initial, uint32_t initial_size);
    FoundryResult (*world_remove_component)(FoundryEntity entity, FoundryComponentType type);
    FoundryResult (*world_has_component)(FoundryEntity entity, FoundryComponentType type,
                                         FoundryBool *out);

    FoundryResult (*world_register_system)(FoundryMod self, const FoundrySystemDesc *desc);
    /* Opens a query over one or more component types. The returned cursor names the query
     * until it ends, is recycled, or the world changes shape. A type the world does not
     * know is FOUNDRY_ERR_INVALID_HANDLE rather than a walk that quietly matches nothing.
     *
     * Iteration is driven by the FIRST named type, so name the most selective one first. */
    FoundryResult (*world_query_begin)(const FoundryComponentType *types, uint32_t count,
                                       FoundryCursor *out);
    FoundryResult (*world_query_next)(FoundryCursor *cursor, FoundryEntity *out);

    /* `entity_template` rather than `template`, which is a C++ keyword: this header has to
     * compile as C++ too, and a parameter name is documentation rather than ABI. */
    FoundryResult (*world_spawn)(FoundryContentId entity_template, FoundryEntity *out);
    FoundryResult (*world_spawn_scene)(FoundryContentId scene, uint32_t *out);
    /* Schema-described data for any savable component, read through the type's own
     * serializer rather than by casting its bytes — so it works for a type this build was
     * never compiled against. FOUNDRY_ERR_UNSUPPORTED for a type with no serializer, which
     * today means every type registered through `world_register_component`.
     *
     * The record is borrowed FOR THE CURRENT FRAME ONLY, and is the one borrow at this
     * boundary with that lifetime: it is serialized into the frame arena rather than read
     * out of a loaded package. Using it on a later frame is FOUNDRY_ERR_INVALID_HANDLE. */
    FoundryResult (*world_read_component)(FoundryEntity entity, FoundryComponentType type,
                                          FoundryRecord *out);
    /* The one raw-storage fast path: only the mod that registered `type` receives it, and
     * the pointer is invalid after the next structural world mutation. A marker type — one
     * registered with size zero — yields NULL and a size of zero, which is FOUNDRY_OK. */
    FoundryResult (*world_component_bytes)(FoundryMod self, FoundryEntity entity,
                                           FoundryComponentType type, void **out,
                                           uint32_t *size);

    /* -- Render2d --------------------------------------------------------------------- */

    FoundryResult (*render_texture_of_asset)(FoundryAsset asset, FoundryTexture *out);
    FoundryResult (*render_destroy_texture)(FoundryTexture texture);
    FoundryResult (*render_draw_sprite)(const FoundryRenderSprite *sprite);
    FoundryResult (*render_draw_text)(const FoundryRenderFont *font, FoundryStr text,
                                      const FoundryRenderTextOptions *options);
    FoundryResult (*render_add_view)(const FoundryRenderViewDesc *desc, FoundryView *out);
    FoundryResult (*render_select_view)(FoundryView view);
    FoundryResult (*render_camera_get)(FoundryRenderCamera *out);
    FoundryResult (*render_camera_set)(const FoundryRenderCamera *camera);
    FoundryResult (*render_world_to_screen)(FoundryRenderVec2 world, FoundryRenderVec2 *out);
    FoundryResult (*render_screen_to_world)(FoundryRenderVec2 screen, FoundryRenderVec2 *out);
    FoundryResult (*render_stats)(FoundryRenderStats *out);

    /* -- UI --------------------------------------------------------------------------- */

    FoundryResult (*ui_begin)(const FoundryUiRect *viewport);
    FoundryResult (*ui_end)(void);
    FoundryResult (*ui_push_id)(FoundryUiId id);
    FoundryResult (*ui_pop_id)(void);
    FoundryResult (*ui_begin_panel)(FoundryUiId id, const FoundryUiRect *bounds);
    FoundryResult (*ui_end_panel)(void);
    FoundryResult (*ui_begin_row)(FoundryUiId id, float height);
    FoundryResult (*ui_end_row)(void);
    FoundryResult (*ui_begin_scroll)(FoundryUiId id, const FoundryUiRect *bounds, float content);
    FoundryResult (*ui_end_scroll)(void);
    FoundryResult (*ui_label)(FoundryStr text);
    FoundryResult (*ui_button)(FoundryUiId id, FoundryStr text, FoundryBool *out);
    FoundryResult (*ui_checkbox)(FoundryUiId id, FoundryStr text, FoundryBool *checked,
                                 FoundryBool *changed);
    FoundryResult (*ui_slider)(FoundryUiId id, FoundryStr text, float *value, float min, float max,
                               FoundryBool *changed);
    FoundryResult (*ui_slider_int)(FoundryUiId id, FoundryStr text, int32_t *value, int32_t min,
                                   int32_t max, FoundryBool *changed);
    FoundryResult (*ui_separator)(void);
    FoundryResult (*ui_spacer)(float size);
    FoundryResult (*ui_collapsing_header)(FoundryUiId id, FoundryStr text, FoundryBool *open);
    FoundryResult (*ui_text_field)(FoundryUiId id, uint8_t *buffer, uint64_t capacity,
                                   uint64_t *length, FoundryBool *changed);
    FoundryResult (*ui_plot)(const float *samples, uint64_t count,
                             const FoundryUiPlotOptions *options);
    FoundryResult (*ui_style_get)(FoundryUiStyle *out);
    FoundryResult (*ui_style_set)(const FoundryUiStyle *style);
    FoundryResult (*ui_wants_keyboard)(FoundryBool *out);
    FoundryResult (*ui_wants_pointer)(FoundryBool *out);

    /* -- Audio ------------------------------------------------------------------------ */

    FoundryResult (*audio_play)(FoundryContentId id, float gain, float pan, float pitch,
                                FoundryBool looping, FoundryVoice *out);
    FoundryResult (*audio_stop)(FoundryVoice voice);
    FoundryResult (*audio_set_gain)(FoundryVoice voice, float gain);
    FoundryResult (*audio_set_pan)(FoundryVoice voice, float pan);
    FoundryResult (*audio_set_pitch)(FoundryVoice voice, float pitch);
    FoundryResult (*audio_set_master_gain)(float gain);

    /* -- Physics2d -------------------------------------------------------------------- */

    FoundryResult (*physics_create_body)(const FoundryPhysicsBodyDesc *desc, FoundryBody *out);
    FoundryResult (*physics_destroy_body)(FoundryBody body);
    FoundryResult (*physics_move_body)(FoundryBody body, FoundryPhysicsVec2 motion,
                                       FoundryPhysicsHit *hits, uint32_t capacity,
                                       FoundryPhysicsMoveResult *out);
    FoundryResult (*physics_query_point)(FoundryPhysicsVec2 point, uint32_t mask,
                                         FoundryPhysicsQueryHit *hits, uint32_t capacity,
                                         uint32_t *count, uint32_t *total);
    FoundryResult (*physics_query_aabb)(FoundryPhysicsVec2 min, FoundryPhysicsVec2 max,
                                        uint32_t mask, FoundryPhysicsQueryHit *hits,
                                        uint32_t capacity, uint32_t *count, uint32_t *total);
    FoundryResult (*physics_query_ray)(FoundryPhysicsVec2 from, FoundryPhysicsVec2 to,
                                       uint32_t mask, FoundryPhysicsHit *hits, uint32_t capacity,
                                       uint32_t *count, uint32_t *total);
    FoundryResult (*physics_body_contacts)(FoundryBody body, FoundryPhysicsQueryHit *hits,
                                           uint32_t capacity, uint32_t *count, uint32_t *total);
    /* Copies one `foundry:script` payload made by the host's exact built-in source
     * loader. `needed` and `revision` are required and are written for a valid asset
     * even when capacity is too small; that case returns FOUNDRY_ERR_LIMIT and copies
     * nothing. `(NULL, 0)` is the sizing probe. A successful copy has exactly `needed`
     * bytes and no terminator. Balance the asset reference with `asset_release`.
     *
     * A stale handle is FOUNDRY_ERR_INVALID_HANDLE. Another asset kind or loader is
     * FOUNDRY_ERR_UNSUPPORTED. An absent engine or source loader is
     * FOUNDRY_ERR_UNAVAILABLE. */
    FoundryResult (*script_source_copy)(FoundryAsset asset, uint8_t *buffer,
                                        uint64_t capacity, uint64_t *needed,
                                        uint64_t *revision);

    /* -- Mod management (v3) ---------------------------------------------------------- */

    /*
     * What a player has installed and chosen, answered when the host supplied its mod set.
     * A host that did not answers FOUNDRY_ERR_UNAVAILABLE to every call here.
     *
     * **Nothing here changes the running game.** A selection applies at the next start
     * (ADR-0040): this session keeps the packages it started with, which is what `loaded`
     * reports, while everything named `pending` describes the next start.
     *
     * Every walk's cursor is refused with FOUNDRY_ERR_INVALID_ARGUMENT after a successful
     * change, and every borrowed string lasts until one. Start the walk again.
     */

    /* Every copy of every package found, duplicates included: each folder the host searches,
     * in the host's order, and each folder's packages sorted by file name. */
    FoundryResult (*mods_installed_next)(FoundryCursor *cursor, FoundryModInfo *out);
    /* The player's list, in the player's order, which is the order `mods_move` edits. The
     * next start loads it in this order wherever dependencies allow. */
    FoundryResult (*mods_pending_next)(FoundryCursor *cursor, FoundryModPending *out);
    /* The dependencies of `package`, in its manifest's order. Asked of the copy the next start
     * would load, or of the first copy found when none would. FOUNDRY_ERR_NOT_FOUND when no
     * copy is installed. */
    FoundryResult (*mods_requirement_next)(FoundryContentId package, FoundryCursor *cursor,
                                           FoundryModRequirement *out);
    /* Every record `package` provides that another package in the pending order provides
     * too, sorted by the record's spelling. `package` won when it is `winner`. Nothing, not
     * an error, for a package that would not load. */
    FoundryResult (*mods_conflict_next)(FoundryContentId package, FoundryCursor *cursor,
                                        FoundryModConflict *out);
    /* Every package in the pending order that provides `record`, in load order; the last is
     * the winner. Nothing for a record no package provides. */
    FoundryResult (*mods_provider_next)(FoundryContentId record, FoundryCursor *cursor,
                                        FoundryModProvider *out);
    /* Every profile, by key, including ones whose files cannot be used. */
    FoundryResult (*mods_profile_next)(FoundryCursor *cursor, FoundryModProfile *out);
    FoundryResult (*mods_profile_active)(FoundryModProfileState *out);

    /*
     * Changes. **Each one answers FOUNDRY_ERR_REFUSED unless the host granted writes** when
     * it supplied the set. A host that shows its own mod screen grants them; one without a
     * screen has no reason to. The grant is the host's, made once, and not per mod.
     *
     * Consent to run a package's native code is not here and never will be: it is the
     * player's, given on the host's own screen, and no code can grant it to itself.
     */

    /* Enables a package at the end of the player's list, or removes it from the list. Either
     * is a no-op when already so. A required package is FOUNDRY_ERR_REFUSED, and enabling an
     * id that no installed package or profile has ever named is FOUNDRY_ERR_NOT_FOUND. */
    FoundryResult (*mods_set_enabled)(FoundryContentId id, FoundryBool enabled);
    /* Moves an enabled package to index `to` of the player's list, clamped to its end. Any
     * index is accepted: `pending_position` shows where dependencies let it land.
     * FOUNDRY_ERR_NOT_FOUND when the player has not enabled it. */
    FoundryResult (*mods_move)(FoundryContentId id, uint32_t to);
    /* Discards every pending change, the pending profile included. */
    FoundryResult (*mods_revert)(void);
    /* Writes the pending selection into the pending profile and makes it the one the next
     * start uses. FOUNDRY_ERR_UNAVAILABLE when the host keeps no profiles.
     * FOUNDRY_ERR_INTERNAL when the profile was written but the host could not record that
     * the next start should use it. */
    FoundryResult (*mods_apply)(void);
    /* Profiles. A name is 1 to 64 bytes of UTF-8 without control characters, or
     * FOUNDRY_ERR_INVALID_ARGUMENT. Create and copy write at once, under the smallest
     * unused key, select nothing, and answer FOUNDRY_ERR_LIMIT past 64 profiles. A copy of
     * the pending profile includes its unapplied changes. */
    FoundryResult (*mods_profile_create)(FoundryStr name, uint32_t *out);
    FoundryResult (*mods_profile_copy)(uint32_t source, FoundryStr name, uint32_t *out);
    /* Written at once. */
    FoundryResult (*mods_profile_rename)(uint32_t key, FoundryStr name);
    /* FOUNDRY_ERR_REFUSED for the saved or the pending profile, so the last one never goes. */
    FoundryResult (*mods_profile_delete)(uint32_t key);
    /* Makes `key` the pending profile and its list the pending list, dropping unapplied
     * changes. FOUNDRY_ERR_REFUSED for a profile whose file cannot be used. */
    FoundryResult (*mods_profile_select)(uint32_t key);

    /* -- Content themes and the game widget set (v3) ------------------------------------ */

    /*
     * A theme is content: a `foundry:ui_theme` record naming an atlas, a font, sizes,
     * colours, nine-slice patches and named icons. Any package may override it.
     *
     * Resolving one returns a handle the host owns, with the theme's textures held. There is
     * no release: the host keeps up to 16 at once and lets them all go when
     * `content_generation` moves, after which each handle is FOUNDRY_ERR_INVALID_HANDLE and
     * the theme stack is emptied. Resolve again then; the same id returns the same handle
     * until it does.
     *
     * FOUNDRY_ERR_NOT_FOUND for an id no package provides, and FOUNDRY_ERR_REFUSED for a
     * record of another schema or a theme whose fields fail validation, which the host's log
     * names. FOUNDRY_ERR_REFUSED inside a frame.
     */
    FoundryResult (*ui_theme_resolve)(FoundryContentId id, FoundryTheme *out);
    /* Makes a theme's style and skin the context's for the frames that follow, up to 8
     * deep; `ui_theme_pop` restores what was there. **Only between frames**: one frame is
     * drawn with one font and one atlas, so both answer FOUNDRY_ERR_REFUSED inside one. */
    FoundryResult (*ui_theme_push)(FoundryTheme theme);
    FoundryResult (*ui_theme_pop)(void);
    /* Everything described inside is drawn faded and takes no hover, press or focus, while
     * still keeping the pointer from reaching the game. Nests. `ui_end` closes any left
     * open and answers FOUNDRY_ERR_REFUSED. */
    FoundryResult (*ui_begin_disabled)(void);
    FoundryResult (*ui_end_disabled)(void);
    /* The part of the current region not yet used: `x` and `y` are where the next widget
     * goes. How a caller finds where the rows of a reorder list begin. */
    FoundryResult (*ui_region_remaining)(FoundryUiRect *out);
    /* A row of tabs. `*selected` is the tab drawn selected on the way in, below `count`, and
     * the one to draw next frame on the way out. At most 256. A tab's identity is `id` and
     * its index, never its label. */
    FoundryResult (*ui_tabs)(FoundryUiId id, const FoundryStr *labels, uint32_t count,
                             uint32_t *selected);
    /* A full-width row that knows whether it is selected. `*clicked` on a completed click. */
    FoundryResult (*ui_selectable)(FoundryUiId id, FoundryStr text, FoundryBool selected,
                                   FoundryBool *clicked);
    /* Reorder grips over `count` rows the caller has already described in a vertical
     * region, each one line high and separated by the style's spacing. `bounds` covers them
     * all, from where the first began. Dragging a grip draws an insertion line, may leave the
     * list, and completes a move on release. */
    FoundryResult (*ui_reorder_list)(FoundryUiId id, const FoundryUiRect *bounds,
                                     uint32_t count, FoundryUiReorderMove *out);
    /* A button that moves row `index` of `count` one way. It draws disabled, and never
     * completes a move, when that move is impossible. */
    FoundryResult (*ui_reorder_button)(FoundryUiId id, FoundryStr text, uint32_t index,
                                       uint32_t count, FoundryUiReorderDirection direction,
                                       FoundryUiReorderMove *out);
    /* The pushed theme's icon called `name`, drawn at `size`. `*found` is false for a name
     * the theme lacks, and the space is kept anyway, so an absent optional icon moves no
     * column after it. Both icon and image answer FOUNDRY_ERR_REFUSED in a frame with no
     * theme pushed around it: an atlas is only ever the pushed theme's. */
    FoundryResult (*ui_icon)(FoundryStr name, FoundryUiVec2 size, FoundryUiColor tint,
                             FoundryBool *found);
    /* A region of the pushed theme's atlas, drawn at `size`. */
    FoundryResult (*ui_image)(const FoundryUiImageSource *source, FoundryUiVec2 size,
                              FoundryUiColor tint);

    /* -- Authoring: workspaces (v4, ADR-0042) ------------------------------------------ */

    /* The workspaces this host granted, in a stable order. Nothing here opens one: a
     * workspace is a directory the application decided to grant, and a client that could
     * name a path would be a client with a private path into the filesystem. */
    FoundryResult (*author_workspace_next)(FoundryCursor *cursor, FoundryWorkspace *out);
    FoundryResult (*author_workspace_info)(FoundryWorkspace workspace,
                                           FoundryAuthorWorkspaceInfo *out);
    FoundryResult (*author_workspace_revision)(FoundryWorkspace workspace, uint64_t *out);
    /* The bounds this workspace was configured with, so a FOUNDRY_ERR_LIMIT can be
     * explained rather than guessed at. */
    FoundryResult (*author_workspace_limits)(FoundryWorkspace workspace,
                                             FoundryAuthorLimits *out);

    /* -- Authoring: documents ---------------------------------------------------------- */

    FoundryResult (*author_document_next)(FoundryWorkspace workspace, FoundryCursor *cursor,
                                          FoundryDocument *out);
    FoundryResult (*author_document_info)(FoundryDocument document,
                                          FoundryAuthorDocumentInfo *out);
    /* A new `.fdt` file, named relative to the package root, in a directory that already
     * exists. It lives in memory until a save publishes it. */
    FoundryResult (*author_document_create)(FoundryWorkspace workspace,
                                            uint64_t expected_revision, FoundryStr path,
                                            FoundryDocument *out);
    /* Adopt the bytes on disk. Refused while the draft is dirty: discard first, which is a
     * separate deliberate action. Both answer FOUNDRY_OK with the unchanged revision when
     * there was nothing to do. */
    FoundryResult (*author_document_refresh)(FoundryDocument document,
                                             uint64_t expected_revision, uint64_t *revision);
    /* Restore the last saved baseline and clear the history, as one revisioned action. */
    FoundryResult (*author_document_discard)(FoundryDocument document,
                                             uint64_t expected_revision, uint64_t *revision);
    FoundryResult (*author_document_copy_source)(FoundryDocument document, uint8_t *buffer,
                                                 uint64_t capacity, uint64_t *needed);

    /* -- Authoring: the schema tree ---------------------------------------------------- */

    /* Every schema an author may write in this package, by the spelling that goes in the
     * file: the engine's own, every dependency's, and every one this package declares. */
    FoundryResult (*author_schema_next)(FoundryWorkspace workspace, FoundryCursor *cursor,
                                        FoundrySchemaNode *out);
    FoundryResult (*author_schema_find)(FoundryWorkspace workspace, FoundryStr name,
                                        FoundrySchemaNode *out);
    FoundryResult (*author_schema_node_info)(FoundrySchemaNode node,
                                             FoundryAuthorSchemaNodeInfo *out);
    /* One field of a schema or of a nested block, or — for a list — its element type,
     * which is its one child. */
    FoundryResult (*author_schema_node_child)(FoundrySchemaNode node, uint32_t index,
                                              FoundrySchemaNode *out);
    /* The declared default as a traversable value, or FOUNDRY_ERR_NOT_FOUND. */
    FoundryResult (*author_schema_node_default)(FoundrySchemaNode node,
                                                FoundrySourceNode *out);

    /* -- Authoring: the source, dependency and preview trees --------------------------- */

    /* The record definitions written in this document. An imported record belongs to the
     * file it was written in and is walked there. */
    FoundryResult (*author_record_next)(FoundryDocument document, FoundryCursor *cursor,
                                        FoundrySourceNode *out);
    FoundryResult (*author_dependency_next)(FoundryWorkspace workspace, FoundryCursor *cursor,
                                            FoundryAuthorPackageInfo *out);
    FoundryResult (*author_dependency_record_next)(FoundryWorkspace workspace,
                                                   uint32_t package, FoundryCursor *cursor,
                                                   FoundrySourceNode *out);
    /* The records the last preview activation published, read through the same node calls
     * as a draft. FOUNDRY_ERR_UNAVAILABLE without a preview grant, FOUNDRY_ERR_NOT_FOUND
     * before anything has been activated. */
    FoundryResult (*author_preview_record_next)(FoundryWorkspace workspace,
                                                FoundryCursor *cursor,
                                                FoundrySourceNode *out);
    FoundryResult (*author_node_info)(FoundrySourceNode node, FoundryAuthorNodeInfo *out);
    FoundryResult (*author_node_child)(FoundrySourceNode node, uint32_t index,
                                       FoundrySourceNode *out);
    FoundryResult (*author_node_field)(FoundrySourceNode node, FoundryStr name,
                                       FoundrySourceNode *out);
    /* The exact value, as text plus its declared type. FOUNDRY_ERR_UNSUPPORTED for a
     * container, which `author_node_info` already describes. */
    FoundryResult (*author_node_scalar)(FoundrySourceNode node, FoundryAuthorValue *out);
    /* The same text, into the caller's buffer: what to use rather than keeping a borrow. */
    FoundryResult (*author_node_copy_text)(FoundrySourceNode node, uint8_t *buffer,
                                           uint64_t capacity, uint64_t *needed);

    /* -- Authoring: commands ----------------------------------------------------------- */

    /*
     * Every command carries the revision the caller believes it is editing, and a stale one
     * is FOUNDRY_ERR_REFUSED with nothing changed. Each is atomic in memory: a failure
     * leaves the old bytes, the old revision and the whole history intact.
     *
     * Each also invalidates **every** outstanding node handle, including ones it did not
     * touch, because a node is a position in a parse and the command replaced the parse.
     */
    FoundryResult (*author_record_create)(FoundryDocument document, uint64_t expected_revision,
                                          FoundryStr schema, FoundryStr id,
                                          FoundryAuthorEdit *out);
    FoundryResult (*author_record_duplicate)(FoundrySourceNode record,
                                             FoundryDocument destination,
                                             uint64_t expected_revision, FoundryStr id,
                                             FoundryAuthorEdit *out);
    /* A whole-record override of a read-only dependency definition, copied exactly. A
     * future upstream field is not merged into it later; the client says so. */
    FoundryResult (*author_record_override)(FoundrySourceNode dependency_record,
                                            FoundryDocument destination,
                                            uint64_t expected_revision,
                                            FoundryAuthorEdit *out);
    FoundryResult (*author_record_delete)(FoundrySourceNode record, uint64_t expected_revision,
                                          FoundryAuthorEdit *out);
    FoundryResult (*author_value_set)(FoundrySourceNode node, uint64_t expected_revision,
                                      const FoundryAuthorValue *value, FoundryAuthorEdit *out);
    FoundryResult (*author_value_unset)(FoundrySourceNode node, uint64_t expected_revision,
                                        FoundryAuthorEdit *out);
    FoundryResult (*author_list_insert)(FoundrySourceNode list, uint64_t expected_revision,
                                        uint32_t index, const FoundryAuthorValue *value,
                                        FoundryAuthorEdit *out);
    FoundryResult (*author_list_remove)(FoundrySourceNode list, uint64_t expected_revision,
                                        uint32_t index, FoundryAuthorEdit *out);
    FoundryResult (*author_list_move)(FoundrySourceNode list, uint64_t expected_revision,
                                      uint32_t from, uint32_t to, FoundryAuthorEdit *out);
    FoundryResult (*author_undo)(FoundryWorkspace workspace, uint64_t expected_revision,
                                 FoundryAuthorEdit *out);
    FoundryResult (*author_redo)(FoundryWorkspace workspace, uint64_t expected_revision,
                                 FoundryAuthorEdit *out);

    /* -- Authoring: persistence -------------------------------------------------------- */

    /* One file, published atomically. `durable` and `outcome` are separate answers: a
     * publication that succeeded with weaker crash durability is not a failure. */
    FoundryResult (*author_save_document)(FoundryDocument document, uint64_t expected_revision,
                                          FoundryAuthorSaveResult *out);
    /* Every dirty file, in stable relative-name order, stopping at the first failure. */
    FoundryResult (*author_save_all)(FoundryWorkspace workspace, uint64_t expected_revision,
                                     FoundryAuthorSaveAll *out);
    /* What the last save-all did, file by file. */
    FoundryResult (*author_save_entry_next)(FoundryWorkspace workspace, FoundryCursor *cursor,
                                            FoundryAuthorSaveEntry *out);

    /* -- Authoring: diagnostics -------------------------------------------------------- */

    /* Compile the current drafts without keeping anything. The diagnostics are the answer;
     * the result code says only whether the attempt could be made. */
    FoundryResult (*author_validate)(FoundryWorkspace workspace, uint64_t expected_revision);
    /* The last operation's diagnostic snapshot, readable until the next operation replaces
     * it. Nothing here requires scraping a log. */
    FoundryResult (*author_diagnostic_next)(FoundryWorkspace workspace, FoundryCursor *cursor,
                                            FoundryAuthorDiagnostic *out);

    /* -- Authoring: products ----------------------------------------------------------- */

    /* Compile the **saved** bytes into a private candidate. Refused while any document is
     * dirty or has changed on disk. A successful build is kept until it is released. */
    FoundryResult (*author_build)(FoundryWorkspace workspace, uint64_t expected_revision,
                                  FoundryBuild *out);
    FoundryResult (*author_build_info)(FoundryBuild build, FoundryAuthorBuildInfo *out);
    /* Refused while a preview is holding this build: releasing deletes the files the
     * loaded content is reading. */
    FoundryResult (*author_build_release)(FoundryBuild build);
    FoundryResult (*author_export_next)(FoundryWorkspace workspace, FoundryCursor *cursor,
                                        FoundryAuthorExportInfo *out);
    /* Write a build to one of the destinations the host configured, by its number. Files
     * are replaced one at a time and `*written` says how many were, so a partial
     * publication is reported rather than implied. */
    FoundryResult (*author_build_export)(FoundryBuild build, uint32_t destination,
                                         uint32_t *written);
    /* Ask the host to make this build the loaded content. FOUNDRY_ERR_UNAVAILABLE where the
     * host granted no preview; FOUNDRY_ERR_REFUSED when it declined, in which case whatever
     * was loaded before still is. */
    FoundryResult (*author_preview_activate)(FoundryBuild build);
    FoundryResult (*author_preview_info)(FoundryWorkspace workspace,
                                         FoundryAuthorPreviewInfo *out);

    /* -- Networking: grants (v5) ------------------------------------------------------- */

    /*
     * Every call answers FOUNDRY_ERR_UNAVAILABLE where the host supplied no network service,
     * and FOUNDRY_ERR_REFUSED for a grant the host did not publish, or any handle into a
     * session on one. Pumping is the host's: nothing here waits or does network work.
     */

    /* The grants this host published, in the order it gave them. */
    FoundryResult (*net_grant_next)(FoundryCursor *cursor, FoundryNetGrantInfo *out);

    /* -- Networking: sessions ---------------------------------------------------------- */

    /* A session by grant, at most one per grant. FOUNDRY_ERR_NOT_FOUND for a grant the
     * service does not hold. */
    FoundryResult (*net_session_create)(FoundryContentId grant, FoundryNetSession *out);
    /* Ends it now: its listener, every peer and every event still queued for it. */
    FoundryResult (*net_session_close)(FoundryNetSession session);
    FoundryResult (*net_session_info)(FoundryNetSession session, FoundryNetSessionInfo *out);

    /* -- Networking: channels ---------------------------------------------------------- */

    /* While the session is configuring. Unique, bounded, and at most one latest-state
     * channel, which must run server to client. */
    FoundryResult (*net_channel_register)(FoundryNetSession session,
                                          const FoundryNetChannelDesc *desc);
    /* In registration order while configuring; in id order once frozen. */
    FoundryResult (*net_channel_next)(FoundryNetSession session, FoundryCursor *cursor,
                                      FoundryNetChannelDesc *out);

    /* -- Networking: starting ---------------------------------------------------------- */

    /* A server session listens at its grant's endpoint, freezing its channels. */
    FoundryResult (*net_session_listen)(FoundryNetSession session);
    /* A client session connects to its grant's server. It may connect again once its last
     * connection has ended, as a fresh participant. */
    FoundryResult (*net_session_connect)(FoundryNetSession session, FoundryNetPeer *out);

    /* -- Networking: peers ------------------------------------------------------------- */

    /* A session's peers in slot order. A connection added or removed during the walk makes
     * the cursor FOUNDRY_ERR_INVALID_ARGUMENT; begin again. */
    FoundryResult (*net_peer_next)(FoundryNetSession session, FoundryCursor *cursor,
                                   FoundryNetPeer *out);
    FoundryResult (*net_peer_info)(FoundryNetPeer peer, FoundryNetPeerInfo *out);
    /* `reason` is a FOUNDRY_NET_DISCONNECT_ value, told to the peer if it can still be. */
    FoundryResult (*net_peer_disconnect)(FoundryNetPeer peer, int32_t reason);

    /* -- Networking: events and statistics --------------------------------------------- */

    /* The oldest event of a published session; FOUNDRY_END when there is none. Every
     * connection's events were reserved when it could first produce them, so none is
     * dropped — and a consumer that stops reading them stops new peers being admitted. */
    FoundryResult (*net_event_next)(FoundryNetEvent *out);
    FoundryResult (*net_stats)(FoundryNetStats *out);

    /* -- Networking: initial state ----------------------------------------------------- */

    /* A server sends a synchronizing peer its one complete baseline, stamped with the tick
     * it describes, on the session's latest-state channel. Never replaced. */
    FoundryResult (*net_baseline_send)(FoundryNetPeer peer, uint64_t tick, const void *bytes,
                                       uint32_t size);
    /* A client acknowledges the baseline it took and applied, by the sequence and tick its
     * delivery named. Only this activates the peer. */
    FoundryResult (*net_baseline_acknowledge)(FoundryNetPeer peer, uint64_t sequence,
                                              uint64_t tick);

    /* -- Networking: sending ----------------------------------------------------------- */

    /* A server publishes a peer's newest complete state, copied. It replaces one not yet
     * sent, waits behind the baseline until activation, and may not go back in ticks. */
    FoundryResult (*net_state_publish)(FoundryNetPeer peer, uint64_t tick, const void *bytes,
                                       uint32_t size);
    /* A reliable message to an active peer, copied: from a client, a command. `*number`
     * counts from 1 on this connection. FOUNDRY_ERR_LIMIT when the queue is full; an
     * accepted message is never dropped, and is not proof the other side applied it. */
    FoundryResult (*net_command_send)(FoundryNetPeer peer, FoundryContentId channel,
                                      const void *bytes, uint32_t size, uint64_t *number);

    /* -- Networking: receiving --------------------------------------------------------- */

    /* What a client would take next, or FOUNDRY_END. FOUNDRY_ERR_REFUSED on a server,
     * whose commands arrive only as admitted batches. */
    FoundryResult (*net_delivery_next)(FoundryNetPeer peer, FoundryNetDelivery *out);
    /* Takes it, copying its payload. `*needed` is always set; a short buffer is
     * FOUNDRY_ERR_LIMIT and takes nothing. */
    FoundryResult (*net_delivery_take)(FoundryNetPeer peer, uint8_t *buffer, uint64_t capacity,
                                       uint64_t *needed, FoundryNetDelivery *out);

    /* -- Networking: admission --------------------------------------------------------- */

    /* Freezes a server session's commands for `tick`, which strictly increases, replacing
     * the previous batch: at most the per-peer budget from each active peer, ordered by
     * participant and then number. What is left waits for a later tick. */
    FoundryResult (*net_batch_admit)(FoundryNetSession session, uint64_t tick, uint32_t *count);
    FoundryResult (*net_batch_command)(FoundryNetSession session, uint32_t index,
                                       FoundryNetCommand *out);
    FoundryResult (*net_batch_copy)(FoundryNetSession session, uint32_t index, uint8_t *buffer,
                                    uint64_t capacity, uint64_t *needed);

    FoundryResult (*render3d_instance_create)(FoundryMod self, FoundryContentId model, const FoundryMat4 * world, FoundryInstance * out);
    FoundryResult (*render3d_instance_destroy)(FoundryInstance instance);
    FoundryResult (*render3d_instance_set_world)(FoundryInstance instance, const FoundryMat4 * world);
    FoundryResult (*render3d_instance_set_material)(FoundryInstance instance, uint32_t slot, FoundryContentId material);
    FoundryResult (*render3d_instance_set_visible)(FoundryInstance instance, FoundryBool visible);
    FoundryResult (*render3d_light_create)(FoundryMod self, const FoundryLight3D * light, FoundryLight * out);
    FoundryResult (*render3d_light_set)(FoundryLight light, const FoundryLight3D * value);
    FoundryResult (*render3d_light_destroy)(FoundryLight light);
    FoundryResult (*render3d_camera_get)(FoundryCamera3D * out);
    FoundryResult (*world_transform_get)(FoundryEntity entity, FoundryTransform * out);
    FoundryResult (*world_transform_set)(FoundryEntity entity, const FoundryTransform * value);
    FoundryResult (*world_parent_get)(FoundryEntity entity, FoundryEntity * out);
    FoundryResult (*world_parent_set)(FoundryEntity entity, FoundryEntity parent, int32_t mode);
    FoundryResult (*world_world_transform)(FoundryEntity entity, FoundryMat4 * out);
    FoundryResult (*physics3d_raycast)(FoundryVec3 origin, FoundryVec3 direction, float max_distance, const FoundryFilter3D * filter, FoundryRayHit3D * out, FoundryBool * hit);
    FoundryResult (*physics3d_shape_cast)(const FoundryShape3D * shape, const FoundryPose3D * pose, FoundryVec3 displacement, const FoundryFilter3D * filter, FoundryHit3D * out, FoundryBool * hit);
    FoundryResult (*physics3d_overlap)(const FoundryShape3D * shape, const FoundryPose3D * pose, const FoundryFilter3D * filter, FoundryOverlap3D * out, uint32_t capacity, uint32_t * count, uint32_t * total);
    FoundryResult (*physics3d_body_create)(FoundryMod self, const FoundryBody3DDesc * desc, FoundryBody3D * out);
    FoundryResult (*physics3d_body_destroy)(FoundryBody3D body);
    FoundryResult (*physics3d_body_set_pose)(FoundryBody3D body, const FoundryPose3D * pose);
    FoundryResult (*physics3d_body_set_filter)(FoundryBody3D body, uint32_t layer, uint32_t mask);
    FoundryResult (*physics3d_body_get)(FoundryBody3D body, FoundryBody3DDesc * out);
    FoundryResult (*physics3d_character_create)(FoundryMod self, const FoundryCharacterConfig * config, FoundryVec3 feet, uint64_t user, FoundryCharacter * out);
    FoundryResult (*physics3d_character_destroy)(FoundryCharacter character);
    FoundryResult (*physics3d_character_move)(FoundryCharacter character, FoundryVec3 displacement, FoundryCharacterMove * out);
    FoundryResult (*physics3d_character_set_feet)(FoundryCharacter character, FoundryVec3 feet);
    FoundryResult (*physics3d_character_feet)(FoundryCharacter character, FoundryVec3 * out);
    FoundryResult (*physics3d_character_body)(FoundryCharacter character, FoundryBody3D * out);
} FoundryApi_v6;

/* == Background authoring (v7) ========================================================== */

/*
 * A validate or build whose compile runs off the host's frame (background.md §9). A client
 * that draws starts one, keeps drawing and editing, and polls once a frame. While it runs,
 * saves and a second job in the same workspace are FOUNDRY_ERR_REFUSED; edits land, and the
 * result is stamped with the revision the job started from, as a synchronous build's is.
 * The synchronous author_validate and author_build are unchanged.
 */

/* A background job, from its start until it is released. */
typedef struct FoundryAuthorJob { uint64_t bits; } FoundryAuthorJob;

typedef enum FoundryAuthorJobKind {
    FOUNDRY_AUTHOR_JOB_VALIDATE = 0,
    FOUNDRY_AUTHOR_JOB_BUILD = 1
} FoundryAuthorJobKind;

typedef enum FoundryAuthorJobState {
    FOUNDRY_AUTHOR_JOB_PENDING = 0,
    FOUNDRY_AUTHOR_JOB_SUCCEEDED = 1,
    FOUNDRY_AUTHOR_JOB_FAILED = 2
} FoundryAuthorJobState;

typedef struct FoundryAuthorJobStatus {
    /* The workspace revision the job started at, which a build is stamped with. */
    uint64_t revision;
    /* A succeeded build's, the same handle at every poll and kept until released like any
     * other build; zero otherwise. */
    FoundryBuild build;
    /* FoundryAuthorJobState. */
    int32_t state;
    /* FoundryAuthorJobKind. */
    int32_t kind;
    /* What the synchronous call would have returned: FOUNDRY_OK unless the job failed. A
     * failed job's diagnostics are the workspace's, read with author_diagnostic_next. */
    FoundryResult result;
    uint32_t reserved;
} FoundryAuthorJobStatus;

/* v6 unchanged followed by 3 calls; version=7, size=sizeof(FoundryApi_v7). */
typedef struct FoundryApi_v7 {
    /* Always 7, and `sizeof(FoundryApi_v7)` as the host built it. Both are redundant with
     * `get_api`, and both are here for the case the query cannot reach: a crash dump on a
     * player's machine, where the one thing worth knowing is whether the mod was built
     * against this header. Eight bytes, and every other answer involves asking the player to
     * reproduce something. */
    uint32_t version;
    uint32_t size;

    /* -- Results and logging ----------------------------------------------------------- */

    /* The name of a result code — "FOUNDRY_ERR_NOT_FOUND" — so a mod can log legibly without
     * shipping its own copy of the table and letting it go stale. Empty for a code this host
     * has never issued, which is the honest answer rather than an invented one. Always
     * available: it needs no subsystem. */
    FoundryStr (*result_name)(FoundryResult result);

    /* Writes one line to the engine's log, tagged with the mod's own scope. Available on a
     * host with no subsystems at all, deliberately: a mod refusing itself has to be able to
     * say why. */
    FoundryResult (*log_write)(FoundryMod self, FoundryLogLevel level, FoundryStr message);

    /* Walks the in-memory log ring, oldest first, from a cursor starting at
     * FOUNDRY_CURSOR_BEGIN. Returns FOUNDRY_END when there is nothing more. */
    FoundryResult (*log_next)(FoundryCursor *cursor, FoundryLogRecord *out);

    /* -- Content identity -------------------------------------------------------------- */

    /* Hashes a `namespace:name` string, validating its shape first — the same validation the
     * content compiler applies, so a string this refuses would never have compiled either.
     * `foundry_content_id` in this header hashes without validating; this is the checked
     * form, and needs no subsystem. */
    FoundryResult (*id_from_string)(FoundryStr text, FoundryContentId *out);

    /* The spelling of an id, borrowed from the package that supplied it. FOUNDRY_ERR_NOT_FOUND
     * when nothing loaded carries that id: a hash cannot be reversed, so an id nobody spells
     * has no name to give. */
    FoundryResult (*id_to_string)(FoundryContentId id, FoundryStr *out);

    /* The same spelling, copied into the caller's buffer, for a mod that needs the bytes past
     * the call. Writes `*needed` with the length whether or not it fitted and returns
     * FOUNDRY_ERR_LIMIT rather than truncating — silent truncation of a name is how a mod
     * ships with a bug nobody can see. `buffer` may be NULL when `capacity` is 0, which is
     * how a caller asks for the length alone. */
    FoundryResult (*id_copy_string)(FoundryContentId id, uint8_t *buffer, uint64_t capacity,
                                    uint64_t *needed);

    /* -- The frame --------------------------------------------------------------------- */

    /* The engine's frame counter, which is what a log line's `frame` stamp lines up with. */
    FoundryResult (*frame_index)(uint64_t *out);

    /* Wall-clock length of the previous frame. **Presentation only.** Simulation time is the
     * tick, never this: a mod that integrates motion against a wall clock has made its own
     * behaviour depend on how fast the machine is. */
    FoundryResult (*frame_delta_ns)(uint64_t *out);

    /* Total simulated time, which is an exact multiple of the tick and is therefore the same
     * number on every machine that ran the same ticks. */
    FoundryResult (*elapsed_ns)(uint64_t *out);

    /* The exact length of one simulation step. Nanoseconds rather than a rate in hertz,
     * because the engine's timestep is an exact rational and a rounded rate would not
     * reproduce it. */
    FoundryResult (*tick_delta_ns)(uint64_t *out);

    /* -- The profiler ------------------------------------------------------------------ */

    /* Opens a named timing span, so a mod's own work appears in the profiler beside the
     * engine's. Strictly nested, and every span a mod opens it must close. */
    FoundryResult (*scope_begin)(FoundryStr name);

    /* Closes the innermost span this mod opened. FOUNDRY_ERR_REFUSED when none is open,
     * rather than closing one the engine or the game opened. */
    FoundryResult (*scope_end)(void);

    /* -- Memory ------------------------------------------------------------------------ */

    /* Opens a named counter in the engine's memory report. The name is copied. */
    FoundryResult (*memory_counter_open)(FoundryMod self, FoundryStr name,
                                         FoundryMemoryCounter *out);

    /* Publishes a mod's own numbers into a counter it opened. */
    FoundryResult (*memory_counter_set)(FoundryMemoryCounter counter,
                                        const FoundryMemoryStats *stats);

    /* -- Content ----------------------------------------------------------------------- */

    /* Bumped whenever content changes under the program — a hot reload, a package added.
     * **The one signal a mod needs**: anything derived from content, including every record
     * handle and every borrowed string, is derived again when this moves. */
    FoundryResult (*content_generation)(uint64_t *out);

    /* The record a content id names, after every package has been merged and every override
     * applied. What a mod gets is the definition that *won*, which is the same one the game
     * sees — there is no privileged view. */
    FoundryResult (*content_find)(FoundryContentId id, FoundryRecord *out);

    /* Every record, in merge order. */
    FoundryResult (*content_next)(FoundryCursor *cursor, FoundryRecord *out);

    /* Every record of one schema, in merge order. How a mod finds "all the items" without
     * knowing what any package called them. */
    FoundryResult (*content_next_of_schema)(FoundrySchemaId schema, FoundryCursor *cursor,
                                            FoundryRecord *out);

    /* -- Reading a record -------------------------------------------------------------- */

    /*
     * A record is read by asking its schema what each field is and then calling the matching
     * reader. That is how a mod reads a record type it has never heard of — including one
     * another mod declared — and it is what the debug overlay's inspector already does.
     *
     * A field a record does not carry answers FOUNDRY_ERR_NOT_FOUND, which is different from
     * a field that is not in the schema at all (FOUNDRY_ERR_INVALID_ARGUMENT) and different
     * again from asking for it with the wrong reader (also INVALID_ARGUMENT). A record
     * written against an older version of its schema answers newer fields with their
     * declared defaults, which is what makes a schema able to grow.
     */

    /* A nested block has no identity of its own — that is what nested means — so `record_id`,
     * `record_name` and `record_package` answer FOUNDRY_ERR_NOT_FOUND for one. */
    FoundryResult (*record_id)(FoundryRecord record, FoundryContentId *out);
    FoundryResult (*record_name)(FoundryRecord record, FoundryStr *out);
    FoundryResult (*record_schema)(FoundryRecord record, FoundrySchemaId *out);
    FoundryResult (*record_package)(FoundryRecord record, FoundryPackage *out);

    FoundryResult (*record_field_count)(FoundryRecord record, uint32_t *out);
    FoundryResult (*record_field_index)(FoundryRecord record, FoundryStr name, uint32_t *out);
    FoundryResult (*record_field_name)(FoundryRecord record, uint32_t field, FoundryStr *out);
    FoundryResult (*record_field_type)(FoundryRecord record, uint32_t field,
                                       FoundryFieldType *out);
    /* Whether the record actually carries a value for the field, as opposed to the field
     * being absent. A missing optional field and a field set to its default are different
     * things, and collapsing them would make "this item drops nothing" and "this item's drop
     * was never specified" indistinguishable. */
    FoundryResult (*record_field_present)(FoundryRecord record, uint32_t field,
                                          FoundryBool *out);

    FoundryResult (*record_get_bool)(FoundryRecord record, uint32_t field, FoundryBool *out);
    /* Every signed integer field, widened. What the file stores is what the schema declared;
     * this is what covers all of them. */
    FoundryResult (*record_get_i64)(FoundryRecord record, uint32_t field, int64_t *out);
    FoundryResult (*record_get_u64)(FoundryRecord record, uint32_t field, uint64_t *out);
    FoundryResult (*record_get_f32)(FoundryRecord record, uint32_t field, float *out);
    /* Borrowed from the package's own bytes, and not NUL-terminated. */
    FoundryResult (*record_get_string)(FoundryRecord record, uint32_t field, FoundryStr *out);
    /* The second of the two calls in `_v1` that copy rather than borrow. Same rules as
     * `id_copy_string`: `needed` is always written, and too small is a refusal. */
    FoundryResult (*record_copy_string)(FoundryRecord record, uint32_t field, uint8_t *buffer,
                                        uint64_t capacity, uint64_t *needed);
    FoundryResult (*record_get_id)(FoundryRecord record, uint32_t field, FoundryContentId *out);

    /* An inline struct, as something that answers the same field calls one level down. This
     * composes to any depth and needs no path language invented for the boundary.
     *
     * The view it hands back is borrowed like everything else here, and it is borrowed from a
     * ring: it stays valid until enough further views have been opened to recycle its slot,
     * and a recycled one answers FOUNDRY_ERR_INVALID_HANDLE rather than reading whatever now
     * sits there. Reading a record never needs more than a few at once. */
    FoundryResult (*record_nested)(FoundryRecord record, uint32_t field, FoundryRecord *out);

    FoundryResult (*record_list_len)(FoundryRecord record, uint32_t field, uint32_t *out);
    FoundryResult (*record_list_get_i64)(FoundryRecord record, uint32_t field, uint32_t index,
                                         int64_t *out);
    FoundryResult (*record_list_get_f32)(FoundryRecord record, uint32_t field, uint32_t index,
                                         float *out);
    FoundryResult (*record_list_get_string)(FoundryRecord record, uint32_t field,
                                            uint32_t index, FoundryStr *out);
    FoundryResult (*record_list_get_id)(FoundryRecord record, uint32_t field, uint32_t index,
                                        FoundryContentId *out);
    FoundryResult (*record_list_nested)(FoundryRecord record, uint32_t field, uint32_t index,
                                        FoundryRecord *out);

    /* -- Packages ---------------------------------------------------------------------- */

    FoundryResult (*package_count)(uint32_t *out);
    /* Every loaded package, **in load order**, which is the order overrides were applied in
     * and therefore the only order worth walking them in. */
    FoundryResult (*package_next)(FoundryCursor *cursor, FoundryPackage *out);
    FoundryResult (*package_find)(FoundryContentId id, FoundryPackage *out);
    FoundryResult (*package_id)(FoundryPackage package, FoundryContentId *out);
    FoundryResult (*package_name)(FoundryPackage package, FoundryStr *out);
    FoundryResult (*package_version)(FoundryPackage package, uint32_t *out);
    /* Position in the load order. Zero is package zero — the engine's own content, loaded
     * through the same path a mod's is. */
    FoundryResult (*package_order)(FoundryPackage package, uint32_t *out);

    /* -- Schemas ----------------------------------------------------------------------- */

    FoundryResult (*schema_count)(uint32_t *out);
    FoundryResult (*schema_next)(FoundryCursor *cursor, FoundrySchema *out);
    FoundryResult (*schema_find)(FoundrySchemaId id, FoundrySchema *out);
    FoundryResult (*schema_id)(FoundrySchema schema, FoundrySchemaId *out);
    FoundryResult (*schema_version)(FoundrySchema schema, uint32_t *out);
    FoundryResult (*schema_field_count)(FoundrySchema schema, uint32_t *out);
    FoundryResult (*schema_field_name)(FoundrySchema schema, uint32_t field, FoundryStr *out);
    FoundryResult (*schema_field_type)(FoundrySchema schema, uint32_t field,
                                       FoundryFieldType *out);

    /* -- Assets ------------------------------------------------------------------------ */

    /* Loads an asset if it is not loaded, and adds a reference either way. **This is the one
     * reference count a mod owns**, and the one thing in `_v1` a mod must balance: an asset
     * acquired and never released stays in memory for the life of the process. */
    FoundryResult (*asset_acquire)(FoundryContentId id, FoundryAsset *out);
    FoundryResult (*asset_release)(FoundryAsset asset);
    /* Finds one already loaded, without acquiring it. */
    FoundryResult (*asset_find)(FoundryContentId id, FoundryAsset *out);
    FoundryResult (*asset_next)(FoundryCursor *cursor, FoundryAsset *out);
    FoundryResult (*asset_content_id)(FoundryAsset asset, FoundryContentId *out);
    FoundryResult (*asset_schema)(FoundryAsset asset, FoundrySchemaId *out);
    /* Zero means evictable, not freed — a real answer to "why is this still in memory". */
    FoundryResult (*asset_refcount)(FoundryAsset asset, uint32_t *out);

    /* -- Scene ------------------------------------------------------------------------- */

    /* Registers the in-memory half of a component whose schema the mod's content package
     * already declared. Registration is startup-only, like the engine's own component types. */
    FoundryResult (*world_register_component)(FoundryMod self,
                                              const FoundryComponentDesc *desc,
                                              FoundryComponentType *out);
    FoundryResult (*world_find_component_type)(FoundrySchemaId schema,
                                               FoundryComponentType *out);
    /* Registered types, in registration order. A changed registry invalidates the cursor. */
    FoundryResult (*world_component_type_next)(FoundryCursor *cursor,
                                                FoundryComponentType *out);
    FoundryResult (*world_component_type_schema)(FoundryComponentType type,
                                                  FoundrySchemaId *out);
    FoundryResult (*world_component_type_name)(FoundryComponentType type, FoundryStr *out);
    FoundryResult (*world_component_type_size)(FoundryComponentType type, uint32_t *out);
    FoundryResult (*world_component_type_alignment)(FoundryComponentType type, uint32_t *out);
    /* How many entities have one — the number a query over this type would visit, not a
     * count of registered types. */
    FoundryResult (*world_component_type_count)(FoundryComponentType type, uint32_t *out);
    /* Whether a save carries it, which is also whether `world_read_component` can show it.
     * False for a type registered through `world_register_component`: raw C storage has no
     * serialized form the engine could invent for it. */
    FoundryResult (*world_component_type_savable)(FoundryComponentType type,
                                                   FoundryBool *out);

    FoundryResult (*world_create_entity)(FoundryEntity *out);
    FoundryResult (*world_destroy_entity)(FoundryEntity entity);
    FoundryResult (*world_contains)(FoundryEntity entity, FoundryBool *out);
    FoundryResult (*world_entity_count)(uint32_t *out);
    /* Live entities, in slot-index order. A structural change invalidates the cursor. */
    FoundryResult (*world_next_entity)(FoundryCursor *cursor, FoundryEntity *out);

    /* `initial` is either NULL with zero size (construct or zero initialize), or exactly
     * the registered component size. Its bytes are copied before this call returns. */
    FoundryResult (*world_add_component)(FoundryEntity entity, FoundryComponentType type,
                                         const void *initial, uint32_t initial_size);
    FoundryResult (*world_remove_component)(FoundryEntity entity, FoundryComponentType type);
    FoundryResult (*world_has_component)(FoundryEntity entity, FoundryComponentType type,
                                         FoundryBool *out);

    FoundryResult (*world_register_system)(FoundryMod self, const FoundrySystemDesc *desc);
    /* Opens a query over one or more component types. The returned cursor names the query
     * until it ends, is recycled, or the world changes shape. A type the world does not
     * know is FOUNDRY_ERR_INVALID_HANDLE rather than a walk that quietly matches nothing.
     *
     * Iteration is driven by the FIRST named type, so name the most selective one first. */
    FoundryResult (*world_query_begin)(const FoundryComponentType *types, uint32_t count,
                                       FoundryCursor *out);
    FoundryResult (*world_query_next)(FoundryCursor *cursor, FoundryEntity *out);

    /* `entity_template` rather than `template`, which is a C++ keyword: this header has to
     * compile as C++ too, and a parameter name is documentation rather than ABI. */
    FoundryResult (*world_spawn)(FoundryContentId entity_template, FoundryEntity *out);
    FoundryResult (*world_spawn_scene)(FoundryContentId scene, uint32_t *out);
    /* Schema-described data for any savable component, read through the type's own
     * serializer rather than by casting its bytes — so it works for a type this build was
     * never compiled against. FOUNDRY_ERR_UNSUPPORTED for a type with no serializer, which
     * today means every type registered through `world_register_component`.
     *
     * The record is borrowed FOR THE CURRENT FRAME ONLY, and is the one borrow at this
     * boundary with that lifetime: it is serialized into the frame arena rather than read
     * out of a loaded package. Using it on a later frame is FOUNDRY_ERR_INVALID_HANDLE. */
    FoundryResult (*world_read_component)(FoundryEntity entity, FoundryComponentType type,
                                          FoundryRecord *out);
    /* The one raw-storage fast path: only the mod that registered `type` receives it, and
     * the pointer is invalid after the next structural world mutation. A marker type — one
     * registered with size zero — yields NULL and a size of zero, which is FOUNDRY_OK. */
    FoundryResult (*world_component_bytes)(FoundryMod self, FoundryEntity entity,
                                           FoundryComponentType type, void **out,
                                           uint32_t *size);

    /* -- Render2d --------------------------------------------------------------------- */

    FoundryResult (*render_texture_of_asset)(FoundryAsset asset, FoundryTexture *out);
    FoundryResult (*render_destroy_texture)(FoundryTexture texture);
    FoundryResult (*render_draw_sprite)(const FoundryRenderSprite *sprite);
    FoundryResult (*render_draw_text)(const FoundryRenderFont *font, FoundryStr text,
                                      const FoundryRenderTextOptions *options);
    FoundryResult (*render_add_view)(const FoundryRenderViewDesc *desc, FoundryView *out);
    FoundryResult (*render_select_view)(FoundryView view);
    FoundryResult (*render_camera_get)(FoundryRenderCamera *out);
    FoundryResult (*render_camera_set)(const FoundryRenderCamera *camera);
    FoundryResult (*render_world_to_screen)(FoundryRenderVec2 world, FoundryRenderVec2 *out);
    FoundryResult (*render_screen_to_world)(FoundryRenderVec2 screen, FoundryRenderVec2 *out);
    FoundryResult (*render_stats)(FoundryRenderStats *out);

    /* -- UI --------------------------------------------------------------------------- */

    FoundryResult (*ui_begin)(const FoundryUiRect *viewport);
    FoundryResult (*ui_end)(void);
    FoundryResult (*ui_push_id)(FoundryUiId id);
    FoundryResult (*ui_pop_id)(void);
    FoundryResult (*ui_begin_panel)(FoundryUiId id, const FoundryUiRect *bounds);
    FoundryResult (*ui_end_panel)(void);
    FoundryResult (*ui_begin_row)(FoundryUiId id, float height);
    FoundryResult (*ui_end_row)(void);
    FoundryResult (*ui_begin_scroll)(FoundryUiId id, const FoundryUiRect *bounds, float content);
    FoundryResult (*ui_end_scroll)(void);
    FoundryResult (*ui_label)(FoundryStr text);
    FoundryResult (*ui_button)(FoundryUiId id, FoundryStr text, FoundryBool *out);
    FoundryResult (*ui_checkbox)(FoundryUiId id, FoundryStr text, FoundryBool *checked,
                                 FoundryBool *changed);
    FoundryResult (*ui_slider)(FoundryUiId id, FoundryStr text, float *value, float min, float max,
                               FoundryBool *changed);
    FoundryResult (*ui_slider_int)(FoundryUiId id, FoundryStr text, int32_t *value, int32_t min,
                                   int32_t max, FoundryBool *changed);
    FoundryResult (*ui_separator)(void);
    FoundryResult (*ui_spacer)(float size);
    FoundryResult (*ui_collapsing_header)(FoundryUiId id, FoundryStr text, FoundryBool *open);
    FoundryResult (*ui_text_field)(FoundryUiId id, uint8_t *buffer, uint64_t capacity,
                                   uint64_t *length, FoundryBool *changed);
    FoundryResult (*ui_plot)(const float *samples, uint64_t count,
                             const FoundryUiPlotOptions *options);
    FoundryResult (*ui_style_get)(FoundryUiStyle *out);
    FoundryResult (*ui_style_set)(const FoundryUiStyle *style);
    FoundryResult (*ui_wants_keyboard)(FoundryBool *out);
    FoundryResult (*ui_wants_pointer)(FoundryBool *out);

    /* -- Audio ------------------------------------------------------------------------ */

    FoundryResult (*audio_play)(FoundryContentId id, float gain, float pan, float pitch,
                                FoundryBool looping, FoundryVoice *out);
    FoundryResult (*audio_stop)(FoundryVoice voice);
    FoundryResult (*audio_set_gain)(FoundryVoice voice, float gain);
    FoundryResult (*audio_set_pan)(FoundryVoice voice, float pan);
    FoundryResult (*audio_set_pitch)(FoundryVoice voice, float pitch);
    FoundryResult (*audio_set_master_gain)(float gain);

    /* -- Physics2d -------------------------------------------------------------------- */

    FoundryResult (*physics_create_body)(const FoundryPhysicsBodyDesc *desc, FoundryBody *out);
    FoundryResult (*physics_destroy_body)(FoundryBody body);
    FoundryResult (*physics_move_body)(FoundryBody body, FoundryPhysicsVec2 motion,
                                       FoundryPhysicsHit *hits, uint32_t capacity,
                                       FoundryPhysicsMoveResult *out);
    FoundryResult (*physics_query_point)(FoundryPhysicsVec2 point, uint32_t mask,
                                         FoundryPhysicsQueryHit *hits, uint32_t capacity,
                                         uint32_t *count, uint32_t *total);
    FoundryResult (*physics_query_aabb)(FoundryPhysicsVec2 min, FoundryPhysicsVec2 max,
                                        uint32_t mask, FoundryPhysicsQueryHit *hits,
                                        uint32_t capacity, uint32_t *count, uint32_t *total);
    FoundryResult (*physics_query_ray)(FoundryPhysicsVec2 from, FoundryPhysicsVec2 to,
                                       uint32_t mask, FoundryPhysicsHit *hits, uint32_t capacity,
                                       uint32_t *count, uint32_t *total);
    FoundryResult (*physics_body_contacts)(FoundryBody body, FoundryPhysicsQueryHit *hits,
                                           uint32_t capacity, uint32_t *count, uint32_t *total);
    /* Copies one `foundry:script` payload made by the host's exact built-in source
     * loader. `needed` and `revision` are required and are written for a valid asset
     * even when capacity is too small; that case returns FOUNDRY_ERR_LIMIT and copies
     * nothing. `(NULL, 0)` is the sizing probe. A successful copy has exactly `needed`
     * bytes and no terminator. Balance the asset reference with `asset_release`.
     *
     * A stale handle is FOUNDRY_ERR_INVALID_HANDLE. Another asset kind or loader is
     * FOUNDRY_ERR_UNSUPPORTED. An absent engine or source loader is
     * FOUNDRY_ERR_UNAVAILABLE. */
    FoundryResult (*script_source_copy)(FoundryAsset asset, uint8_t *buffer,
                                        uint64_t capacity, uint64_t *needed,
                                        uint64_t *revision);

    /* -- Mod management (v3) ---------------------------------------------------------- */

    /*
     * What a player has installed and chosen, answered when the host supplied its mod set.
     * A host that did not answers FOUNDRY_ERR_UNAVAILABLE to every call here.
     *
     * **Nothing here changes the running game.** A selection applies at the next start
     * (ADR-0040): this session keeps the packages it started with, which is what `loaded`
     * reports, while everything named `pending` describes the next start.
     *
     * Every walk's cursor is refused with FOUNDRY_ERR_INVALID_ARGUMENT after a successful
     * change, and every borrowed string lasts until one. Start the walk again.
     */

    /* Every copy of every package found, duplicates included: each folder the host searches,
     * in the host's order, and each folder's packages sorted by file name. */
    FoundryResult (*mods_installed_next)(FoundryCursor *cursor, FoundryModInfo *out);
    /* The player's list, in the player's order, which is the order `mods_move` edits. The
     * next start loads it in this order wherever dependencies allow. */
    FoundryResult (*mods_pending_next)(FoundryCursor *cursor, FoundryModPending *out);
    /* The dependencies of `package`, in its manifest's order. Asked of the copy the next start
     * would load, or of the first copy found when none would. FOUNDRY_ERR_NOT_FOUND when no
     * copy is installed. */
    FoundryResult (*mods_requirement_next)(FoundryContentId package, FoundryCursor *cursor,
                                           FoundryModRequirement *out);
    /* Every record `package` provides that another package in the pending order provides
     * too, sorted by the record's spelling. `package` won when it is `winner`. Nothing, not
     * an error, for a package that would not load. */
    FoundryResult (*mods_conflict_next)(FoundryContentId package, FoundryCursor *cursor,
                                        FoundryModConflict *out);
    /* Every package in the pending order that provides `record`, in load order; the last is
     * the winner. Nothing for a record no package provides. */
    FoundryResult (*mods_provider_next)(FoundryContentId record, FoundryCursor *cursor,
                                        FoundryModProvider *out);
    /* Every profile, by key, including ones whose files cannot be used. */
    FoundryResult (*mods_profile_next)(FoundryCursor *cursor, FoundryModProfile *out);
    FoundryResult (*mods_profile_active)(FoundryModProfileState *out);

    /*
     * Changes. **Each one answers FOUNDRY_ERR_REFUSED unless the host granted writes** when
     * it supplied the set. A host that shows its own mod screen grants them; one without a
     * screen has no reason to. The grant is the host's, made once, and not per mod.
     *
     * Consent to run a package's native code is not here and never will be: it is the
     * player's, given on the host's own screen, and no code can grant it to itself.
     */

    /* Enables a package at the end of the player's list, or removes it from the list. Either
     * is a no-op when already so. A required package is FOUNDRY_ERR_REFUSED, and enabling an
     * id that no installed package or profile has ever named is FOUNDRY_ERR_NOT_FOUND. */
    FoundryResult (*mods_set_enabled)(FoundryContentId id, FoundryBool enabled);
    /* Moves an enabled package to index `to` of the player's list, clamped to its end. Any
     * index is accepted: `pending_position` shows where dependencies let it land.
     * FOUNDRY_ERR_NOT_FOUND when the player has not enabled it. */
    FoundryResult (*mods_move)(FoundryContentId id, uint32_t to);
    /* Discards every pending change, the pending profile included. */
    FoundryResult (*mods_revert)(void);
    /* Writes the pending selection into the pending profile and makes it the one the next
     * start uses. FOUNDRY_ERR_UNAVAILABLE when the host keeps no profiles.
     * FOUNDRY_ERR_INTERNAL when the profile was written but the host could not record that
     * the next start should use it. */
    FoundryResult (*mods_apply)(void);
    /* Profiles. A name is 1 to 64 bytes of UTF-8 without control characters, or
     * FOUNDRY_ERR_INVALID_ARGUMENT. Create and copy write at once, under the smallest
     * unused key, select nothing, and answer FOUNDRY_ERR_LIMIT past 64 profiles. A copy of
     * the pending profile includes its unapplied changes. */
    FoundryResult (*mods_profile_create)(FoundryStr name, uint32_t *out);
    FoundryResult (*mods_profile_copy)(uint32_t source, FoundryStr name, uint32_t *out);
    /* Written at once. */
    FoundryResult (*mods_profile_rename)(uint32_t key, FoundryStr name);
    /* FOUNDRY_ERR_REFUSED for the saved or the pending profile, so the last one never goes. */
    FoundryResult (*mods_profile_delete)(uint32_t key);
    /* Makes `key` the pending profile and its list the pending list, dropping unapplied
     * changes. FOUNDRY_ERR_REFUSED for a profile whose file cannot be used. */
    FoundryResult (*mods_profile_select)(uint32_t key);

    /* -- Content themes and the game widget set (v3) ------------------------------------ */

    /*
     * A theme is content: a `foundry:ui_theme` record naming an atlas, a font, sizes,
     * colours, nine-slice patches and named icons. Any package may override it.
     *
     * Resolving one returns a handle the host owns, with the theme's textures held. There is
     * no release: the host keeps up to 16 at once and lets them all go when
     * `content_generation` moves, after which each handle is FOUNDRY_ERR_INVALID_HANDLE and
     * the theme stack is emptied. Resolve again then; the same id returns the same handle
     * until it does.
     *
     * FOUNDRY_ERR_NOT_FOUND for an id no package provides, and FOUNDRY_ERR_REFUSED for a
     * record of another schema or a theme whose fields fail validation, which the host's log
     * names. FOUNDRY_ERR_REFUSED inside a frame.
     */
    FoundryResult (*ui_theme_resolve)(FoundryContentId id, FoundryTheme *out);
    /* Makes a theme's style and skin the context's for the frames that follow, up to 8
     * deep; `ui_theme_pop` restores what was there. **Only between frames**: one frame is
     * drawn with one font and one atlas, so both answer FOUNDRY_ERR_REFUSED inside one. */
    FoundryResult (*ui_theme_push)(FoundryTheme theme);
    FoundryResult (*ui_theme_pop)(void);
    /* Everything described inside is drawn faded and takes no hover, press or focus, while
     * still keeping the pointer from reaching the game. Nests. `ui_end` closes any left
     * open and answers FOUNDRY_ERR_REFUSED. */
    FoundryResult (*ui_begin_disabled)(void);
    FoundryResult (*ui_end_disabled)(void);
    /* The part of the current region not yet used: `x` and `y` are where the next widget
     * goes. How a caller finds where the rows of a reorder list begin. */
    FoundryResult (*ui_region_remaining)(FoundryUiRect *out);
    /* A row of tabs. `*selected` is the tab drawn selected on the way in, below `count`, and
     * the one to draw next frame on the way out. At most 256. A tab's identity is `id` and
     * its index, never its label. */
    FoundryResult (*ui_tabs)(FoundryUiId id, const FoundryStr *labels, uint32_t count,
                             uint32_t *selected);
    /* A full-width row that knows whether it is selected. `*clicked` on a completed click. */
    FoundryResult (*ui_selectable)(FoundryUiId id, FoundryStr text, FoundryBool selected,
                                   FoundryBool *clicked);
    /* Reorder grips over `count` rows the caller has already described in a vertical
     * region, each one line high and separated by the style's spacing. `bounds` covers them
     * all, from where the first began. Dragging a grip draws an insertion line, may leave the
     * list, and completes a move on release. */
    FoundryResult (*ui_reorder_list)(FoundryUiId id, const FoundryUiRect *bounds,
                                     uint32_t count, FoundryUiReorderMove *out);
    /* A button that moves row `index` of `count` one way. It draws disabled, and never
     * completes a move, when that move is impossible. */
    FoundryResult (*ui_reorder_button)(FoundryUiId id, FoundryStr text, uint32_t index,
                                       uint32_t count, FoundryUiReorderDirection direction,
                                       FoundryUiReorderMove *out);
    /* The pushed theme's icon called `name`, drawn at `size`. `*found` is false for a name
     * the theme lacks, and the space is kept anyway, so an absent optional icon moves no
     * column after it. Both icon and image answer FOUNDRY_ERR_REFUSED in a frame with no
     * theme pushed around it: an atlas is only ever the pushed theme's. */
    FoundryResult (*ui_icon)(FoundryStr name, FoundryUiVec2 size, FoundryUiColor tint,
                             FoundryBool *found);
    /* A region of the pushed theme's atlas, drawn at `size`. */
    FoundryResult (*ui_image)(const FoundryUiImageSource *source, FoundryUiVec2 size,
                              FoundryUiColor tint);

    /* -- Authoring: workspaces (v4, ADR-0042) ------------------------------------------ */

    /* The workspaces this host granted, in a stable order. Nothing here opens one: a
     * workspace is a directory the application decided to grant, and a client that could
     * name a path would be a client with a private path into the filesystem. */
    FoundryResult (*author_workspace_next)(FoundryCursor *cursor, FoundryWorkspace *out);
    FoundryResult (*author_workspace_info)(FoundryWorkspace workspace,
                                           FoundryAuthorWorkspaceInfo *out);
    FoundryResult (*author_workspace_revision)(FoundryWorkspace workspace, uint64_t *out);
    /* The bounds this workspace was configured with, so a FOUNDRY_ERR_LIMIT can be
     * explained rather than guessed at. */
    FoundryResult (*author_workspace_limits)(FoundryWorkspace workspace,
                                             FoundryAuthorLimits *out);

    /* -- Authoring: documents ---------------------------------------------------------- */

    FoundryResult (*author_document_next)(FoundryWorkspace workspace, FoundryCursor *cursor,
                                          FoundryDocument *out);
    FoundryResult (*author_document_info)(FoundryDocument document,
                                          FoundryAuthorDocumentInfo *out);
    /* A new `.fdt` file, named relative to the package root, in a directory that already
     * exists. It lives in memory until a save publishes it. */
    FoundryResult (*author_document_create)(FoundryWorkspace workspace,
                                            uint64_t expected_revision, FoundryStr path,
                                            FoundryDocument *out);
    /* Adopt the bytes on disk. Refused while the draft is dirty: discard first, which is a
     * separate deliberate action. Both answer FOUNDRY_OK with the unchanged revision when
     * there was nothing to do. */
    FoundryResult (*author_document_refresh)(FoundryDocument document,
                                             uint64_t expected_revision, uint64_t *revision);
    /* Restore the last saved baseline and clear the history, as one revisioned action. */
    FoundryResult (*author_document_discard)(FoundryDocument document,
                                             uint64_t expected_revision, uint64_t *revision);
    FoundryResult (*author_document_copy_source)(FoundryDocument document, uint8_t *buffer,
                                                 uint64_t capacity, uint64_t *needed);

    /* -- Authoring: the schema tree ---------------------------------------------------- */

    /* Every schema an author may write in this package, by the spelling that goes in the
     * file: the engine's own, every dependency's, and every one this package declares. */
    FoundryResult (*author_schema_next)(FoundryWorkspace workspace, FoundryCursor *cursor,
                                        FoundrySchemaNode *out);
    FoundryResult (*author_schema_find)(FoundryWorkspace workspace, FoundryStr name,
                                        FoundrySchemaNode *out);
    FoundryResult (*author_schema_node_info)(FoundrySchemaNode node,
                                             FoundryAuthorSchemaNodeInfo *out);
    /* One field of a schema or of a nested block, or — for a list — its element type,
     * which is its one child. */
    FoundryResult (*author_schema_node_child)(FoundrySchemaNode node, uint32_t index,
                                              FoundrySchemaNode *out);
    /* The declared default as a traversable value, or FOUNDRY_ERR_NOT_FOUND. */
    FoundryResult (*author_schema_node_default)(FoundrySchemaNode node,
                                                FoundrySourceNode *out);

    /* -- Authoring: the source, dependency and preview trees --------------------------- */

    /* The record definitions written in this document. An imported record belongs to the
     * file it was written in and is walked there. */
    FoundryResult (*author_record_next)(FoundryDocument document, FoundryCursor *cursor,
                                        FoundrySourceNode *out);
    FoundryResult (*author_dependency_next)(FoundryWorkspace workspace, FoundryCursor *cursor,
                                            FoundryAuthorPackageInfo *out);
    FoundryResult (*author_dependency_record_next)(FoundryWorkspace workspace,
                                                   uint32_t package, FoundryCursor *cursor,
                                                   FoundrySourceNode *out);
    /* The records the last preview activation published, read through the same node calls
     * as a draft. FOUNDRY_ERR_UNAVAILABLE without a preview grant, FOUNDRY_ERR_NOT_FOUND
     * before anything has been activated. */
    FoundryResult (*author_preview_record_next)(FoundryWorkspace workspace,
                                                FoundryCursor *cursor,
                                                FoundrySourceNode *out);
    FoundryResult (*author_node_info)(FoundrySourceNode node, FoundryAuthorNodeInfo *out);
    FoundryResult (*author_node_child)(FoundrySourceNode node, uint32_t index,
                                       FoundrySourceNode *out);
    FoundryResult (*author_node_field)(FoundrySourceNode node, FoundryStr name,
                                       FoundrySourceNode *out);
    /* The exact value, as text plus its declared type. FOUNDRY_ERR_UNSUPPORTED for a
     * container, which `author_node_info` already describes. */
    FoundryResult (*author_node_scalar)(FoundrySourceNode node, FoundryAuthorValue *out);
    /* The same text, into the caller's buffer: what to use rather than keeping a borrow. */
    FoundryResult (*author_node_copy_text)(FoundrySourceNode node, uint8_t *buffer,
                                           uint64_t capacity, uint64_t *needed);

    /* -- Authoring: commands ----------------------------------------------------------- */

    /*
     * Every command carries the revision the caller believes it is editing, and a stale one
     * is FOUNDRY_ERR_REFUSED with nothing changed. Each is atomic in memory: a failure
     * leaves the old bytes, the old revision and the whole history intact.
     *
     * Each also invalidates **every** outstanding node handle, including ones it did not
     * touch, because a node is a position in a parse and the command replaced the parse.
     */
    FoundryResult (*author_record_create)(FoundryDocument document, uint64_t expected_revision,
                                          FoundryStr schema, FoundryStr id,
                                          FoundryAuthorEdit *out);
    FoundryResult (*author_record_duplicate)(FoundrySourceNode record,
                                             FoundryDocument destination,
                                             uint64_t expected_revision, FoundryStr id,
                                             FoundryAuthorEdit *out);
    /* A whole-record override of a read-only dependency definition, copied exactly. A
     * future upstream field is not merged into it later; the client says so. */
    FoundryResult (*author_record_override)(FoundrySourceNode dependency_record,
                                            FoundryDocument destination,
                                            uint64_t expected_revision,
                                            FoundryAuthorEdit *out);
    FoundryResult (*author_record_delete)(FoundrySourceNode record, uint64_t expected_revision,
                                          FoundryAuthorEdit *out);
    FoundryResult (*author_value_set)(FoundrySourceNode node, uint64_t expected_revision,
                                      const FoundryAuthorValue *value, FoundryAuthorEdit *out);
    FoundryResult (*author_value_unset)(FoundrySourceNode node, uint64_t expected_revision,
                                        FoundryAuthorEdit *out);
    FoundryResult (*author_list_insert)(FoundrySourceNode list, uint64_t expected_revision,
                                        uint32_t index, const FoundryAuthorValue *value,
                                        FoundryAuthorEdit *out);
    FoundryResult (*author_list_remove)(FoundrySourceNode list, uint64_t expected_revision,
                                        uint32_t index, FoundryAuthorEdit *out);
    FoundryResult (*author_list_move)(FoundrySourceNode list, uint64_t expected_revision,
                                      uint32_t from, uint32_t to, FoundryAuthorEdit *out);
    FoundryResult (*author_undo)(FoundryWorkspace workspace, uint64_t expected_revision,
                                 FoundryAuthorEdit *out);
    FoundryResult (*author_redo)(FoundryWorkspace workspace, uint64_t expected_revision,
                                 FoundryAuthorEdit *out);

    /* -- Authoring: persistence -------------------------------------------------------- */

    /* One file, published atomically. `durable` and `outcome` are separate answers: a
     * publication that succeeded with weaker crash durability is not a failure. */
    FoundryResult (*author_save_document)(FoundryDocument document, uint64_t expected_revision,
                                          FoundryAuthorSaveResult *out);
    /* Every dirty file, in stable relative-name order, stopping at the first failure. */
    FoundryResult (*author_save_all)(FoundryWorkspace workspace, uint64_t expected_revision,
                                     FoundryAuthorSaveAll *out);
    /* What the last save-all did, file by file. */
    FoundryResult (*author_save_entry_next)(FoundryWorkspace workspace, FoundryCursor *cursor,
                                            FoundryAuthorSaveEntry *out);

    /* -- Authoring: diagnostics -------------------------------------------------------- */

    /* Compile the current drafts without keeping anything. The diagnostics are the answer;
     * the result code says only whether the attempt could be made. */
    FoundryResult (*author_validate)(FoundryWorkspace workspace, uint64_t expected_revision);
    /* The last operation's diagnostic snapshot, readable until the next operation replaces
     * it. Nothing here requires scraping a log. */
    FoundryResult (*author_diagnostic_next)(FoundryWorkspace workspace, FoundryCursor *cursor,
                                            FoundryAuthorDiagnostic *out);

    /* -- Authoring: products ----------------------------------------------------------- */

    /* Compile the **saved** bytes into a private candidate. Refused while any document is
     * dirty or has changed on disk. A successful build is kept until it is released. */
    FoundryResult (*author_build)(FoundryWorkspace workspace, uint64_t expected_revision,
                                  FoundryBuild *out);
    FoundryResult (*author_build_info)(FoundryBuild build, FoundryAuthorBuildInfo *out);
    /* Refused while a preview is holding this build: releasing deletes the files the
     * loaded content is reading. */
    FoundryResult (*author_build_release)(FoundryBuild build);
    FoundryResult (*author_export_next)(FoundryWorkspace workspace, FoundryCursor *cursor,
                                        FoundryAuthorExportInfo *out);
    /* Write a build to one of the destinations the host configured, by its number. Files
     * are replaced one at a time and `*written` says how many were, so a partial
     * publication is reported rather than implied. */
    FoundryResult (*author_build_export)(FoundryBuild build, uint32_t destination,
                                         uint32_t *written);
    /* Ask the host to make this build the loaded content. FOUNDRY_ERR_UNAVAILABLE where the
     * host granted no preview; FOUNDRY_ERR_REFUSED when it declined, in which case whatever
     * was loaded before still is. */
    FoundryResult (*author_preview_activate)(FoundryBuild build);
    FoundryResult (*author_preview_info)(FoundryWorkspace workspace,
                                         FoundryAuthorPreviewInfo *out);

    /* -- Networking: grants (v5) ------------------------------------------------------- */

    /*
     * Every call answers FOUNDRY_ERR_UNAVAILABLE where the host supplied no network service,
     * and FOUNDRY_ERR_REFUSED for a grant the host did not publish, or any handle into a
     * session on one. Pumping is the host's: nothing here waits or does network work.
     */

    /* The grants this host published, in the order it gave them. */
    FoundryResult (*net_grant_next)(FoundryCursor *cursor, FoundryNetGrantInfo *out);

    /* -- Networking: sessions ---------------------------------------------------------- */

    /* A session by grant, at most one per grant. FOUNDRY_ERR_NOT_FOUND for a grant the
     * service does not hold. */
    FoundryResult (*net_session_create)(FoundryContentId grant, FoundryNetSession *out);
    /* Ends it now: its listener, every peer and every event still queued for it. */
    FoundryResult (*net_session_close)(FoundryNetSession session);
    FoundryResult (*net_session_info)(FoundryNetSession session, FoundryNetSessionInfo *out);

    /* -- Networking: channels ---------------------------------------------------------- */

    /* While the session is configuring. Unique, bounded, and at most one latest-state
     * channel, which must run server to client. */
    FoundryResult (*net_channel_register)(FoundryNetSession session,
                                          const FoundryNetChannelDesc *desc);
    /* In registration order while configuring; in id order once frozen. */
    FoundryResult (*net_channel_next)(FoundryNetSession session, FoundryCursor *cursor,
                                      FoundryNetChannelDesc *out);

    /* -- Networking: starting ---------------------------------------------------------- */

    /* A server session listens at its grant's endpoint, freezing its channels. */
    FoundryResult (*net_session_listen)(FoundryNetSession session);
    /* A client session connects to its grant's server. It may connect again once its last
     * connection has ended, as a fresh participant. */
    FoundryResult (*net_session_connect)(FoundryNetSession session, FoundryNetPeer *out);

    /* -- Networking: peers ------------------------------------------------------------- */

    /* A session's peers in slot order. A connection added or removed during the walk makes
     * the cursor FOUNDRY_ERR_INVALID_ARGUMENT; begin again. */
    FoundryResult (*net_peer_next)(FoundryNetSession session, FoundryCursor *cursor,
                                   FoundryNetPeer *out);
    FoundryResult (*net_peer_info)(FoundryNetPeer peer, FoundryNetPeerInfo *out);
    /* `reason` is a FOUNDRY_NET_DISCONNECT_ value, told to the peer if it can still be. */
    FoundryResult (*net_peer_disconnect)(FoundryNetPeer peer, int32_t reason);

    /* -- Networking: events and statistics --------------------------------------------- */

    /* The oldest event of a published session; FOUNDRY_END when there is none. Every
     * connection's events were reserved when it could first produce them, so none is
     * dropped — and a consumer that stops reading them stops new peers being admitted. */
    FoundryResult (*net_event_next)(FoundryNetEvent *out);
    FoundryResult (*net_stats)(FoundryNetStats *out);

    /* -- Networking: initial state ----------------------------------------------------- */

    /* A server sends a synchronizing peer its one complete baseline, stamped with the tick
     * it describes, on the session's latest-state channel. Never replaced. */
    FoundryResult (*net_baseline_send)(FoundryNetPeer peer, uint64_t tick, const void *bytes,
                                       uint32_t size);
    /* A client acknowledges the baseline it took and applied, by the sequence and tick its
     * delivery named. Only this activates the peer. */
    FoundryResult (*net_baseline_acknowledge)(FoundryNetPeer peer, uint64_t sequence,
                                              uint64_t tick);

    /* -- Networking: sending ----------------------------------------------------------- */

    /* A server publishes a peer's newest complete state, copied. It replaces one not yet
     * sent, waits behind the baseline until activation, and may not go back in ticks. */
    FoundryResult (*net_state_publish)(FoundryNetPeer peer, uint64_t tick, const void *bytes,
                                       uint32_t size);
    /* A reliable message to an active peer, copied: from a client, a command. `*number`
     * counts from 1 on this connection. FOUNDRY_ERR_LIMIT when the queue is full; an
     * accepted message is never dropped, and is not proof the other side applied it. */
    FoundryResult (*net_command_send)(FoundryNetPeer peer, FoundryContentId channel,
                                      const void *bytes, uint32_t size, uint64_t *number);

    /* -- Networking: receiving --------------------------------------------------------- */

    /* What a client would take next, or FOUNDRY_END. FOUNDRY_ERR_REFUSED on a server,
     * whose commands arrive only as admitted batches. */
    FoundryResult (*net_delivery_next)(FoundryNetPeer peer, FoundryNetDelivery *out);
    /* Takes it, copying its payload. `*needed` is always set; a short buffer is
     * FOUNDRY_ERR_LIMIT and takes nothing. */
    FoundryResult (*net_delivery_take)(FoundryNetPeer peer, uint8_t *buffer, uint64_t capacity,
                                       uint64_t *needed, FoundryNetDelivery *out);

    /* -- Networking: admission --------------------------------------------------------- */

    /* Freezes a server session's commands for `tick`, which strictly increases, replacing
     * the previous batch: at most the per-peer budget from each active peer, ordered by
     * participant and then number. What is left waits for a later tick. */
    FoundryResult (*net_batch_admit)(FoundryNetSession session, uint64_t tick, uint32_t *count);
    FoundryResult (*net_batch_command)(FoundryNetSession session, uint32_t index,
                                       FoundryNetCommand *out);
    FoundryResult (*net_batch_copy)(FoundryNetSession session, uint32_t index, uint8_t *buffer,
                                    uint64_t capacity, uint64_t *needed);

    FoundryResult (*render3d_instance_create)(FoundryMod self, FoundryContentId model, const FoundryMat4 * world, FoundryInstance * out);
    FoundryResult (*render3d_instance_destroy)(FoundryInstance instance);
    FoundryResult (*render3d_instance_set_world)(FoundryInstance instance, const FoundryMat4 * world);
    FoundryResult (*render3d_instance_set_material)(FoundryInstance instance, uint32_t slot, FoundryContentId material);
    FoundryResult (*render3d_instance_set_visible)(FoundryInstance instance, FoundryBool visible);
    FoundryResult (*render3d_light_create)(FoundryMod self, const FoundryLight3D * light, FoundryLight * out);
    FoundryResult (*render3d_light_set)(FoundryLight light, const FoundryLight3D * value);
    FoundryResult (*render3d_light_destroy)(FoundryLight light);
    FoundryResult (*render3d_camera_get)(FoundryCamera3D * out);
    FoundryResult (*world_transform_get)(FoundryEntity entity, FoundryTransform * out);
    FoundryResult (*world_transform_set)(FoundryEntity entity, const FoundryTransform * value);
    FoundryResult (*world_parent_get)(FoundryEntity entity, FoundryEntity * out);
    FoundryResult (*world_parent_set)(FoundryEntity entity, FoundryEntity parent, int32_t mode);
    FoundryResult (*world_world_transform)(FoundryEntity entity, FoundryMat4 * out);
    FoundryResult (*physics3d_raycast)(FoundryVec3 origin, FoundryVec3 direction, float max_distance, const FoundryFilter3D * filter, FoundryRayHit3D * out, FoundryBool * hit);
    FoundryResult (*physics3d_shape_cast)(const FoundryShape3D * shape, const FoundryPose3D * pose, FoundryVec3 displacement, const FoundryFilter3D * filter, FoundryHit3D * out, FoundryBool * hit);
    FoundryResult (*physics3d_overlap)(const FoundryShape3D * shape, const FoundryPose3D * pose, const FoundryFilter3D * filter, FoundryOverlap3D * out, uint32_t capacity, uint32_t * count, uint32_t * total);
    FoundryResult (*physics3d_body_create)(FoundryMod self, const FoundryBody3DDesc * desc, FoundryBody3D * out);
    FoundryResult (*physics3d_body_destroy)(FoundryBody3D body);
    FoundryResult (*physics3d_body_set_pose)(FoundryBody3D body, const FoundryPose3D * pose);
    FoundryResult (*physics3d_body_set_filter)(FoundryBody3D body, uint32_t layer, uint32_t mask);
    FoundryResult (*physics3d_body_get)(FoundryBody3D body, FoundryBody3DDesc * out);
    FoundryResult (*physics3d_character_create)(FoundryMod self, const FoundryCharacterConfig * config, FoundryVec3 feet, uint64_t user, FoundryCharacter * out);
    FoundryResult (*physics3d_character_destroy)(FoundryCharacter character);
    FoundryResult (*physics3d_character_move)(FoundryCharacter character, FoundryVec3 displacement, FoundryCharacterMove * out);
    FoundryResult (*physics3d_character_set_feet)(FoundryCharacter character, FoundryVec3 feet);
    FoundryResult (*physics3d_character_feet)(FoundryCharacter character, FoundryVec3 * out);
    FoundryResult (*physics3d_character_body)(FoundryCharacter character, FoundryBody3D * out);

    /* -- Authoring: background jobs (v7) ------------------------------------------------ */

    /* Start a validate or build (FoundryAuthorJobKind). Refuses exactly what author_validate
     * and author_build refuse, and FOUNDRY_ERR_REFUSED while this workspace has a job. */
    FoundryResult (*author_job_start)(FoundryWorkspace workspace, uint32_t kind,
                                      uint64_t expected_revision, FoundryAuthorJob *out);
    /* Pending until the compile returns; then the result, the same at every later poll. */
    FoundryResult (*author_job_poll)(FoundryAuthorJob job, FoundryAuthorJobStatus *out);
    /* Forget a finished job, or cancel a pending one: its handle stops resolving at once,
     * and a cancelled build's candidate is removed once its compile has returned. A
     * succeeded build is not released by this. */
    FoundryResult (*author_job_release)(FoundryAuthorJob job);
} FoundryApi_v7;

/* == Input (v8) ========================================================================= */

/*
 * The keyboard, the mouse, gamepads and actions, read-only (input.md §10, ADR-0090).
 *
 * **As the tick sees it.** Inside a system's callback every input call answers that step's
 * view: a press, a release and a mouse delta reach exactly one step, the first after they
 * happened, whatever the frame rate, and later steps in the same frame see held state only.
 * Anywhere else a call answers the frame's view. A mod's simulation therefore reads input
 * exactly as the game's does. Local input is still local: a networked game carries it as
 * commands (ADR-0044).
 *
 * Every number below is part of the contract and is never renumbered. Keys, mouse buttons
 * and pad buttons are named by **physical position**, as on a US QWERTY keyboard and an
 * Xbox-style pad; what is printed on them is input_key_label and a pad's face labels.
 * Enabling contexts, writing bindings, capture, rumble and audio outputs are not here: each
 * changes what a player experiences, and each waits for a host grant (M48).
 */

/* Key numbers, by position. A set's bit n % 64 of word n / 64 is key n. */
typedef enum FoundryKey {
    FOUNDRY_KEY_UNKNOWN = 0,
    FOUNDRY_KEY_A = 1,
    FOUNDRY_KEY_B = 2,
    FOUNDRY_KEY_C = 3,
    FOUNDRY_KEY_D = 4,
    FOUNDRY_KEY_E = 5,
    FOUNDRY_KEY_F = 6,
    FOUNDRY_KEY_G = 7,
    FOUNDRY_KEY_H = 8,
    FOUNDRY_KEY_I = 9,
    FOUNDRY_KEY_J = 10,
    FOUNDRY_KEY_K = 11,
    FOUNDRY_KEY_L = 12,
    FOUNDRY_KEY_M = 13,
    FOUNDRY_KEY_N = 14,
    FOUNDRY_KEY_O = 15,
    FOUNDRY_KEY_P = 16,
    FOUNDRY_KEY_Q = 17,
    FOUNDRY_KEY_R = 18,
    FOUNDRY_KEY_S = 19,
    FOUNDRY_KEY_T = 20,
    FOUNDRY_KEY_U = 21,
    FOUNDRY_KEY_V = 22,
    FOUNDRY_KEY_W = 23,
    FOUNDRY_KEY_X = 24,
    FOUNDRY_KEY_Y = 25,
    FOUNDRY_KEY_Z = 26,
    FOUNDRY_KEY_DIGIT_0 = 27,
    FOUNDRY_KEY_DIGIT_1 = 28,
    FOUNDRY_KEY_DIGIT_2 = 29,
    FOUNDRY_KEY_DIGIT_3 = 30,
    FOUNDRY_KEY_DIGIT_4 = 31,
    FOUNDRY_KEY_DIGIT_5 = 32,
    FOUNDRY_KEY_DIGIT_6 = 33,
    FOUNDRY_KEY_DIGIT_7 = 34,
    FOUNDRY_KEY_DIGIT_8 = 35,
    FOUNDRY_KEY_DIGIT_9 = 36,
    FOUNDRY_KEY_GRAVE = 37,
    FOUNDRY_KEY_MINUS = 38,
    FOUNDRY_KEY_EQUAL = 39,
    FOUNDRY_KEY_LEFT_BRACKET = 40,
    FOUNDRY_KEY_RIGHT_BRACKET = 41,
    FOUNDRY_KEY_BACKSLASH = 42,
    FOUNDRY_KEY_SEMICOLON = 43,
    FOUNDRY_KEY_APOSTROPHE = 44,
    FOUNDRY_KEY_COMMA = 45,
    FOUNDRY_KEY_PERIOD = 46,
    FOUNDRY_KEY_SLASH = 47,
    FOUNDRY_KEY_ESCAPE = 48,
    FOUNDRY_KEY_ENTER = 49,
    FOUNDRY_KEY_TAB = 50,
    FOUNDRY_KEY_SPACE = 51,
    FOUNDRY_KEY_BACKSPACE = 52,
    FOUNDRY_KEY_DELETE = 53,
    FOUNDRY_KEY_INSERT = 54,
    FOUNDRY_KEY_LEFT = 55,
    FOUNDRY_KEY_RIGHT = 56,
    FOUNDRY_KEY_UP = 57,
    FOUNDRY_KEY_DOWN = 58,
    FOUNDRY_KEY_HOME = 59,
    FOUNDRY_KEY_END = 60,
    FOUNDRY_KEY_PAGE_UP = 61,
    FOUNDRY_KEY_PAGE_DOWN = 62,
    FOUNDRY_KEY_LEFT_SHIFT = 63,
    FOUNDRY_KEY_RIGHT_SHIFT = 64,
    FOUNDRY_KEY_LEFT_CTRL = 65,
    FOUNDRY_KEY_RIGHT_CTRL = 66,
    FOUNDRY_KEY_LEFT_ALT = 67,
    FOUNDRY_KEY_RIGHT_ALT = 68,
    FOUNDRY_KEY_LEFT_SUPER = 69,
    FOUNDRY_KEY_RIGHT_SUPER = 70,
    FOUNDRY_KEY_CAPS_LOCK = 71,
    FOUNDRY_KEY_F1 = 72,
    FOUNDRY_KEY_F2 = 73,
    FOUNDRY_KEY_F3 = 74,
    FOUNDRY_KEY_F4 = 75,
    FOUNDRY_KEY_F5 = 76,
    FOUNDRY_KEY_F6 = 77,
    FOUNDRY_KEY_F7 = 78,
    FOUNDRY_KEY_F8 = 79,
    FOUNDRY_KEY_F9 = 80,
    FOUNDRY_KEY_F10 = 81,
    FOUNDRY_KEY_F11 = 82,
    FOUNDRY_KEY_F12 = 83,
    FOUNDRY_KEY_KP_0 = 84,
    FOUNDRY_KEY_KP_1 = 85,
    FOUNDRY_KEY_KP_2 = 86,
    FOUNDRY_KEY_KP_3 = 87,
    FOUNDRY_KEY_KP_4 = 88,
    FOUNDRY_KEY_KP_5 = 89,
    FOUNDRY_KEY_KP_6 = 90,
    FOUNDRY_KEY_KP_7 = 91,
    FOUNDRY_KEY_KP_8 = 92,
    FOUNDRY_KEY_KP_9 = 93,
    FOUNDRY_KEY_KP_DIVIDE = 94,
    FOUNDRY_KEY_KP_MULTIPLY = 95,
    FOUNDRY_KEY_KP_MINUS = 96,
    FOUNDRY_KEY_KP_PLUS = 97,
    FOUNDRY_KEY_KP_ENTER = 98,
    FOUNDRY_KEY_KP_PERIOD = 99,
    FOUNDRY_KEY_KP_EQUAL = 100,
    FOUNDRY_KEY_NUM_LOCK = 101,
    FOUNDRY_KEY_PRINT_SCREEN = 102,
    FOUNDRY_KEY_SCROLL_LOCK = 103,
    FOUNDRY_KEY_PAUSE = 104,
    FOUNDRY_KEY_MENU = 105
} FoundryKey;

/* Mouse buttons, as bits of FoundryMouseState's masks (1u << n). */
typedef enum FoundryMouseButton {
    FOUNDRY_MOUSE_LEFT = 0,
    FOUNDRY_MOUSE_RIGHT = 1,
    FOUNDRY_MOUSE_MIDDLE = 2,
    FOUNDRY_MOUSE_BACK = 3,
    FOUNDRY_MOUSE_FORWARD = 4
} FoundryMouseButton;

/* Pad buttons by position, as bits of FoundryGamepadState's masks (1u << n). */
typedef enum FoundryPadButton {
    FOUNDRY_PAD_SOUTH = 0,
    FOUNDRY_PAD_EAST = 1,
    FOUNDRY_PAD_WEST = 2,
    FOUNDRY_PAD_NORTH = 3,
    FOUNDRY_PAD_BACK = 4,
    FOUNDRY_PAD_GUIDE = 5,
    FOUNDRY_PAD_START = 6,
    FOUNDRY_PAD_LEFT_STICK_PRESS = 7,
    FOUNDRY_PAD_RIGHT_STICK_PRESS = 8,
    FOUNDRY_PAD_LEFT_SHOULDER = 9,
    FOUNDRY_PAD_RIGHT_SHOULDER = 10,
    FOUNDRY_PAD_DPAD_UP = 11,
    FOUNDRY_PAD_DPAD_DOWN = 12,
    FOUNDRY_PAD_DPAD_LEFT = 13,
    FOUNDRY_PAD_DPAD_RIGHT = 14,
    FOUNDRY_PAD_MISC1 = 15,
    FOUNDRY_PAD_LEFT_PADDLE1 = 16,
    FOUNDRY_PAD_LEFT_PADDLE2 = 17,
    FOUNDRY_PAD_RIGHT_PADDLE1 = 18,
    FOUNDRY_PAD_RIGHT_PADDLE2 = 19,
    FOUNDRY_PAD_TOUCHPAD_PRESS = 20
} FoundryPadButton;

/* Pad axes, indexing FoundryGamepadState.axes. Sticks are in [-1, 1] with +y up, away from
 * the player; triggers in [0, 1]. Unfiltered: what is near zero is a binding's deadzone. */
typedef enum FoundryPadAxis {
    FOUNDRY_PAD_AXIS_LEFT_X = 0,
    FOUNDRY_PAD_AXIS_LEFT_Y = 1,
    FOUNDRY_PAD_AXIS_RIGHT_X = 2,
    FOUNDRY_PAD_AXIS_RIGHT_Y = 3,
    FOUNDRY_PAD_AXIS_LEFT_TRIGGER = 4,
    FOUNDRY_PAD_AXIS_RIGHT_TRIGGER = 5
} FoundryPadAxis;

/* What family a pad belongs to. */
typedef enum FoundryPadKind {
    FOUNDRY_PAD_KIND_STANDARD = 0,
    FOUNDRY_PAD_KIND_XBOX = 1,
    FOUNDRY_PAD_KIND_PLAYSTATION = 2,
    FOUNDRY_PAD_KIND_NINTENDO = 3,
    FOUNDRY_PAD_KIND_OTHER = 4
} FoundryPadKind;

/* What is printed on a face button. */
typedef enum FoundryPadLabel {
    FOUNDRY_PAD_LABEL_NONE = 0,
    FOUNDRY_PAD_LABEL_A = 1,
    FOUNDRY_PAD_LABEL_B = 2,
    FOUNDRY_PAD_LABEL_X = 3,
    FOUNDRY_PAD_LABEL_Y = 4,
    FOUNDRY_PAD_LABEL_CROSS = 5,
    FOUNDRY_PAD_LABEL_CIRCLE = 6,
    FOUNDRY_PAD_LABEL_SQUARE = 7,
    FOUNDRY_PAD_LABEL_TRIANGLE = 8
} FoundryPadLabel;

/* FoundryKeyboardState.modifiers. Either side of a pair sets its bit. */
#define FOUNDRY_MODIFIER_SHIFT 0x1u
#define FOUNDRY_MODIFIER_CTRL 0x2u
#define FOUNDRY_MODIFIER_ALT 0x4u
#define FOUNDRY_MODIFIER_SUPER 0x8u
#define FOUNDRY_MODIFIER_CAPS_LOCK 0x10u
#define FOUNDRY_MODIFIER_NUM_LOCK 0x20u

/* What FoundryMouseState's motion is measured in: logical points, or the device's own counts
 * where the platform delivers them under capture. It names what arrived, never what was
 * asked for. */
typedef enum FoundryMotionUnit {
    FOUNDRY_MOTION_POINTS = 0,
    FOUNDRY_MOTION_COUNTS = 1
} FoundryMotionUnit;

/* An action's kind, as its foundry:input_action record declares it. */
typedef enum FoundryActionKind {
    FOUNDRY_ACTION_BUTTON = 0,
    FOUNDRY_ACTION_AXIS = 1,
    FOUNDRY_ACTION_VECTOR = 2,
    FOUNDRY_ACTION_DELTA = 3
} FoundryActionKind;

/* Which component of a vector action a binding feeds. */
typedef enum FoundryAxis {
    FOUNDRY_AXIS_X = 0,
    FOUNDRY_AXIS_Y = 1
} FoundryAxis;

/* 104 bytes. */
typedef struct FoundryKeyboardState {
    uint64_t held[4];
    uint64_t pressed[4];
    uint64_t released[4];
    /* FOUNDRY_MODIFIER_* bits. */
    uint32_t modifiers;
    FoundryBool focused;
    uint8_t reserved[3];
} FoundryKeyboardState;

/* 56 bytes. Positions in logical points and in pixels, +y down; the wheel in notches. */
typedef struct FoundryMouseState {
    float x;
    float y;
    float pixel_x;
    float pixel_y;
    /* Summed since the view's previous answer, in `motion_unit`. */
    float motion_x;
    float motion_y;
    float wheel_x;
    float wheel_y;
    /* FoundryMotionUnit. */
    int32_t motion_unit;
    /* FoundryMouseButton bits. */
    uint32_t buttons_held;
    uint32_t buttons_pressed;
    uint32_t buttons_released;
    FoundryBool captured;
    uint8_t reserved[7];
} FoundryMouseState;

/* 56 bytes. */
typedef struct FoundryGamepadState {
    FoundryBool connected;
    uint8_t reserved0[3];
    /* FoundryPadKind. */
    int32_t kind;
    /* Counts connections to this slot: another number is another pad. Zero for a slot no pad
     * has sat in. */
    uint32_t generation;
    /* FoundryPadButton bits. */
    uint32_t buttons_held;
    uint32_t buttons_pressed;
    uint32_t buttons_released;
    /* Indexed by FoundryPadAxis. */
    float axes[6];
    /* FoundryPadLabel for the south, east, west and north buttons, in that order. */
    uint8_t face[4];
    uint8_t reserved[4];
} FoundryGamepadState;

/* 16 bytes. A button's value is (1, 0) while held; an axis's is in x, in [-1, 1]; a
 * vector's has length at most 1; a delta's is unbounded. */
typedef struct FoundryActionState {
    FoundryBool held;
    FoundryBool pressed;
    FoundryBool released;
    uint8_t reserved;
    /* FoundryActionKind. */
    int32_t kind;
    float value_x;
    float value_y;
} FoundryActionState;

/* 40 bytes. One effective binding, in its record's shape. */
typedef struct FoundryBinding {
    /* The source's stable name: "key.space", "mouse.motion", "pad.left_stick". */
    FoundryStr source;
    /* FoundryAxis. */
    int32_t axis;
    float scale;
    float threshold;
    float deadzone;
    /* The player's override is in force for this action. */
    FoundryBool overridden;
    uint8_t reserved[7];
} FoundryBinding;

/* v7 unchanged followed by 11 calls; version=8, size=sizeof(FoundryApi_v8). */
typedef struct FoundryApi_v8 {
    /* Always 8, and `sizeof(FoundryApi_v8)` as the host built it. Both are redundant with
     * `get_api`, and both are here for the case the query cannot reach: a crash dump on a
     * player's machine, where the one thing worth knowing is whether the mod was built
     * against this header. Eight bytes, and every other answer involves asking the player to
     * reproduce something. */
    uint32_t version;
    uint32_t size;

    /* -- Results and logging ----------------------------------------------------------- */

    /* The name of a result code — "FOUNDRY_ERR_NOT_FOUND" — so a mod can log legibly without
     * shipping its own copy of the table and letting it go stale. Empty for a code this host
     * has never issued, which is the honest answer rather than an invented one. Always
     * available: it needs no subsystem. */
    FoundryStr (*result_name)(FoundryResult result);

    /* Writes one line to the engine's log, tagged with the mod's own scope. Available on a
     * host with no subsystems at all, deliberately: a mod refusing itself has to be able to
     * say why. */
    FoundryResult (*log_write)(FoundryMod self, FoundryLogLevel level, FoundryStr message);

    /* Walks the in-memory log ring, oldest first, from a cursor starting at
     * FOUNDRY_CURSOR_BEGIN. Returns FOUNDRY_END when there is nothing more. */
    FoundryResult (*log_next)(FoundryCursor *cursor, FoundryLogRecord *out);

    /* -- Content identity -------------------------------------------------------------- */

    /* Hashes a `namespace:name` string, validating its shape first — the same validation the
     * content compiler applies, so a string this refuses would never have compiled either.
     * `foundry_content_id` in this header hashes without validating; this is the checked
     * form, and needs no subsystem. */
    FoundryResult (*id_from_string)(FoundryStr text, FoundryContentId *out);

    /* The spelling of an id, borrowed from the package that supplied it. FOUNDRY_ERR_NOT_FOUND
     * when nothing loaded carries that id: a hash cannot be reversed, so an id nobody spells
     * has no name to give. */
    FoundryResult (*id_to_string)(FoundryContentId id, FoundryStr *out);

    /* The same spelling, copied into the caller's buffer, for a mod that needs the bytes past
     * the call. Writes `*needed` with the length whether or not it fitted and returns
     * FOUNDRY_ERR_LIMIT rather than truncating — silent truncation of a name is how a mod
     * ships with a bug nobody can see. `buffer` may be NULL when `capacity` is 0, which is
     * how a caller asks for the length alone. */
    FoundryResult (*id_copy_string)(FoundryContentId id, uint8_t *buffer, uint64_t capacity,
                                    uint64_t *needed);

    /* -- The frame --------------------------------------------------------------------- */

    /* The engine's frame counter, which is what a log line's `frame` stamp lines up with. */
    FoundryResult (*frame_index)(uint64_t *out);

    /* Wall-clock length of the previous frame. **Presentation only.** Simulation time is the
     * tick, never this: a mod that integrates motion against a wall clock has made its own
     * behaviour depend on how fast the machine is. */
    FoundryResult (*frame_delta_ns)(uint64_t *out);

    /* Total simulated time, which is an exact multiple of the tick and is therefore the same
     * number on every machine that ran the same ticks. */
    FoundryResult (*elapsed_ns)(uint64_t *out);

    /* The exact length of one simulation step. Nanoseconds rather than a rate in hertz,
     * because the engine's timestep is an exact rational and a rounded rate would not
     * reproduce it. */
    FoundryResult (*tick_delta_ns)(uint64_t *out);

    /* -- The profiler ------------------------------------------------------------------ */

    /* Opens a named timing span, so a mod's own work appears in the profiler beside the
     * engine's. Strictly nested, and every span a mod opens it must close. */
    FoundryResult (*scope_begin)(FoundryStr name);

    /* Closes the innermost span this mod opened. FOUNDRY_ERR_REFUSED when none is open,
     * rather than closing one the engine or the game opened. */
    FoundryResult (*scope_end)(void);

    /* -- Memory ------------------------------------------------------------------------ */

    /* Opens a named counter in the engine's memory report. The name is copied. */
    FoundryResult (*memory_counter_open)(FoundryMod self, FoundryStr name,
                                         FoundryMemoryCounter *out);

    /* Publishes a mod's own numbers into a counter it opened. */
    FoundryResult (*memory_counter_set)(FoundryMemoryCounter counter,
                                        const FoundryMemoryStats *stats);

    /* -- Content ----------------------------------------------------------------------- */

    /* Bumped whenever content changes under the program — a hot reload, a package added.
     * **The one signal a mod needs**: anything derived from content, including every record
     * handle and every borrowed string, is derived again when this moves. */
    FoundryResult (*content_generation)(uint64_t *out);

    /* The record a content id names, after every package has been merged and every override
     * applied. What a mod gets is the definition that *won*, which is the same one the game
     * sees — there is no privileged view. */
    FoundryResult (*content_find)(FoundryContentId id, FoundryRecord *out);

    /* Every record, in merge order. */
    FoundryResult (*content_next)(FoundryCursor *cursor, FoundryRecord *out);

    /* Every record of one schema, in merge order. How a mod finds "all the items" without
     * knowing what any package called them. */
    FoundryResult (*content_next_of_schema)(FoundrySchemaId schema, FoundryCursor *cursor,
                                            FoundryRecord *out);

    /* -- Reading a record -------------------------------------------------------------- */

    /*
     * A record is read by asking its schema what each field is and then calling the matching
     * reader. That is how a mod reads a record type it has never heard of — including one
     * another mod declared — and it is what the debug overlay's inspector already does.
     *
     * A field a record does not carry answers FOUNDRY_ERR_NOT_FOUND, which is different from
     * a field that is not in the schema at all (FOUNDRY_ERR_INVALID_ARGUMENT) and different
     * again from asking for it with the wrong reader (also INVALID_ARGUMENT). A record
     * written against an older version of its schema answers newer fields with their
     * declared defaults, which is what makes a schema able to grow.
     */

    /* A nested block has no identity of its own — that is what nested means — so `record_id`,
     * `record_name` and `record_package` answer FOUNDRY_ERR_NOT_FOUND for one. */
    FoundryResult (*record_id)(FoundryRecord record, FoundryContentId *out);
    FoundryResult (*record_name)(FoundryRecord record, FoundryStr *out);
    FoundryResult (*record_schema)(FoundryRecord record, FoundrySchemaId *out);
    FoundryResult (*record_package)(FoundryRecord record, FoundryPackage *out);

    FoundryResult (*record_field_count)(FoundryRecord record, uint32_t *out);
    FoundryResult (*record_field_index)(FoundryRecord record, FoundryStr name, uint32_t *out);
    FoundryResult (*record_field_name)(FoundryRecord record, uint32_t field, FoundryStr *out);
    FoundryResult (*record_field_type)(FoundryRecord record, uint32_t field,
                                       FoundryFieldType *out);
    /* Whether the record actually carries a value for the field, as opposed to the field
     * being absent. A missing optional field and a field set to its default are different
     * things, and collapsing them would make "this item drops nothing" and "this item's drop
     * was never specified" indistinguishable. */
    FoundryResult (*record_field_present)(FoundryRecord record, uint32_t field,
                                          FoundryBool *out);

    FoundryResult (*record_get_bool)(FoundryRecord record, uint32_t field, FoundryBool *out);
    /* Every signed integer field, widened. What the file stores is what the schema declared;
     * this is what covers all of them. */
    FoundryResult (*record_get_i64)(FoundryRecord record, uint32_t field, int64_t *out);
    FoundryResult (*record_get_u64)(FoundryRecord record, uint32_t field, uint64_t *out);
    FoundryResult (*record_get_f32)(FoundryRecord record, uint32_t field, float *out);
    /* Borrowed from the package's own bytes, and not NUL-terminated. */
    FoundryResult (*record_get_string)(FoundryRecord record, uint32_t field, FoundryStr *out);
    /* The second of the two calls in `_v1` that copy rather than borrow. Same rules as
     * `id_copy_string`: `needed` is always written, and too small is a refusal. */
    FoundryResult (*record_copy_string)(FoundryRecord record, uint32_t field, uint8_t *buffer,
                                        uint64_t capacity, uint64_t *needed);
    FoundryResult (*record_get_id)(FoundryRecord record, uint32_t field, FoundryContentId *out);

    /* An inline struct, as something that answers the same field calls one level down. This
     * composes to any depth and needs no path language invented for the boundary.
     *
     * The view it hands back is borrowed like everything else here, and it is borrowed from a
     * ring: it stays valid until enough further views have been opened to recycle its slot,
     * and a recycled one answers FOUNDRY_ERR_INVALID_HANDLE rather than reading whatever now
     * sits there. Reading a record never needs more than a few at once. */
    FoundryResult (*record_nested)(FoundryRecord record, uint32_t field, FoundryRecord *out);

    FoundryResult (*record_list_len)(FoundryRecord record, uint32_t field, uint32_t *out);
    FoundryResult (*record_list_get_i64)(FoundryRecord record, uint32_t field, uint32_t index,
                                         int64_t *out);
    FoundryResult (*record_list_get_f32)(FoundryRecord record, uint32_t field, uint32_t index,
                                         float *out);
    FoundryResult (*record_list_get_string)(FoundryRecord record, uint32_t field,
                                            uint32_t index, FoundryStr *out);
    FoundryResult (*record_list_get_id)(FoundryRecord record, uint32_t field, uint32_t index,
                                        FoundryContentId *out);
    FoundryResult (*record_list_nested)(FoundryRecord record, uint32_t field, uint32_t index,
                                        FoundryRecord *out);

    /* -- Packages ---------------------------------------------------------------------- */

    FoundryResult (*package_count)(uint32_t *out);
    /* Every loaded package, **in load order**, which is the order overrides were applied in
     * and therefore the only order worth walking them in. */
    FoundryResult (*package_next)(FoundryCursor *cursor, FoundryPackage *out);
    FoundryResult (*package_find)(FoundryContentId id, FoundryPackage *out);
    FoundryResult (*package_id)(FoundryPackage package, FoundryContentId *out);
    FoundryResult (*package_name)(FoundryPackage package, FoundryStr *out);
    FoundryResult (*package_version)(FoundryPackage package, uint32_t *out);
    /* Position in the load order. Zero is package zero — the engine's own content, loaded
     * through the same path a mod's is. */
    FoundryResult (*package_order)(FoundryPackage package, uint32_t *out);

    /* -- Schemas ----------------------------------------------------------------------- */

    FoundryResult (*schema_count)(uint32_t *out);
    FoundryResult (*schema_next)(FoundryCursor *cursor, FoundrySchema *out);
    FoundryResult (*schema_find)(FoundrySchemaId id, FoundrySchema *out);
    FoundryResult (*schema_id)(FoundrySchema schema, FoundrySchemaId *out);
    FoundryResult (*schema_version)(FoundrySchema schema, uint32_t *out);
    FoundryResult (*schema_field_count)(FoundrySchema schema, uint32_t *out);
    FoundryResult (*schema_field_name)(FoundrySchema schema, uint32_t field, FoundryStr *out);
    FoundryResult (*schema_field_type)(FoundrySchema schema, uint32_t field,
                                       FoundryFieldType *out);

    /* -- Assets ------------------------------------------------------------------------ */

    /* Loads an asset if it is not loaded, and adds a reference either way. **This is the one
     * reference count a mod owns**, and the one thing in `_v1` a mod must balance: an asset
     * acquired and never released stays in memory for the life of the process. */
    FoundryResult (*asset_acquire)(FoundryContentId id, FoundryAsset *out);
    FoundryResult (*asset_release)(FoundryAsset asset);
    /* Finds one already loaded, without acquiring it. */
    FoundryResult (*asset_find)(FoundryContentId id, FoundryAsset *out);
    FoundryResult (*asset_next)(FoundryCursor *cursor, FoundryAsset *out);
    FoundryResult (*asset_content_id)(FoundryAsset asset, FoundryContentId *out);
    FoundryResult (*asset_schema)(FoundryAsset asset, FoundrySchemaId *out);
    /* Zero means evictable, not freed — a real answer to "why is this still in memory". */
    FoundryResult (*asset_refcount)(FoundryAsset asset, uint32_t *out);

    /* -- Scene ------------------------------------------------------------------------- */

    /* Registers the in-memory half of a component whose schema the mod's content package
     * already declared. Registration is startup-only, like the engine's own component types. */
    FoundryResult (*world_register_component)(FoundryMod self,
                                              const FoundryComponentDesc *desc,
                                              FoundryComponentType *out);
    FoundryResult (*world_find_component_type)(FoundrySchemaId schema,
                                               FoundryComponentType *out);
    /* Registered types, in registration order. A changed registry invalidates the cursor. */
    FoundryResult (*world_component_type_next)(FoundryCursor *cursor,
                                                FoundryComponentType *out);
    FoundryResult (*world_component_type_schema)(FoundryComponentType type,
                                                  FoundrySchemaId *out);
    FoundryResult (*world_component_type_name)(FoundryComponentType type, FoundryStr *out);
    FoundryResult (*world_component_type_size)(FoundryComponentType type, uint32_t *out);
    FoundryResult (*world_component_type_alignment)(FoundryComponentType type, uint32_t *out);
    /* How many entities have one — the number a query over this type would visit, not a
     * count of registered types. */
    FoundryResult (*world_component_type_count)(FoundryComponentType type, uint32_t *out);
    /* Whether a save carries it, which is also whether `world_read_component` can show it.
     * False for a type registered through `world_register_component`: raw C storage has no
     * serialized form the engine could invent for it. */
    FoundryResult (*world_component_type_savable)(FoundryComponentType type,
                                                   FoundryBool *out);

    FoundryResult (*world_create_entity)(FoundryEntity *out);
    FoundryResult (*world_destroy_entity)(FoundryEntity entity);
    FoundryResult (*world_contains)(FoundryEntity entity, FoundryBool *out);
    FoundryResult (*world_entity_count)(uint32_t *out);
    /* Live entities, in slot-index order. A structural change invalidates the cursor. */
    FoundryResult (*world_next_entity)(FoundryCursor *cursor, FoundryEntity *out);

    /* `initial` is either NULL with zero size (construct or zero initialize), or exactly
     * the registered component size. Its bytes are copied before this call returns. */
    FoundryResult (*world_add_component)(FoundryEntity entity, FoundryComponentType type,
                                         const void *initial, uint32_t initial_size);
    FoundryResult (*world_remove_component)(FoundryEntity entity, FoundryComponentType type);
    FoundryResult (*world_has_component)(FoundryEntity entity, FoundryComponentType type,
                                         FoundryBool *out);

    FoundryResult (*world_register_system)(FoundryMod self, const FoundrySystemDesc *desc);
    /* Opens a query over one or more component types. The returned cursor names the query
     * until it ends, is recycled, or the world changes shape. A type the world does not
     * know is FOUNDRY_ERR_INVALID_HANDLE rather than a walk that quietly matches nothing.
     *
     * Iteration is driven by the FIRST named type, so name the most selective one first. */
    FoundryResult (*world_query_begin)(const FoundryComponentType *types, uint32_t count,
                                       FoundryCursor *out);
    FoundryResult (*world_query_next)(FoundryCursor *cursor, FoundryEntity *out);

    /* `entity_template` rather than `template`, which is a C++ keyword: this header has to
     * compile as C++ too, and a parameter name is documentation rather than ABI. */
    FoundryResult (*world_spawn)(FoundryContentId entity_template, FoundryEntity *out);
    FoundryResult (*world_spawn_scene)(FoundryContentId scene, uint32_t *out);
    /* Schema-described data for any savable component, read through the type's own
     * serializer rather than by casting its bytes — so it works for a type this build was
     * never compiled against. FOUNDRY_ERR_UNSUPPORTED for a type with no serializer, which
     * today means every type registered through `world_register_component`.
     *
     * The record is borrowed FOR THE CURRENT FRAME ONLY, and is the one borrow at this
     * boundary with that lifetime: it is serialized into the frame arena rather than read
     * out of a loaded package. Using it on a later frame is FOUNDRY_ERR_INVALID_HANDLE. */
    FoundryResult (*world_read_component)(FoundryEntity entity, FoundryComponentType type,
                                          FoundryRecord *out);
    /* The one raw-storage fast path: only the mod that registered `type` receives it, and
     * the pointer is invalid after the next structural world mutation. A marker type — one
     * registered with size zero — yields NULL and a size of zero, which is FOUNDRY_OK. */
    FoundryResult (*world_component_bytes)(FoundryMod self, FoundryEntity entity,
                                           FoundryComponentType type, void **out,
                                           uint32_t *size);

    /* -- Render2d --------------------------------------------------------------------- */

    FoundryResult (*render_texture_of_asset)(FoundryAsset asset, FoundryTexture *out);
    FoundryResult (*render_destroy_texture)(FoundryTexture texture);
    FoundryResult (*render_draw_sprite)(const FoundryRenderSprite *sprite);
    FoundryResult (*render_draw_text)(const FoundryRenderFont *font, FoundryStr text,
                                      const FoundryRenderTextOptions *options);
    FoundryResult (*render_add_view)(const FoundryRenderViewDesc *desc, FoundryView *out);
    FoundryResult (*render_select_view)(FoundryView view);
    FoundryResult (*render_camera_get)(FoundryRenderCamera *out);
    FoundryResult (*render_camera_set)(const FoundryRenderCamera *camera);
    FoundryResult (*render_world_to_screen)(FoundryRenderVec2 world, FoundryRenderVec2 *out);
    FoundryResult (*render_screen_to_world)(FoundryRenderVec2 screen, FoundryRenderVec2 *out);
    FoundryResult (*render_stats)(FoundryRenderStats *out);

    /* -- UI --------------------------------------------------------------------------- */

    FoundryResult (*ui_begin)(const FoundryUiRect *viewport);
    FoundryResult (*ui_end)(void);
    FoundryResult (*ui_push_id)(FoundryUiId id);
    FoundryResult (*ui_pop_id)(void);
    FoundryResult (*ui_begin_panel)(FoundryUiId id, const FoundryUiRect *bounds);
    FoundryResult (*ui_end_panel)(void);
    FoundryResult (*ui_begin_row)(FoundryUiId id, float height);
    FoundryResult (*ui_end_row)(void);
    FoundryResult (*ui_begin_scroll)(FoundryUiId id, const FoundryUiRect *bounds, float content);
    FoundryResult (*ui_end_scroll)(void);
    FoundryResult (*ui_label)(FoundryStr text);
    FoundryResult (*ui_button)(FoundryUiId id, FoundryStr text, FoundryBool *out);
    FoundryResult (*ui_checkbox)(FoundryUiId id, FoundryStr text, FoundryBool *checked,
                                 FoundryBool *changed);
    FoundryResult (*ui_slider)(FoundryUiId id, FoundryStr text, float *value, float min, float max,
                               FoundryBool *changed);
    FoundryResult (*ui_slider_int)(FoundryUiId id, FoundryStr text, int32_t *value, int32_t min,
                                   int32_t max, FoundryBool *changed);
    FoundryResult (*ui_separator)(void);
    FoundryResult (*ui_spacer)(float size);
    FoundryResult (*ui_collapsing_header)(FoundryUiId id, FoundryStr text, FoundryBool *open);
    FoundryResult (*ui_text_field)(FoundryUiId id, uint8_t *buffer, uint64_t capacity,
                                   uint64_t *length, FoundryBool *changed);
    FoundryResult (*ui_plot)(const float *samples, uint64_t count,
                             const FoundryUiPlotOptions *options);
    FoundryResult (*ui_style_get)(FoundryUiStyle *out);
    FoundryResult (*ui_style_set)(const FoundryUiStyle *style);
    FoundryResult (*ui_wants_keyboard)(FoundryBool *out);
    FoundryResult (*ui_wants_pointer)(FoundryBool *out);

    /* -- Audio ------------------------------------------------------------------------ */

    FoundryResult (*audio_play)(FoundryContentId id, float gain, float pan, float pitch,
                                FoundryBool looping, FoundryVoice *out);
    FoundryResult (*audio_stop)(FoundryVoice voice);
    FoundryResult (*audio_set_gain)(FoundryVoice voice, float gain);
    FoundryResult (*audio_set_pan)(FoundryVoice voice, float pan);
    FoundryResult (*audio_set_pitch)(FoundryVoice voice, float pitch);
    FoundryResult (*audio_set_master_gain)(float gain);

    /* -- Physics2d -------------------------------------------------------------------- */

    FoundryResult (*physics_create_body)(const FoundryPhysicsBodyDesc *desc, FoundryBody *out);
    FoundryResult (*physics_destroy_body)(FoundryBody body);
    FoundryResult (*physics_move_body)(FoundryBody body, FoundryPhysicsVec2 motion,
                                       FoundryPhysicsHit *hits, uint32_t capacity,
                                       FoundryPhysicsMoveResult *out);
    FoundryResult (*physics_query_point)(FoundryPhysicsVec2 point, uint32_t mask,
                                         FoundryPhysicsQueryHit *hits, uint32_t capacity,
                                         uint32_t *count, uint32_t *total);
    FoundryResult (*physics_query_aabb)(FoundryPhysicsVec2 min, FoundryPhysicsVec2 max,
                                        uint32_t mask, FoundryPhysicsQueryHit *hits,
                                        uint32_t capacity, uint32_t *count, uint32_t *total);
    FoundryResult (*physics_query_ray)(FoundryPhysicsVec2 from, FoundryPhysicsVec2 to,
                                       uint32_t mask, FoundryPhysicsHit *hits, uint32_t capacity,
                                       uint32_t *count, uint32_t *total);
    FoundryResult (*physics_body_contacts)(FoundryBody body, FoundryPhysicsQueryHit *hits,
                                           uint32_t capacity, uint32_t *count, uint32_t *total);
    /* Copies one `foundry:script` payload made by the host's exact built-in source
     * loader. `needed` and `revision` are required and are written for a valid asset
     * even when capacity is too small; that case returns FOUNDRY_ERR_LIMIT and copies
     * nothing. `(NULL, 0)` is the sizing probe. A successful copy has exactly `needed`
     * bytes and no terminator. Balance the asset reference with `asset_release`.
     *
     * A stale handle is FOUNDRY_ERR_INVALID_HANDLE. Another asset kind or loader is
     * FOUNDRY_ERR_UNSUPPORTED. An absent engine or source loader is
     * FOUNDRY_ERR_UNAVAILABLE. */
    FoundryResult (*script_source_copy)(FoundryAsset asset, uint8_t *buffer,
                                        uint64_t capacity, uint64_t *needed,
                                        uint64_t *revision);

    /* -- Mod management (v3) ---------------------------------------------------------- */

    /*
     * What a player has installed and chosen, answered when the host supplied its mod set.
     * A host that did not answers FOUNDRY_ERR_UNAVAILABLE to every call here.
     *
     * **Nothing here changes the running game.** A selection applies at the next start
     * (ADR-0040): this session keeps the packages it started with, which is what `loaded`
     * reports, while everything named `pending` describes the next start.
     *
     * Every walk's cursor is refused with FOUNDRY_ERR_INVALID_ARGUMENT after a successful
     * change, and every borrowed string lasts until one. Start the walk again.
     */

    /* Every copy of every package found, duplicates included: each folder the host searches,
     * in the host's order, and each folder's packages sorted by file name. */
    FoundryResult (*mods_installed_next)(FoundryCursor *cursor, FoundryModInfo *out);
    /* The player's list, in the player's order, which is the order `mods_move` edits. The
     * next start loads it in this order wherever dependencies allow. */
    FoundryResult (*mods_pending_next)(FoundryCursor *cursor, FoundryModPending *out);
    /* The dependencies of `package`, in its manifest's order. Asked of the copy the next start
     * would load, or of the first copy found when none would. FOUNDRY_ERR_NOT_FOUND when no
     * copy is installed. */
    FoundryResult (*mods_requirement_next)(FoundryContentId package, FoundryCursor *cursor,
                                           FoundryModRequirement *out);
    /* Every record `package` provides that another package in the pending order provides
     * too, sorted by the record's spelling. `package` won when it is `winner`. Nothing, not
     * an error, for a package that would not load. */
    FoundryResult (*mods_conflict_next)(FoundryContentId package, FoundryCursor *cursor,
                                        FoundryModConflict *out);
    /* Every package in the pending order that provides `record`, in load order; the last is
     * the winner. Nothing for a record no package provides. */
    FoundryResult (*mods_provider_next)(FoundryContentId record, FoundryCursor *cursor,
                                        FoundryModProvider *out);
    /* Every profile, by key, including ones whose files cannot be used. */
    FoundryResult (*mods_profile_next)(FoundryCursor *cursor, FoundryModProfile *out);
    FoundryResult (*mods_profile_active)(FoundryModProfileState *out);

    /*
     * Changes. **Each one answers FOUNDRY_ERR_REFUSED unless the host granted writes** when
     * it supplied the set. A host that shows its own mod screen grants them; one without a
     * screen has no reason to. The grant is the host's, made once, and not per mod.
     *
     * Consent to run a package's native code is not here and never will be: it is the
     * player's, given on the host's own screen, and no code can grant it to itself.
     */

    /* Enables a package at the end of the player's list, or removes it from the list. Either
     * is a no-op when already so. A required package is FOUNDRY_ERR_REFUSED, and enabling an
     * id that no installed package or profile has ever named is FOUNDRY_ERR_NOT_FOUND. */
    FoundryResult (*mods_set_enabled)(FoundryContentId id, FoundryBool enabled);
    /* Moves an enabled package to index `to` of the player's list, clamped to its end. Any
     * index is accepted: `pending_position` shows where dependencies let it land.
     * FOUNDRY_ERR_NOT_FOUND when the player has not enabled it. */
    FoundryResult (*mods_move)(FoundryContentId id, uint32_t to);
    /* Discards every pending change, the pending profile included. */
    FoundryResult (*mods_revert)(void);
    /* Writes the pending selection into the pending profile and makes it the one the next
     * start uses. FOUNDRY_ERR_UNAVAILABLE when the host keeps no profiles.
     * FOUNDRY_ERR_INTERNAL when the profile was written but the host could not record that
     * the next start should use it. */
    FoundryResult (*mods_apply)(void);
    /* Profiles. A name is 1 to 64 bytes of UTF-8 without control characters, or
     * FOUNDRY_ERR_INVALID_ARGUMENT. Create and copy write at once, under the smallest
     * unused key, select nothing, and answer FOUNDRY_ERR_LIMIT past 64 profiles. A copy of
     * the pending profile includes its unapplied changes. */
    FoundryResult (*mods_profile_create)(FoundryStr name, uint32_t *out);
    FoundryResult (*mods_profile_copy)(uint32_t source, FoundryStr name, uint32_t *out);
    /* Written at once. */
    FoundryResult (*mods_profile_rename)(uint32_t key, FoundryStr name);
    /* FOUNDRY_ERR_REFUSED for the saved or the pending profile, so the last one never goes. */
    FoundryResult (*mods_profile_delete)(uint32_t key);
    /* Makes `key` the pending profile and its list the pending list, dropping unapplied
     * changes. FOUNDRY_ERR_REFUSED for a profile whose file cannot be used. */
    FoundryResult (*mods_profile_select)(uint32_t key);

    /* -- Content themes and the game widget set (v3) ------------------------------------ */

    /*
     * A theme is content: a `foundry:ui_theme` record naming an atlas, a font, sizes,
     * colours, nine-slice patches and named icons. Any package may override it.
     *
     * Resolving one returns a handle the host owns, with the theme's textures held. There is
     * no release: the host keeps up to 16 at once and lets them all go when
     * `content_generation` moves, after which each handle is FOUNDRY_ERR_INVALID_HANDLE and
     * the theme stack is emptied. Resolve again then; the same id returns the same handle
     * until it does.
     *
     * FOUNDRY_ERR_NOT_FOUND for an id no package provides, and FOUNDRY_ERR_REFUSED for a
     * record of another schema or a theme whose fields fail validation, which the host's log
     * names. FOUNDRY_ERR_REFUSED inside a frame.
     */
    FoundryResult (*ui_theme_resolve)(FoundryContentId id, FoundryTheme *out);
    /* Makes a theme's style and skin the context's for the frames that follow, up to 8
     * deep; `ui_theme_pop` restores what was there. **Only between frames**: one frame is
     * drawn with one font and one atlas, so both answer FOUNDRY_ERR_REFUSED inside one. */
    FoundryResult (*ui_theme_push)(FoundryTheme theme);
    FoundryResult (*ui_theme_pop)(void);
    /* Everything described inside is drawn faded and takes no hover, press or focus, while
     * still keeping the pointer from reaching the game. Nests. `ui_end` closes any left
     * open and answers FOUNDRY_ERR_REFUSED. */
    FoundryResult (*ui_begin_disabled)(void);
    FoundryResult (*ui_end_disabled)(void);
    /* The part of the current region not yet used: `x` and `y` are where the next widget
     * goes. How a caller finds where the rows of a reorder list begin. */
    FoundryResult (*ui_region_remaining)(FoundryUiRect *out);
    /* A row of tabs. `*selected` is the tab drawn selected on the way in, below `count`, and
     * the one to draw next frame on the way out. At most 256. A tab's identity is `id` and
     * its index, never its label. */
    FoundryResult (*ui_tabs)(FoundryUiId id, const FoundryStr *labels, uint32_t count,
                             uint32_t *selected);
    /* A full-width row that knows whether it is selected. `*clicked` on a completed click. */
    FoundryResult (*ui_selectable)(FoundryUiId id, FoundryStr text, FoundryBool selected,
                                   FoundryBool *clicked);
    /* Reorder grips over `count` rows the caller has already described in a vertical
     * region, each one line high and separated by the style's spacing. `bounds` covers them
     * all, from where the first began. Dragging a grip draws an insertion line, may leave the
     * list, and completes a move on release. */
    FoundryResult (*ui_reorder_list)(FoundryUiId id, const FoundryUiRect *bounds,
                                     uint32_t count, FoundryUiReorderMove *out);
    /* A button that moves row `index` of `count` one way. It draws disabled, and never
     * completes a move, when that move is impossible. */
    FoundryResult (*ui_reorder_button)(FoundryUiId id, FoundryStr text, uint32_t index,
                                       uint32_t count, FoundryUiReorderDirection direction,
                                       FoundryUiReorderMove *out);
    /* The pushed theme's icon called `name`, drawn at `size`. `*found` is false for a name
     * the theme lacks, and the space is kept anyway, so an absent optional icon moves no
     * column after it. Both icon and image answer FOUNDRY_ERR_REFUSED in a frame with no
     * theme pushed around it: an atlas is only ever the pushed theme's. */
    FoundryResult (*ui_icon)(FoundryStr name, FoundryUiVec2 size, FoundryUiColor tint,
                             FoundryBool *found);
    /* A region of the pushed theme's atlas, drawn at `size`. */
    FoundryResult (*ui_image)(const FoundryUiImageSource *source, FoundryUiVec2 size,
                              FoundryUiColor tint);

    /* -- Authoring: workspaces (v4, ADR-0042) ------------------------------------------ */

    /* The workspaces this host granted, in a stable order. Nothing here opens one: a
     * workspace is a directory the application decided to grant, and a client that could
     * name a path would be a client with a private path into the filesystem. */
    FoundryResult (*author_workspace_next)(FoundryCursor *cursor, FoundryWorkspace *out);
    FoundryResult (*author_workspace_info)(FoundryWorkspace workspace,
                                           FoundryAuthorWorkspaceInfo *out);
    FoundryResult (*author_workspace_revision)(FoundryWorkspace workspace, uint64_t *out);
    /* The bounds this workspace was configured with, so a FOUNDRY_ERR_LIMIT can be
     * explained rather than guessed at. */
    FoundryResult (*author_workspace_limits)(FoundryWorkspace workspace,
                                             FoundryAuthorLimits *out);

    /* -- Authoring: documents ---------------------------------------------------------- */

    FoundryResult (*author_document_next)(FoundryWorkspace workspace, FoundryCursor *cursor,
                                          FoundryDocument *out);
    FoundryResult (*author_document_info)(FoundryDocument document,
                                          FoundryAuthorDocumentInfo *out);
    /* A new `.fdt` file, named relative to the package root, in a directory that already
     * exists. It lives in memory until a save publishes it. */
    FoundryResult (*author_document_create)(FoundryWorkspace workspace,
                                            uint64_t expected_revision, FoundryStr path,
                                            FoundryDocument *out);
    /* Adopt the bytes on disk. Refused while the draft is dirty: discard first, which is a
     * separate deliberate action. Both answer FOUNDRY_OK with the unchanged revision when
     * there was nothing to do. */
    FoundryResult (*author_document_refresh)(FoundryDocument document,
                                             uint64_t expected_revision, uint64_t *revision);
    /* Restore the last saved baseline and clear the history, as one revisioned action. */
    FoundryResult (*author_document_discard)(FoundryDocument document,
                                             uint64_t expected_revision, uint64_t *revision);
    FoundryResult (*author_document_copy_source)(FoundryDocument document, uint8_t *buffer,
                                                 uint64_t capacity, uint64_t *needed);

    /* -- Authoring: the schema tree ---------------------------------------------------- */

    /* Every schema an author may write in this package, by the spelling that goes in the
     * file: the engine's own, every dependency's, and every one this package declares. */
    FoundryResult (*author_schema_next)(FoundryWorkspace workspace, FoundryCursor *cursor,
                                        FoundrySchemaNode *out);
    FoundryResult (*author_schema_find)(FoundryWorkspace workspace, FoundryStr name,
                                        FoundrySchemaNode *out);
    FoundryResult (*author_schema_node_info)(FoundrySchemaNode node,
                                             FoundryAuthorSchemaNodeInfo *out);
    /* One field of a schema or of a nested block, or — for a list — its element type,
     * which is its one child. */
    FoundryResult (*author_schema_node_child)(FoundrySchemaNode node, uint32_t index,
                                              FoundrySchemaNode *out);
    /* The declared default as a traversable value, or FOUNDRY_ERR_NOT_FOUND. */
    FoundryResult (*author_schema_node_default)(FoundrySchemaNode node,
                                                FoundrySourceNode *out);

    /* -- Authoring: the source, dependency and preview trees --------------------------- */

    /* The record definitions written in this document. An imported record belongs to the
     * file it was written in and is walked there. */
    FoundryResult (*author_record_next)(FoundryDocument document, FoundryCursor *cursor,
                                        FoundrySourceNode *out);
    FoundryResult (*author_dependency_next)(FoundryWorkspace workspace, FoundryCursor *cursor,
                                            FoundryAuthorPackageInfo *out);
    FoundryResult (*author_dependency_record_next)(FoundryWorkspace workspace,
                                                   uint32_t package, FoundryCursor *cursor,
                                                   FoundrySourceNode *out);
    /* The records the last preview activation published, read through the same node calls
     * as a draft. FOUNDRY_ERR_UNAVAILABLE without a preview grant, FOUNDRY_ERR_NOT_FOUND
     * before anything has been activated. */
    FoundryResult (*author_preview_record_next)(FoundryWorkspace workspace,
                                                FoundryCursor *cursor,
                                                FoundrySourceNode *out);
    FoundryResult (*author_node_info)(FoundrySourceNode node, FoundryAuthorNodeInfo *out);
    FoundryResult (*author_node_child)(FoundrySourceNode node, uint32_t index,
                                       FoundrySourceNode *out);
    FoundryResult (*author_node_field)(FoundrySourceNode node, FoundryStr name,
                                       FoundrySourceNode *out);
    /* The exact value, as text plus its declared type. FOUNDRY_ERR_UNSUPPORTED for a
     * container, which `author_node_info` already describes. */
    FoundryResult (*author_node_scalar)(FoundrySourceNode node, FoundryAuthorValue *out);
    /* The same text, into the caller's buffer: what to use rather than keeping a borrow. */
    FoundryResult (*author_node_copy_text)(FoundrySourceNode node, uint8_t *buffer,
                                           uint64_t capacity, uint64_t *needed);

    /* -- Authoring: commands ----------------------------------------------------------- */

    /*
     * Every command carries the revision the caller believes it is editing, and a stale one
     * is FOUNDRY_ERR_REFUSED with nothing changed. Each is atomic in memory: a failure
     * leaves the old bytes, the old revision and the whole history intact.
     *
     * Each also invalidates **every** outstanding node handle, including ones it did not
     * touch, because a node is a position in a parse and the command replaced the parse.
     */
    FoundryResult (*author_record_create)(FoundryDocument document, uint64_t expected_revision,
                                          FoundryStr schema, FoundryStr id,
                                          FoundryAuthorEdit *out);
    FoundryResult (*author_record_duplicate)(FoundrySourceNode record,
                                             FoundryDocument destination,
                                             uint64_t expected_revision, FoundryStr id,
                                             FoundryAuthorEdit *out);
    /* A whole-record override of a read-only dependency definition, copied exactly. A
     * future upstream field is not merged into it later; the client says so. */
    FoundryResult (*author_record_override)(FoundrySourceNode dependency_record,
                                            FoundryDocument destination,
                                            uint64_t expected_revision,
                                            FoundryAuthorEdit *out);
    FoundryResult (*author_record_delete)(FoundrySourceNode record, uint64_t expected_revision,
                                          FoundryAuthorEdit *out);
    FoundryResult (*author_value_set)(FoundrySourceNode node, uint64_t expected_revision,
                                      const FoundryAuthorValue *value, FoundryAuthorEdit *out);
    FoundryResult (*author_value_unset)(FoundrySourceNode node, uint64_t expected_revision,
                                        FoundryAuthorEdit *out);
    FoundryResult (*author_list_insert)(FoundrySourceNode list, uint64_t expected_revision,
                                        uint32_t index, const FoundryAuthorValue *value,
                                        FoundryAuthorEdit *out);
    FoundryResult (*author_list_remove)(FoundrySourceNode list, uint64_t expected_revision,
                                        uint32_t index, FoundryAuthorEdit *out);
    FoundryResult (*author_list_move)(FoundrySourceNode list, uint64_t expected_revision,
                                      uint32_t from, uint32_t to, FoundryAuthorEdit *out);
    FoundryResult (*author_undo)(FoundryWorkspace workspace, uint64_t expected_revision,
                                 FoundryAuthorEdit *out);
    FoundryResult (*author_redo)(FoundryWorkspace workspace, uint64_t expected_revision,
                                 FoundryAuthorEdit *out);

    /* -- Authoring: persistence -------------------------------------------------------- */

    /* One file, published atomically. `durable` and `outcome` are separate answers: a
     * publication that succeeded with weaker crash durability is not a failure. */
    FoundryResult (*author_save_document)(FoundryDocument document, uint64_t expected_revision,
                                          FoundryAuthorSaveResult *out);
    /* Every dirty file, in stable relative-name order, stopping at the first failure. */
    FoundryResult (*author_save_all)(FoundryWorkspace workspace, uint64_t expected_revision,
                                     FoundryAuthorSaveAll *out);
    /* What the last save-all did, file by file. */
    FoundryResult (*author_save_entry_next)(FoundryWorkspace workspace, FoundryCursor *cursor,
                                            FoundryAuthorSaveEntry *out);

    /* -- Authoring: diagnostics -------------------------------------------------------- */

    /* Compile the current drafts without keeping anything. The diagnostics are the answer;
     * the result code says only whether the attempt could be made. */
    FoundryResult (*author_validate)(FoundryWorkspace workspace, uint64_t expected_revision);
    /* The last operation's diagnostic snapshot, readable until the next operation replaces
     * it. Nothing here requires scraping a log. */
    FoundryResult (*author_diagnostic_next)(FoundryWorkspace workspace, FoundryCursor *cursor,
                                            FoundryAuthorDiagnostic *out);

    /* -- Authoring: products ----------------------------------------------------------- */

    /* Compile the **saved** bytes into a private candidate. Refused while any document is
     * dirty or has changed on disk. A successful build is kept until it is released. */
    FoundryResult (*author_build)(FoundryWorkspace workspace, uint64_t expected_revision,
                                  FoundryBuild *out);
    FoundryResult (*author_build_info)(FoundryBuild build, FoundryAuthorBuildInfo *out);
    /* Refused while a preview is holding this build: releasing deletes the files the
     * loaded content is reading. */
    FoundryResult (*author_build_release)(FoundryBuild build);
    FoundryResult (*author_export_next)(FoundryWorkspace workspace, FoundryCursor *cursor,
                                        FoundryAuthorExportInfo *out);
    /* Write a build to one of the destinations the host configured, by its number. Files
     * are replaced one at a time and `*written` says how many were, so a partial
     * publication is reported rather than implied. */
    FoundryResult (*author_build_export)(FoundryBuild build, uint32_t destination,
                                         uint32_t *written);
    /* Ask the host to make this build the loaded content. FOUNDRY_ERR_UNAVAILABLE where the
     * host granted no preview; FOUNDRY_ERR_REFUSED when it declined, in which case whatever
     * was loaded before still is. */
    FoundryResult (*author_preview_activate)(FoundryBuild build);
    FoundryResult (*author_preview_info)(FoundryWorkspace workspace,
                                         FoundryAuthorPreviewInfo *out);

    /* -- Networking: grants (v5) ------------------------------------------------------- */

    /*
     * Every call answers FOUNDRY_ERR_UNAVAILABLE where the host supplied no network service,
     * and FOUNDRY_ERR_REFUSED for a grant the host did not publish, or any handle into a
     * session on one. Pumping is the host's: nothing here waits or does network work.
     */

    /* The grants this host published, in the order it gave them. */
    FoundryResult (*net_grant_next)(FoundryCursor *cursor, FoundryNetGrantInfo *out);

    /* -- Networking: sessions ---------------------------------------------------------- */

    /* A session by grant, at most one per grant. FOUNDRY_ERR_NOT_FOUND for a grant the
     * service does not hold. */
    FoundryResult (*net_session_create)(FoundryContentId grant, FoundryNetSession *out);
    /* Ends it now: its listener, every peer and every event still queued for it. */
    FoundryResult (*net_session_close)(FoundryNetSession session);
    FoundryResult (*net_session_info)(FoundryNetSession session, FoundryNetSessionInfo *out);

    /* -- Networking: channels ---------------------------------------------------------- */

    /* While the session is configuring. Unique, bounded, and at most one latest-state
     * channel, which must run server to client. */
    FoundryResult (*net_channel_register)(FoundryNetSession session,
                                          const FoundryNetChannelDesc *desc);
    /* In registration order while configuring; in id order once frozen. */
    FoundryResult (*net_channel_next)(FoundryNetSession session, FoundryCursor *cursor,
                                      FoundryNetChannelDesc *out);

    /* -- Networking: starting ---------------------------------------------------------- */

    /* A server session listens at its grant's endpoint, freezing its channels. */
    FoundryResult (*net_session_listen)(FoundryNetSession session);
    /* A client session connects to its grant's server. It may connect again once its last
     * connection has ended, as a fresh participant. */
    FoundryResult (*net_session_connect)(FoundryNetSession session, FoundryNetPeer *out);

    /* -- Networking: peers ------------------------------------------------------------- */

    /* A session's peers in slot order. A connection added or removed during the walk makes
     * the cursor FOUNDRY_ERR_INVALID_ARGUMENT; begin again. */
    FoundryResult (*net_peer_next)(FoundryNetSession session, FoundryCursor *cursor,
                                   FoundryNetPeer *out);
    FoundryResult (*net_peer_info)(FoundryNetPeer peer, FoundryNetPeerInfo *out);
    /* `reason` is a FOUNDRY_NET_DISCONNECT_ value, told to the peer if it can still be. */
    FoundryResult (*net_peer_disconnect)(FoundryNetPeer peer, int32_t reason);

    /* -- Networking: events and statistics --------------------------------------------- */

    /* The oldest event of a published session; FOUNDRY_END when there is none. Every
     * connection's events were reserved when it could first produce them, so none is
     * dropped — and a consumer that stops reading them stops new peers being admitted. */
    FoundryResult (*net_event_next)(FoundryNetEvent *out);
    FoundryResult (*net_stats)(FoundryNetStats *out);

    /* -- Networking: initial state ----------------------------------------------------- */

    /* A server sends a synchronizing peer its one complete baseline, stamped with the tick
     * it describes, on the session's latest-state channel. Never replaced. */
    FoundryResult (*net_baseline_send)(FoundryNetPeer peer, uint64_t tick, const void *bytes,
                                       uint32_t size);
    /* A client acknowledges the baseline it took and applied, by the sequence and tick its
     * delivery named. Only this activates the peer. */
    FoundryResult (*net_baseline_acknowledge)(FoundryNetPeer peer, uint64_t sequence,
                                              uint64_t tick);

    /* -- Networking: sending ----------------------------------------------------------- */

    /* A server publishes a peer's newest complete state, copied. It replaces one not yet
     * sent, waits behind the baseline until activation, and may not go back in ticks. */
    FoundryResult (*net_state_publish)(FoundryNetPeer peer, uint64_t tick, const void *bytes,
                                       uint32_t size);
    /* A reliable message to an active peer, copied: from a client, a command. `*number`
     * counts from 1 on this connection. FOUNDRY_ERR_LIMIT when the queue is full; an
     * accepted message is never dropped, and is not proof the other side applied it. */
    FoundryResult (*net_command_send)(FoundryNetPeer peer, FoundryContentId channel,
                                      const void *bytes, uint32_t size, uint64_t *number);

    /* -- Networking: receiving --------------------------------------------------------- */

    /* What a client would take next, or FOUNDRY_END. FOUNDRY_ERR_REFUSED on a server,
     * whose commands arrive only as admitted batches. */
    FoundryResult (*net_delivery_next)(FoundryNetPeer peer, FoundryNetDelivery *out);
    /* Takes it, copying its payload. `*needed` is always set; a short buffer is
     * FOUNDRY_ERR_LIMIT and takes nothing. */
    FoundryResult (*net_delivery_take)(FoundryNetPeer peer, uint8_t *buffer, uint64_t capacity,
                                       uint64_t *needed, FoundryNetDelivery *out);

    /* -- Networking: admission --------------------------------------------------------- */

    /* Freezes a server session's commands for `tick`, which strictly increases, replacing
     * the previous batch: at most the per-peer budget from each active peer, ordered by
     * participant and then number. What is left waits for a later tick. */
    FoundryResult (*net_batch_admit)(FoundryNetSession session, uint64_t tick, uint32_t *count);
    FoundryResult (*net_batch_command)(FoundryNetSession session, uint32_t index,
                                       FoundryNetCommand *out);
    FoundryResult (*net_batch_copy)(FoundryNetSession session, uint32_t index, uint8_t *buffer,
                                    uint64_t capacity, uint64_t *needed);

    FoundryResult (*render3d_instance_create)(FoundryMod self, FoundryContentId model, const FoundryMat4 * world, FoundryInstance * out);
    FoundryResult (*render3d_instance_destroy)(FoundryInstance instance);
    FoundryResult (*render3d_instance_set_world)(FoundryInstance instance, const FoundryMat4 * world);
    FoundryResult (*render3d_instance_set_material)(FoundryInstance instance, uint32_t slot, FoundryContentId material);
    FoundryResult (*render3d_instance_set_visible)(FoundryInstance instance, FoundryBool visible);
    FoundryResult (*render3d_light_create)(FoundryMod self, const FoundryLight3D * light, FoundryLight * out);
    FoundryResult (*render3d_light_set)(FoundryLight light, const FoundryLight3D * value);
    FoundryResult (*render3d_light_destroy)(FoundryLight light);
    FoundryResult (*render3d_camera_get)(FoundryCamera3D * out);
    FoundryResult (*world_transform_get)(FoundryEntity entity, FoundryTransform * out);
    FoundryResult (*world_transform_set)(FoundryEntity entity, const FoundryTransform * value);
    FoundryResult (*world_parent_get)(FoundryEntity entity, FoundryEntity * out);
    FoundryResult (*world_parent_set)(FoundryEntity entity, FoundryEntity parent, int32_t mode);
    FoundryResult (*world_world_transform)(FoundryEntity entity, FoundryMat4 * out);
    FoundryResult (*physics3d_raycast)(FoundryVec3 origin, FoundryVec3 direction, float max_distance, const FoundryFilter3D * filter, FoundryRayHit3D * out, FoundryBool * hit);
    FoundryResult (*physics3d_shape_cast)(const FoundryShape3D * shape, const FoundryPose3D * pose, FoundryVec3 displacement, const FoundryFilter3D * filter, FoundryHit3D * out, FoundryBool * hit);
    FoundryResult (*physics3d_overlap)(const FoundryShape3D * shape, const FoundryPose3D * pose, const FoundryFilter3D * filter, FoundryOverlap3D * out, uint32_t capacity, uint32_t * count, uint32_t * total);
    FoundryResult (*physics3d_body_create)(FoundryMod self, const FoundryBody3DDesc * desc, FoundryBody3D * out);
    FoundryResult (*physics3d_body_destroy)(FoundryBody3D body);
    FoundryResult (*physics3d_body_set_pose)(FoundryBody3D body, const FoundryPose3D * pose);
    FoundryResult (*physics3d_body_set_filter)(FoundryBody3D body, uint32_t layer, uint32_t mask);
    FoundryResult (*physics3d_body_get)(FoundryBody3D body, FoundryBody3DDesc * out);
    FoundryResult (*physics3d_character_create)(FoundryMod self, const FoundryCharacterConfig * config, FoundryVec3 feet, uint64_t user, FoundryCharacter * out);
    FoundryResult (*physics3d_character_destroy)(FoundryCharacter character);
    FoundryResult (*physics3d_character_move)(FoundryCharacter character, FoundryVec3 displacement, FoundryCharacterMove * out);
    FoundryResult (*physics3d_character_set_feet)(FoundryCharacter character, FoundryVec3 feet);
    FoundryResult (*physics3d_character_feet)(FoundryCharacter character, FoundryVec3 * out);
    FoundryResult (*physics3d_character_body)(FoundryCharacter character, FoundryBody3D * out);

    /* -- Authoring: background jobs (v7) ------------------------------------------------ */

    /* Start a validate or build (FoundryAuthorJobKind). Refuses exactly what author_validate
     * and author_build refuse, and FOUNDRY_ERR_REFUSED while this workspace has a job. */
    FoundryResult (*author_job_start)(FoundryWorkspace workspace, uint32_t kind,
                                      uint64_t expected_revision, FoundryAuthorJob *out);
    /* Pending until the compile returns; then the result, the same at every later poll. */
    FoundryResult (*author_job_poll)(FoundryAuthorJob job, FoundryAuthorJobStatus *out);
    /* Forget a finished job, or cancel a pending one: its handle stops resolving at once,
     * and a cancelled build's candidate is removed once its compile has returned. A
     * succeeded build is not released by this. */
    FoundryResult (*author_job_release)(FoundryAuthorJob job);

    /* -- Input (v8) ------------------------------------------------------------------- */

    /* Every call here answers the step's tick view inside a system's callback and the frame's
     * view anywhere else (ADR-0090). Each is read-only, and each answers
     * FOUNDRY_ERR_UNAVAILABLE on a host that supplied no input. */

    /* Keys held, pressed and released as bit sets by FoundryKey number, the modifiers and
     * whether the window has focus. */
    FoundryResult (*input_keyboard)(FoundryKeyboardState *out);
    /* A key's number from its stable name ("left_shift"); FOUNDRY_ERR_NOT_FOUND for a name
     * this build does not know. */
    FoundryResult (*input_key_from_name)(FoundryStr name, uint32_t *out);
    /* A key's stable name, in static storage. FOUNDRY_ERR_INVALID_ARGUMENT for a number past
     * the last key. */
    FoundryResult (*input_key_name)(uint32_t key, FoundryStr *out);
    /* What the player's layout prints on the key in that position: "A" for FOUNDRY_KEY_Q on
     * AZERTY. Presentation only; bind by number or name. Empty for FOUNDRY_KEY_UNKNOWN.
     * Borrowed until the next input_key_label. */
    FoundryResult (*input_key_label)(uint32_t key, FoundryStr *out);
    /* Positions, motion in its unit, the wheel, buttons and whether the pointer is captured. */
    FoundryResult (*input_mouse)(FoundryMouseState *out);
    /* How many gamepad slots there are: 4 today. Asked, never assumed. */
    FoundryResult (*input_gamepad_slots)(uint32_t *out);
    /* One slot. FOUNDRY_ERR_INVALID_ARGUMENT for a slot past the count. An empty slot answers
     * FOUNDRY_OK with `connected` 0. */
    FoundryResult (*input_gamepad)(uint32_t slot, FoundryGamepadState *out);
    /* An action's state by content id; FOUNDRY_ERR_NOT_FOUND for one the content does not
     * declare. An action in no enabled context reads as rest. */
    FoundryResult (*input_action)(FoundryContentId action, FoundryActionState *out);
    /* How many effective bindings an action has: the player's, where they rebound it. */
    FoundryResult (*input_action_binding_count)(FoundryContentId action, uint32_t *out);
    /* One effective binding. FOUNDRY_ERR_INVALID_ARGUMENT for an index past the count. Its
     * source name is borrowed until the next input_action_binding. */
    FoundryResult (*input_action_binding)(FoundryContentId action, uint32_t index,
                                          FoundryBinding *out);
    /* Whether a context is enabled; FOUNDRY_ERR_NOT_FOUND for one the content does not
     * declare. Which are enabled is the game's choice. */
    FoundryResult (*input_context_enabled)(FoundryContentId context, FoundryBool *out);
} FoundryApi_v8;

/* == Saves (v9) ========================================================================= */

/*
 * A native mod's components, saved through the layout of its struct; any savable component
 * read field by field; each package's own storage; and how a save's packages differ from
 * the ones loaded now (saves.md §5, §7, §8, §10; ADR-0102 to ADR-0104).
 *
 * Writing or reading a save file is not here. That is the host's act, under its own
 * user-data root and policy: a mod learns a load happened through its storage and its
 * components, never by being handed the file.
 */

/* 24 bytes. Where one field of a schema sits in a mod's struct: `offsetof`. */
typedef struct FoundryFieldLayout {
    FoundryStr name;
    uint32_t offset;
    uint32_t reserved;
} FoundryFieldLayout;

/*
 * A converter from one older version of the schema straight to today's struct. `old` is a
 * record over the block as the save holds it, read with the record_* calls for the length
 * of the call (its field count and types are that version's); `old_version` says which;
 * `out` is the struct, constructed. Pure: no other call but record_*. Anything but
 * FOUNDRY_OK declines, and the type, or the storage, is then not loaded from that save. What
 * it writes is checked as any value a save writes: a BOOL byte past 1 or a NaN declines.
 */
typedef FoundryResult (*FoundryConvertFn)(void *ctx, FoundryRecord old, uint32_t old_version, void *out);

/* 24 bytes. */
typedef struct FoundryConverter {
    uint32_t from_version;
    uint32_t reserved;
    void *ctx;
    FoundryConvertFn convert;
} FoundryConverter;

typedef enum FoundryPackageList {
    /* In the save, not loaded now. Their components were skipped; their storage is kept. */
    FOUNDRY_PACKAGES_MISSING = 0,
    /* Loaded now, not in the save. */
    FOUNDRY_PACKAGES_ADDED = 1,
    /* In both, at another version. */
    FOUNDRY_PACKAGES_CHANGED = 2,
    /* Not loaded when the save was written, only carrying their storage, and still absent. */
    FOUNDRY_PACKAGES_CARRIED = 3
} FoundryPackageList;

/* 24 bytes. */
typedef struct FoundryPackageReport {
    /* 0 when the save did not say which packages it was written under (an older save); the
     * counts are then 0 and mean nothing. */
    FoundryBool known;
    /* The packages in both appear in another order. Load order decides overrides, so a
     * reorder can change content even when the set is the same. */
    FoundryBool reordered;
    uint8_t reserved0[2];
    uint32_t missing;
    uint32_t added;
    uint32_t changed;
    uint32_t carried;
    uint32_t reserved;
} FoundryPackageReport;

/* 48 bytes. Only what a manifest publishes: never a path. */
typedef struct FoundryPackageEntry {
    FoundryContentId id;
    /* The id's spelling, "namespace:name". */
    FoundryStr name;
    /* As loaded now; for a missing or carried package, as the save had it. */
    uint32_t version;
    /* The save's version for a changed package; otherwise equal to `version`. */
    uint32_t saved_version;
    /* For a missing package: component types and components skipped under its namespace. */
    uint32_t types;
    uint32_t components;
    FoundryBool native;
    uint8_t reserved[7];
} FoundryPackageEntry;

/* v8 unchanged followed by 15 calls; version=9, size=sizeof(FoundryApi_v9). */
typedef struct FoundryApi_v9 {
    /* Always 9, and `sizeof(FoundryApi_v9)` as the host built it. Both are redundant with
     * `get_api`, and both are here for the case the query cannot reach: a crash dump on a
     * player's machine, where the one thing worth knowing is whether the mod was built
     * against this header. Eight bytes, and every other answer involves asking the player to
     * reproduce something. */
    uint32_t version;
    uint32_t size;

    /* -- Results and logging ----------------------------------------------------------- */

    /* The name of a result code — "FOUNDRY_ERR_NOT_FOUND" — so a mod can log legibly without
     * shipping its own copy of the table and letting it go stale. Empty for a code this host
     * has never issued, which is the honest answer rather than an invented one. Always
     * available: it needs no subsystem. */
    FoundryStr (*result_name)(FoundryResult result);

    /* Writes one line to the engine's log, tagged with the mod's own scope. Available on a
     * host with no subsystems at all, deliberately: a mod refusing itself has to be able to
     * say why. */
    FoundryResult (*log_write)(FoundryMod self, FoundryLogLevel level, FoundryStr message);

    /* Walks the in-memory log ring, oldest first, from a cursor starting at
     * FOUNDRY_CURSOR_BEGIN. Returns FOUNDRY_END when there is nothing more. */
    FoundryResult (*log_next)(FoundryCursor *cursor, FoundryLogRecord *out);

    /* -- Content identity -------------------------------------------------------------- */

    /* Hashes a `namespace:name` string, validating its shape first — the same validation the
     * content compiler applies, so a string this refuses would never have compiled either.
     * `foundry_content_id` in this header hashes without validating; this is the checked
     * form, and needs no subsystem. */
    FoundryResult (*id_from_string)(FoundryStr text, FoundryContentId *out);

    /* The spelling of an id, borrowed from the package that supplied it. FOUNDRY_ERR_NOT_FOUND
     * when nothing loaded carries that id: a hash cannot be reversed, so an id nobody spells
     * has no name to give. */
    FoundryResult (*id_to_string)(FoundryContentId id, FoundryStr *out);

    /* The same spelling, copied into the caller's buffer, for a mod that needs the bytes past
     * the call. Writes `*needed` with the length whether or not it fitted and returns
     * FOUNDRY_ERR_LIMIT rather than truncating — silent truncation of a name is how a mod
     * ships with a bug nobody can see. `buffer` may be NULL when `capacity` is 0, which is
     * how a caller asks for the length alone. */
    FoundryResult (*id_copy_string)(FoundryContentId id, uint8_t *buffer, uint64_t capacity,
                                    uint64_t *needed);

    /* -- The frame --------------------------------------------------------------------- */

    /* The engine's frame counter, which is what a log line's `frame` stamp lines up with. */
    FoundryResult (*frame_index)(uint64_t *out);

    /* Wall-clock length of the previous frame. **Presentation only.** Simulation time is the
     * tick, never this: a mod that integrates motion against a wall clock has made its own
     * behaviour depend on how fast the machine is. */
    FoundryResult (*frame_delta_ns)(uint64_t *out);

    /* Total simulated time, which is an exact multiple of the tick and is therefore the same
     * number on every machine that ran the same ticks. */
    FoundryResult (*elapsed_ns)(uint64_t *out);

    /* The exact length of one simulation step. Nanoseconds rather than a rate in hertz,
     * because the engine's timestep is an exact rational and a rounded rate would not
     * reproduce it. */
    FoundryResult (*tick_delta_ns)(uint64_t *out);

    /* -- The profiler ------------------------------------------------------------------ */

    /* Opens a named timing span, so a mod's own work appears in the profiler beside the
     * engine's. Strictly nested, and every span a mod opens it must close. */
    FoundryResult (*scope_begin)(FoundryStr name);

    /* Closes the innermost span this mod opened. FOUNDRY_ERR_REFUSED when none is open,
     * rather than closing one the engine or the game opened. */
    FoundryResult (*scope_end)(void);

    /* -- Memory ------------------------------------------------------------------------ */

    /* Opens a named counter in the engine's memory report. The name is copied. */
    FoundryResult (*memory_counter_open)(FoundryMod self, FoundryStr name,
                                         FoundryMemoryCounter *out);

    /* Publishes a mod's own numbers into a counter it opened. */
    FoundryResult (*memory_counter_set)(FoundryMemoryCounter counter,
                                        const FoundryMemoryStats *stats);

    /* -- Content ----------------------------------------------------------------------- */

    /* Bumped whenever content changes under the program — a hot reload, a package added.
     * **The one signal a mod needs**: anything derived from content, including every record
     * handle and every borrowed string, is derived again when this moves. */
    FoundryResult (*content_generation)(uint64_t *out);

    /* The record a content id names, after every package has been merged and every override
     * applied. What a mod gets is the definition that *won*, which is the same one the game
     * sees — there is no privileged view. */
    FoundryResult (*content_find)(FoundryContentId id, FoundryRecord *out);

    /* Every record, in merge order. */
    FoundryResult (*content_next)(FoundryCursor *cursor, FoundryRecord *out);

    /* Every record of one schema, in merge order. How a mod finds "all the items" without
     * knowing what any package called them. */
    FoundryResult (*content_next_of_schema)(FoundrySchemaId schema, FoundryCursor *cursor,
                                            FoundryRecord *out);

    /* -- Reading a record -------------------------------------------------------------- */

    /*
     * A record is read by asking its schema what each field is and then calling the matching
     * reader. That is how a mod reads a record type it has never heard of — including one
     * another mod declared — and it is what the debug overlay's inspector already does.
     *
     * A field a record does not carry answers FOUNDRY_ERR_NOT_FOUND, which is different from
     * a field that is not in the schema at all (FOUNDRY_ERR_INVALID_ARGUMENT) and different
     * again from asking for it with the wrong reader (also INVALID_ARGUMENT). A record
     * written against an older version of its schema answers newer fields with their
     * declared defaults, which is what makes a schema able to grow.
     */

    /* A nested block has no identity of its own — that is what nested means — so `record_id`,
     * `record_name` and `record_package` answer FOUNDRY_ERR_NOT_FOUND for one. */
    FoundryResult (*record_id)(FoundryRecord record, FoundryContentId *out);
    FoundryResult (*record_name)(FoundryRecord record, FoundryStr *out);
    FoundryResult (*record_schema)(FoundryRecord record, FoundrySchemaId *out);
    FoundryResult (*record_package)(FoundryRecord record, FoundryPackage *out);

    FoundryResult (*record_field_count)(FoundryRecord record, uint32_t *out);
    FoundryResult (*record_field_index)(FoundryRecord record, FoundryStr name, uint32_t *out);
    FoundryResult (*record_field_name)(FoundryRecord record, uint32_t field, FoundryStr *out);
    FoundryResult (*record_field_type)(FoundryRecord record, uint32_t field,
                                       FoundryFieldType *out);
    /* Whether the record actually carries a value for the field, as opposed to the field
     * being absent. A missing optional field and a field set to its default are different
     * things, and collapsing them would make "this item drops nothing" and "this item's drop
     * was never specified" indistinguishable. */
    FoundryResult (*record_field_present)(FoundryRecord record, uint32_t field,
                                          FoundryBool *out);

    FoundryResult (*record_get_bool)(FoundryRecord record, uint32_t field, FoundryBool *out);
    /* Every signed integer field, widened. What the file stores is what the schema declared;
     * this is what covers all of them. */
    FoundryResult (*record_get_i64)(FoundryRecord record, uint32_t field, int64_t *out);
    FoundryResult (*record_get_u64)(FoundryRecord record, uint32_t field, uint64_t *out);
    FoundryResult (*record_get_f32)(FoundryRecord record, uint32_t field, float *out);
    /* Borrowed from the package's own bytes, and not NUL-terminated. */
    FoundryResult (*record_get_string)(FoundryRecord record, uint32_t field, FoundryStr *out);
    /* The second of the two calls in `_v1` that copy rather than borrow. Same rules as
     * `id_copy_string`: `needed` is always written, and too small is a refusal. */
    FoundryResult (*record_copy_string)(FoundryRecord record, uint32_t field, uint8_t *buffer,
                                        uint64_t capacity, uint64_t *needed);
    FoundryResult (*record_get_id)(FoundryRecord record, uint32_t field, FoundryContentId *out);

    /* An inline struct, as something that answers the same field calls one level down. This
     * composes to any depth and needs no path language invented for the boundary.
     *
     * The view it hands back is borrowed like everything else here, and it is borrowed from a
     * ring: it stays valid until enough further views have been opened to recycle its slot,
     * and a recycled one answers FOUNDRY_ERR_INVALID_HANDLE rather than reading whatever now
     * sits there. Reading a record never needs more than a few at once. */
    FoundryResult (*record_nested)(FoundryRecord record, uint32_t field, FoundryRecord *out);

    FoundryResult (*record_list_len)(FoundryRecord record, uint32_t field, uint32_t *out);
    FoundryResult (*record_list_get_i64)(FoundryRecord record, uint32_t field, uint32_t index,
                                         int64_t *out);
    FoundryResult (*record_list_get_f32)(FoundryRecord record, uint32_t field, uint32_t index,
                                         float *out);
    FoundryResult (*record_list_get_string)(FoundryRecord record, uint32_t field,
                                            uint32_t index, FoundryStr *out);
    FoundryResult (*record_list_get_id)(FoundryRecord record, uint32_t field, uint32_t index,
                                        FoundryContentId *out);
    FoundryResult (*record_list_nested)(FoundryRecord record, uint32_t field, uint32_t index,
                                        FoundryRecord *out);

    /* -- Packages ---------------------------------------------------------------------- */

    FoundryResult (*package_count)(uint32_t *out);
    /* Every loaded package, **in load order**, which is the order overrides were applied in
     * and therefore the only order worth walking them in. */
    FoundryResult (*package_next)(FoundryCursor *cursor, FoundryPackage *out);
    FoundryResult (*package_find)(FoundryContentId id, FoundryPackage *out);
    FoundryResult (*package_id)(FoundryPackage package, FoundryContentId *out);
    FoundryResult (*package_name)(FoundryPackage package, FoundryStr *out);
    FoundryResult (*package_version)(FoundryPackage package, uint32_t *out);
    /* Position in the load order. Zero is package zero — the engine's own content, loaded
     * through the same path a mod's is. */
    FoundryResult (*package_order)(FoundryPackage package, uint32_t *out);

    /* -- Schemas ----------------------------------------------------------------------- */

    FoundryResult (*schema_count)(uint32_t *out);
    FoundryResult (*schema_next)(FoundryCursor *cursor, FoundrySchema *out);
    FoundryResult (*schema_find)(FoundrySchemaId id, FoundrySchema *out);
    FoundryResult (*schema_id)(FoundrySchema schema, FoundrySchemaId *out);
    FoundryResult (*schema_version)(FoundrySchema schema, uint32_t *out);
    FoundryResult (*schema_field_count)(FoundrySchema schema, uint32_t *out);
    FoundryResult (*schema_field_name)(FoundrySchema schema, uint32_t field, FoundryStr *out);
    FoundryResult (*schema_field_type)(FoundrySchema schema, uint32_t field,
                                       FoundryFieldType *out);

    /* -- Assets ------------------------------------------------------------------------ */

    /* Loads an asset if it is not loaded, and adds a reference either way. **This is the one
     * reference count a mod owns**, and the one thing in `_v1` a mod must balance: an asset
     * acquired and never released stays in memory for the life of the process. */
    FoundryResult (*asset_acquire)(FoundryContentId id, FoundryAsset *out);
    FoundryResult (*asset_release)(FoundryAsset asset);
    /* Finds one already loaded, without acquiring it. */
    FoundryResult (*asset_find)(FoundryContentId id, FoundryAsset *out);
    FoundryResult (*asset_next)(FoundryCursor *cursor, FoundryAsset *out);
    FoundryResult (*asset_content_id)(FoundryAsset asset, FoundryContentId *out);
    FoundryResult (*asset_schema)(FoundryAsset asset, FoundrySchemaId *out);
    /* Zero means evictable, not freed — a real answer to "why is this still in memory". */
    FoundryResult (*asset_refcount)(FoundryAsset asset, uint32_t *out);

    /* -- Scene ------------------------------------------------------------------------- */

    /* Registers the in-memory half of a component whose schema the mod's content package
     * already declared. Registration is startup-only, like the engine's own component types. */
    FoundryResult (*world_register_component)(FoundryMod self,
                                              const FoundryComponentDesc *desc,
                                              FoundryComponentType *out);
    FoundryResult (*world_find_component_type)(FoundrySchemaId schema,
                                               FoundryComponentType *out);
    /* Registered types, in registration order. A changed registry invalidates the cursor. */
    FoundryResult (*world_component_type_next)(FoundryCursor *cursor,
                                                FoundryComponentType *out);
    FoundryResult (*world_component_type_schema)(FoundryComponentType type,
                                                  FoundrySchemaId *out);
    FoundryResult (*world_component_type_name)(FoundryComponentType type, FoundryStr *out);
    FoundryResult (*world_component_type_size)(FoundryComponentType type, uint32_t *out);
    FoundryResult (*world_component_type_alignment)(FoundryComponentType type, uint32_t *out);
    /* How many entities have one — the number a query over this type would visit, not a
     * count of registered types. */
    FoundryResult (*world_component_type_count)(FoundryComponentType type, uint32_t *out);
    /* Whether a save carries it, which is also whether `world_read_component` can show it.
     * False for a type registered through `world_register_component`: raw C storage has no
     * serialized form the engine could invent for it. */
    FoundryResult (*world_component_type_savable)(FoundryComponentType type,
                                                   FoundryBool *out);

    FoundryResult (*world_create_entity)(FoundryEntity *out);
    FoundryResult (*world_destroy_entity)(FoundryEntity entity);
    FoundryResult (*world_contains)(FoundryEntity entity, FoundryBool *out);
    FoundryResult (*world_entity_count)(uint32_t *out);
    /* Live entities, in slot-index order. A structural change invalidates the cursor. */
    FoundryResult (*world_next_entity)(FoundryCursor *cursor, FoundryEntity *out);

    /* `initial` is either NULL with zero size (construct or zero initialize), or exactly
     * the registered component size. Its bytes are copied before this call returns. */
    FoundryResult (*world_add_component)(FoundryEntity entity, FoundryComponentType type,
                                         const void *initial, uint32_t initial_size);
    FoundryResult (*world_remove_component)(FoundryEntity entity, FoundryComponentType type);
    FoundryResult (*world_has_component)(FoundryEntity entity, FoundryComponentType type,
                                         FoundryBool *out);

    FoundryResult (*world_register_system)(FoundryMod self, const FoundrySystemDesc *desc);
    /* Opens a query over one or more component types. The returned cursor names the query
     * until it ends, is recycled, or the world changes shape. A type the world does not
     * know is FOUNDRY_ERR_INVALID_HANDLE rather than a walk that quietly matches nothing.
     *
     * Iteration is driven by the FIRST named type, so name the most selective one first. */
    FoundryResult (*world_query_begin)(const FoundryComponentType *types, uint32_t count,
                                       FoundryCursor *out);
    FoundryResult (*world_query_next)(FoundryCursor *cursor, FoundryEntity *out);

    /* `entity_template` rather than `template`, which is a C++ keyword: this header has to
     * compile as C++ too, and a parameter name is documentation rather than ABI. */
    FoundryResult (*world_spawn)(FoundryContentId entity_template, FoundryEntity *out);
    FoundryResult (*world_spawn_scene)(FoundryContentId scene, uint32_t *out);
    /* Schema-described data for any savable component, read through the type's own
     * serializer rather than by casting its bytes — so it works for a type this build was
     * never compiled against. FOUNDRY_ERR_UNSUPPORTED for a type with no serializer, which
     * today means every type registered through `world_register_component`.
     *
     * The record is borrowed FOR THE CURRENT FRAME ONLY, and is the one borrow at this
     * boundary with that lifetime: it is serialized into the frame arena rather than read
     * out of a loaded package. Using it on a later frame is FOUNDRY_ERR_INVALID_HANDLE. */
    FoundryResult (*world_read_component)(FoundryEntity entity, FoundryComponentType type,
                                          FoundryRecord *out);
    /* The one raw-storage fast path: only the mod that registered `type` receives it, and
     * the pointer is invalid after the next structural world mutation. A marker type — one
     * registered with size zero — yields NULL and a size of zero, which is FOUNDRY_OK. */
    FoundryResult (*world_component_bytes)(FoundryMod self, FoundryEntity entity,
                                           FoundryComponentType type, void **out,
                                           uint32_t *size);

    /* -- Render2d --------------------------------------------------------------------- */

    FoundryResult (*render_texture_of_asset)(FoundryAsset asset, FoundryTexture *out);
    FoundryResult (*render_destroy_texture)(FoundryTexture texture);
    FoundryResult (*render_draw_sprite)(const FoundryRenderSprite *sprite);
    FoundryResult (*render_draw_text)(const FoundryRenderFont *font, FoundryStr text,
                                      const FoundryRenderTextOptions *options);
    FoundryResult (*render_add_view)(const FoundryRenderViewDesc *desc, FoundryView *out);
    FoundryResult (*render_select_view)(FoundryView view);
    FoundryResult (*render_camera_get)(FoundryRenderCamera *out);
    FoundryResult (*render_camera_set)(const FoundryRenderCamera *camera);
    FoundryResult (*render_world_to_screen)(FoundryRenderVec2 world, FoundryRenderVec2 *out);
    FoundryResult (*render_screen_to_world)(FoundryRenderVec2 screen, FoundryRenderVec2 *out);
    FoundryResult (*render_stats)(FoundryRenderStats *out);

    /* -- UI --------------------------------------------------------------------------- */

    FoundryResult (*ui_begin)(const FoundryUiRect *viewport);
    FoundryResult (*ui_end)(void);
    FoundryResult (*ui_push_id)(FoundryUiId id);
    FoundryResult (*ui_pop_id)(void);
    FoundryResult (*ui_begin_panel)(FoundryUiId id, const FoundryUiRect *bounds);
    FoundryResult (*ui_end_panel)(void);
    FoundryResult (*ui_begin_row)(FoundryUiId id, float height);
    FoundryResult (*ui_end_row)(void);
    FoundryResult (*ui_begin_scroll)(FoundryUiId id, const FoundryUiRect *bounds, float content);
    FoundryResult (*ui_end_scroll)(void);
    FoundryResult (*ui_label)(FoundryStr text);
    FoundryResult (*ui_button)(FoundryUiId id, FoundryStr text, FoundryBool *out);
    FoundryResult (*ui_checkbox)(FoundryUiId id, FoundryStr text, FoundryBool *checked,
                                 FoundryBool *changed);
    FoundryResult (*ui_slider)(FoundryUiId id, FoundryStr text, float *value, float min, float max,
                               FoundryBool *changed);
    FoundryResult (*ui_slider_int)(FoundryUiId id, FoundryStr text, int32_t *value, int32_t min,
                                   int32_t max, FoundryBool *changed);
    FoundryResult (*ui_separator)(void);
    FoundryResult (*ui_spacer)(float size);
    FoundryResult (*ui_collapsing_header)(FoundryUiId id, FoundryStr text, FoundryBool *open);
    FoundryResult (*ui_text_field)(FoundryUiId id, uint8_t *buffer, uint64_t capacity,
                                   uint64_t *length, FoundryBool *changed);
    FoundryResult (*ui_plot)(const float *samples, uint64_t count,
                             const FoundryUiPlotOptions *options);
    FoundryResult (*ui_style_get)(FoundryUiStyle *out);
    FoundryResult (*ui_style_set)(const FoundryUiStyle *style);
    FoundryResult (*ui_wants_keyboard)(FoundryBool *out);
    FoundryResult (*ui_wants_pointer)(FoundryBool *out);

    /* -- Audio ------------------------------------------------------------------------ */

    FoundryResult (*audio_play)(FoundryContentId id, float gain, float pan, float pitch,
                                FoundryBool looping, FoundryVoice *out);
    FoundryResult (*audio_stop)(FoundryVoice voice);
    FoundryResult (*audio_set_gain)(FoundryVoice voice, float gain);
    FoundryResult (*audio_set_pan)(FoundryVoice voice, float pan);
    FoundryResult (*audio_set_pitch)(FoundryVoice voice, float pitch);
    FoundryResult (*audio_set_master_gain)(float gain);

    /* -- Physics2d -------------------------------------------------------------------- */

    FoundryResult (*physics_create_body)(const FoundryPhysicsBodyDesc *desc, FoundryBody *out);
    FoundryResult (*physics_destroy_body)(FoundryBody body);
    FoundryResult (*physics_move_body)(FoundryBody body, FoundryPhysicsVec2 motion,
                                       FoundryPhysicsHit *hits, uint32_t capacity,
                                       FoundryPhysicsMoveResult *out);
    FoundryResult (*physics_query_point)(FoundryPhysicsVec2 point, uint32_t mask,
                                         FoundryPhysicsQueryHit *hits, uint32_t capacity,
                                         uint32_t *count, uint32_t *total);
    FoundryResult (*physics_query_aabb)(FoundryPhysicsVec2 min, FoundryPhysicsVec2 max,
                                        uint32_t mask, FoundryPhysicsQueryHit *hits,
                                        uint32_t capacity, uint32_t *count, uint32_t *total);
    FoundryResult (*physics_query_ray)(FoundryPhysicsVec2 from, FoundryPhysicsVec2 to,
                                       uint32_t mask, FoundryPhysicsHit *hits, uint32_t capacity,
                                       uint32_t *count, uint32_t *total);
    FoundryResult (*physics_body_contacts)(FoundryBody body, FoundryPhysicsQueryHit *hits,
                                           uint32_t capacity, uint32_t *count, uint32_t *total);
    /* Copies one `foundry:script` payload made by the host's exact built-in source
     * loader. `needed` and `revision` are required and are written for a valid asset
     * even when capacity is too small; that case returns FOUNDRY_ERR_LIMIT and copies
     * nothing. `(NULL, 0)` is the sizing probe. A successful copy has exactly `needed`
     * bytes and no terminator. Balance the asset reference with `asset_release`.
     *
     * A stale handle is FOUNDRY_ERR_INVALID_HANDLE. Another asset kind or loader is
     * FOUNDRY_ERR_UNSUPPORTED. An absent engine or source loader is
     * FOUNDRY_ERR_UNAVAILABLE. */
    FoundryResult (*script_source_copy)(FoundryAsset asset, uint8_t *buffer,
                                        uint64_t capacity, uint64_t *needed,
                                        uint64_t *revision);

    /* -- Mod management (v3) ---------------------------------------------------------- */

    /*
     * What a player has installed and chosen, answered when the host supplied its mod set.
     * A host that did not answers FOUNDRY_ERR_UNAVAILABLE to every call here.
     *
     * **Nothing here changes the running game.** A selection applies at the next start
     * (ADR-0040): this session keeps the packages it started with, which is what `loaded`
     * reports, while everything named `pending` describes the next start.
     *
     * Every walk's cursor is refused with FOUNDRY_ERR_INVALID_ARGUMENT after a successful
     * change, and every borrowed string lasts until one. Start the walk again.
     */

    /* Every copy of every package found, duplicates included: each folder the host searches,
     * in the host's order, and each folder's packages sorted by file name. */
    FoundryResult (*mods_installed_next)(FoundryCursor *cursor, FoundryModInfo *out);
    /* The player's list, in the player's order, which is the order `mods_move` edits. The
     * next start loads it in this order wherever dependencies allow. */
    FoundryResult (*mods_pending_next)(FoundryCursor *cursor, FoundryModPending *out);
    /* The dependencies of `package`, in its manifest's order. Asked of the copy the next start
     * would load, or of the first copy found when none would. FOUNDRY_ERR_NOT_FOUND when no
     * copy is installed. */
    FoundryResult (*mods_requirement_next)(FoundryContentId package, FoundryCursor *cursor,
                                           FoundryModRequirement *out);
    /* Every record `package` provides that another package in the pending order provides
     * too, sorted by the record's spelling. `package` won when it is `winner`. Nothing, not
     * an error, for a package that would not load. */
    FoundryResult (*mods_conflict_next)(FoundryContentId package, FoundryCursor *cursor,
                                        FoundryModConflict *out);
    /* Every package in the pending order that provides `record`, in load order; the last is
     * the winner. Nothing for a record no package provides. */
    FoundryResult (*mods_provider_next)(FoundryContentId record, FoundryCursor *cursor,
                                        FoundryModProvider *out);
    /* Every profile, by key, including ones whose files cannot be used. */
    FoundryResult (*mods_profile_next)(FoundryCursor *cursor, FoundryModProfile *out);
    FoundryResult (*mods_profile_active)(FoundryModProfileState *out);

    /*
     * Changes. **Each one answers FOUNDRY_ERR_REFUSED unless the host granted writes** when
     * it supplied the set. A host that shows its own mod screen grants them; one without a
     * screen has no reason to. The grant is the host's, made once, and not per mod.
     *
     * Consent to run a package's native code is not here and never will be: it is the
     * player's, given on the host's own screen, and no code can grant it to itself.
     */

    /* Enables a package at the end of the player's list, or removes it from the list. Either
     * is a no-op when already so. A required package is FOUNDRY_ERR_REFUSED, and enabling an
     * id that no installed package or profile has ever named is FOUNDRY_ERR_NOT_FOUND. */
    FoundryResult (*mods_set_enabled)(FoundryContentId id, FoundryBool enabled);
    /* Moves an enabled package to index `to` of the player's list, clamped to its end. Any
     * index is accepted: `pending_position` shows where dependencies let it land.
     * FOUNDRY_ERR_NOT_FOUND when the player has not enabled it. */
    FoundryResult (*mods_move)(FoundryContentId id, uint32_t to);
    /* Discards every pending change, the pending profile included. */
    FoundryResult (*mods_revert)(void);
    /* Writes the pending selection into the pending profile and makes it the one the next
     * start uses. FOUNDRY_ERR_UNAVAILABLE when the host keeps no profiles.
     * FOUNDRY_ERR_INTERNAL when the profile was written but the host could not record that
     * the next start should use it. */
    FoundryResult (*mods_apply)(void);
    /* Profiles. A name is 1 to 64 bytes of UTF-8 without control characters, or
     * FOUNDRY_ERR_INVALID_ARGUMENT. Create and copy write at once, under the smallest
     * unused key, select nothing, and answer FOUNDRY_ERR_LIMIT past 64 profiles. A copy of
     * the pending profile includes its unapplied changes. */
    FoundryResult (*mods_profile_create)(FoundryStr name, uint32_t *out);
    FoundryResult (*mods_profile_copy)(uint32_t source, FoundryStr name, uint32_t *out);
    /* Written at once. */
    FoundryResult (*mods_profile_rename)(uint32_t key, FoundryStr name);
    /* FOUNDRY_ERR_REFUSED for the saved or the pending profile, so the last one never goes. */
    FoundryResult (*mods_profile_delete)(uint32_t key);
    /* Makes `key` the pending profile and its list the pending list, dropping unapplied
     * changes. FOUNDRY_ERR_REFUSED for a profile whose file cannot be used. */
    FoundryResult (*mods_profile_select)(uint32_t key);

    /* -- Content themes and the game widget set (v3) ------------------------------------ */

    /*
     * A theme is content: a `foundry:ui_theme` record naming an atlas, a font, sizes,
     * colours, nine-slice patches and named icons. Any package may override it.
     *
     * Resolving one returns a handle the host owns, with the theme's textures held. There is
     * no release: the host keeps up to 16 at once and lets them all go when
     * `content_generation` moves, after which each handle is FOUNDRY_ERR_INVALID_HANDLE and
     * the theme stack is emptied. Resolve again then; the same id returns the same handle
     * until it does.
     *
     * FOUNDRY_ERR_NOT_FOUND for an id no package provides, and FOUNDRY_ERR_REFUSED for a
     * record of another schema or a theme whose fields fail validation, which the host's log
     * names. FOUNDRY_ERR_REFUSED inside a frame.
     */
    FoundryResult (*ui_theme_resolve)(FoundryContentId id, FoundryTheme *out);
    /* Makes a theme's style and skin the context's for the frames that follow, up to 8
     * deep; `ui_theme_pop` restores what was there. **Only between frames**: one frame is
     * drawn with one font and one atlas, so both answer FOUNDRY_ERR_REFUSED inside one. */
    FoundryResult (*ui_theme_push)(FoundryTheme theme);
    FoundryResult (*ui_theme_pop)(void);
    /* Everything described inside is drawn faded and takes no hover, press or focus, while
     * still keeping the pointer from reaching the game. Nests. `ui_end` closes any left
     * open and answers FOUNDRY_ERR_REFUSED. */
    FoundryResult (*ui_begin_disabled)(void);
    FoundryResult (*ui_end_disabled)(void);
    /* The part of the current region not yet used: `x` and `y` are where the next widget
     * goes. How a caller finds where the rows of a reorder list begin. */
    FoundryResult (*ui_region_remaining)(FoundryUiRect *out);
    /* A row of tabs. `*selected` is the tab drawn selected on the way in, below `count`, and
     * the one to draw next frame on the way out. At most 256. A tab's identity is `id` and
     * its index, never its label. */
    FoundryResult (*ui_tabs)(FoundryUiId id, const FoundryStr *labels, uint32_t count,
                             uint32_t *selected);
    /* A full-width row that knows whether it is selected. `*clicked` on a completed click. */
    FoundryResult (*ui_selectable)(FoundryUiId id, FoundryStr text, FoundryBool selected,
                                   FoundryBool *clicked);
    /* Reorder grips over `count` rows the caller has already described in a vertical
     * region, each one line high and separated by the style's spacing. `bounds` covers them
     * all, from where the first began. Dragging a grip draws an insertion line, may leave the
     * list, and completes a move on release. */
    FoundryResult (*ui_reorder_list)(FoundryUiId id, const FoundryUiRect *bounds,
                                     uint32_t count, FoundryUiReorderMove *out);
    /* A button that moves row `index` of `count` one way. It draws disabled, and never
     * completes a move, when that move is impossible. */
    FoundryResult (*ui_reorder_button)(FoundryUiId id, FoundryStr text, uint32_t index,
                                       uint32_t count, FoundryUiReorderDirection direction,
                                       FoundryUiReorderMove *out);
    /* The pushed theme's icon called `name`, drawn at `size`. `*found` is false for a name
     * the theme lacks, and the space is kept anyway, so an absent optional icon moves no
     * column after it. Both icon and image answer FOUNDRY_ERR_REFUSED in a frame with no
     * theme pushed around it: an atlas is only ever the pushed theme's. */
    FoundryResult (*ui_icon)(FoundryStr name, FoundryUiVec2 size, FoundryUiColor tint,
                             FoundryBool *found);
    /* A region of the pushed theme's atlas, drawn at `size`. */
    FoundryResult (*ui_image)(const FoundryUiImageSource *source, FoundryUiVec2 size,
                              FoundryUiColor tint);

    /* -- Authoring: workspaces (v4, ADR-0042) ------------------------------------------ */

    /* The workspaces this host granted, in a stable order. Nothing here opens one: a
     * workspace is a directory the application decided to grant, and a client that could
     * name a path would be a client with a private path into the filesystem. */
    FoundryResult (*author_workspace_next)(FoundryCursor *cursor, FoundryWorkspace *out);
    FoundryResult (*author_workspace_info)(FoundryWorkspace workspace,
                                           FoundryAuthorWorkspaceInfo *out);
    FoundryResult (*author_workspace_revision)(FoundryWorkspace workspace, uint64_t *out);
    /* The bounds this workspace was configured with, so a FOUNDRY_ERR_LIMIT can be
     * explained rather than guessed at. */
    FoundryResult (*author_workspace_limits)(FoundryWorkspace workspace,
                                             FoundryAuthorLimits *out);

    /* -- Authoring: documents ---------------------------------------------------------- */

    FoundryResult (*author_document_next)(FoundryWorkspace workspace, FoundryCursor *cursor,
                                          FoundryDocument *out);
    FoundryResult (*author_document_info)(FoundryDocument document,
                                          FoundryAuthorDocumentInfo *out);
    /* A new `.fdt` file, named relative to the package root, in a directory that already
     * exists. It lives in memory until a save publishes it. */
    FoundryResult (*author_document_create)(FoundryWorkspace workspace,
                                            uint64_t expected_revision, FoundryStr path,
                                            FoundryDocument *out);
    /* Adopt the bytes on disk. Refused while the draft is dirty: discard first, which is a
     * separate deliberate action. Both answer FOUNDRY_OK with the unchanged revision when
     * there was nothing to do. */
    FoundryResult (*author_document_refresh)(FoundryDocument document,
                                             uint64_t expected_revision, uint64_t *revision);
    /* Restore the last saved baseline and clear the history, as one revisioned action. */
    FoundryResult (*author_document_discard)(FoundryDocument document,
                                             uint64_t expected_revision, uint64_t *revision);
    FoundryResult (*author_document_copy_source)(FoundryDocument document, uint8_t *buffer,
                                                 uint64_t capacity, uint64_t *needed);

    /* -- Authoring: the schema tree ---------------------------------------------------- */

    /* Every schema an author may write in this package, by the spelling that goes in the
     * file: the engine's own, every dependency's, and every one this package declares. */
    FoundryResult (*author_schema_next)(FoundryWorkspace workspace, FoundryCursor *cursor,
                                        FoundrySchemaNode *out);
    FoundryResult (*author_schema_find)(FoundryWorkspace workspace, FoundryStr name,
                                        FoundrySchemaNode *out);
    FoundryResult (*author_schema_node_info)(FoundrySchemaNode node,
                                             FoundryAuthorSchemaNodeInfo *out);
    /* One field of a schema or of a nested block, or — for a list — its element type,
     * which is its one child. */
    FoundryResult (*author_schema_node_child)(FoundrySchemaNode node, uint32_t index,
                                              FoundrySchemaNode *out);
    /* The declared default as a traversable value, or FOUNDRY_ERR_NOT_FOUND. */
    FoundryResult (*author_schema_node_default)(FoundrySchemaNode node,
                                                FoundrySourceNode *out);

    /* -- Authoring: the source, dependency and preview trees --------------------------- */

    /* The record definitions written in this document. An imported record belongs to the
     * file it was written in and is walked there. */
    FoundryResult (*author_record_next)(FoundryDocument document, FoundryCursor *cursor,
                                        FoundrySourceNode *out);
    FoundryResult (*author_dependency_next)(FoundryWorkspace workspace, FoundryCursor *cursor,
                                            FoundryAuthorPackageInfo *out);
    FoundryResult (*author_dependency_record_next)(FoundryWorkspace workspace,
                                                   uint32_t package, FoundryCursor *cursor,
                                                   FoundrySourceNode *out);
    /* The records the last preview activation published, read through the same node calls
     * as a draft. FOUNDRY_ERR_UNAVAILABLE without a preview grant, FOUNDRY_ERR_NOT_FOUND
     * before anything has been activated. */
    FoundryResult (*author_preview_record_next)(FoundryWorkspace workspace,
                                                FoundryCursor *cursor,
                                                FoundrySourceNode *out);
    FoundryResult (*author_node_info)(FoundrySourceNode node, FoundryAuthorNodeInfo *out);
    FoundryResult (*author_node_child)(FoundrySourceNode node, uint32_t index,
                                       FoundrySourceNode *out);
    FoundryResult (*author_node_field)(FoundrySourceNode node, FoundryStr name,
                                       FoundrySourceNode *out);
    /* The exact value, as text plus its declared type. FOUNDRY_ERR_UNSUPPORTED for a
     * container, which `author_node_info` already describes. */
    FoundryResult (*author_node_scalar)(FoundrySourceNode node, FoundryAuthorValue *out);
    /* The same text, into the caller's buffer: what to use rather than keeping a borrow. */
    FoundryResult (*author_node_copy_text)(FoundrySourceNode node, uint8_t *buffer,
                                           uint64_t capacity, uint64_t *needed);

    /* -- Authoring: commands ----------------------------------------------------------- */

    /*
     * Every command carries the revision the caller believes it is editing, and a stale one
     * is FOUNDRY_ERR_REFUSED with nothing changed. Each is atomic in memory: a failure
     * leaves the old bytes, the old revision and the whole history intact.
     *
     * Each also invalidates **every** outstanding node handle, including ones it did not
     * touch, because a node is a position in a parse and the command replaced the parse.
     */
    FoundryResult (*author_record_create)(FoundryDocument document, uint64_t expected_revision,
                                          FoundryStr schema, FoundryStr id,
                                          FoundryAuthorEdit *out);
    FoundryResult (*author_record_duplicate)(FoundrySourceNode record,
                                             FoundryDocument destination,
                                             uint64_t expected_revision, FoundryStr id,
                                             FoundryAuthorEdit *out);
    /* A whole-record override of a read-only dependency definition, copied exactly. A
     * future upstream field is not merged into it later; the client says so. */
    FoundryResult (*author_record_override)(FoundrySourceNode dependency_record,
                                            FoundryDocument destination,
                                            uint64_t expected_revision,
                                            FoundryAuthorEdit *out);
    FoundryResult (*author_record_delete)(FoundrySourceNode record, uint64_t expected_revision,
                                          FoundryAuthorEdit *out);
    FoundryResult (*author_value_set)(FoundrySourceNode node, uint64_t expected_revision,
                                      const FoundryAuthorValue *value, FoundryAuthorEdit *out);
    FoundryResult (*author_value_unset)(FoundrySourceNode node, uint64_t expected_revision,
                                        FoundryAuthorEdit *out);
    FoundryResult (*author_list_insert)(FoundrySourceNode list, uint64_t expected_revision,
                                        uint32_t index, const FoundryAuthorValue *value,
                                        FoundryAuthorEdit *out);
    FoundryResult (*author_list_remove)(FoundrySourceNode list, uint64_t expected_revision,
                                        uint32_t index, FoundryAuthorEdit *out);
    FoundryResult (*author_list_move)(FoundrySourceNode list, uint64_t expected_revision,
                                      uint32_t from, uint32_t to, FoundryAuthorEdit *out);
    FoundryResult (*author_undo)(FoundryWorkspace workspace, uint64_t expected_revision,
                                 FoundryAuthorEdit *out);
    FoundryResult (*author_redo)(FoundryWorkspace workspace, uint64_t expected_revision,
                                 FoundryAuthorEdit *out);

    /* -- Authoring: persistence -------------------------------------------------------- */

    /* One file, published atomically. `durable` and `outcome` are separate answers: a
     * publication that succeeded with weaker crash durability is not a failure. */
    FoundryResult (*author_save_document)(FoundryDocument document, uint64_t expected_revision,
                                          FoundryAuthorSaveResult *out);
    /* Every dirty file, in stable relative-name order, stopping at the first failure. */
    FoundryResult (*author_save_all)(FoundryWorkspace workspace, uint64_t expected_revision,
                                     FoundryAuthorSaveAll *out);
    /* What the last save-all did, file by file. */
    FoundryResult (*author_save_entry_next)(FoundryWorkspace workspace, FoundryCursor *cursor,
                                            FoundryAuthorSaveEntry *out);

    /* -- Authoring: diagnostics -------------------------------------------------------- */

    /* Compile the current drafts without keeping anything. The diagnostics are the answer;
     * the result code says only whether the attempt could be made. */
    FoundryResult (*author_validate)(FoundryWorkspace workspace, uint64_t expected_revision);
    /* The last operation's diagnostic snapshot, readable until the next operation replaces
     * it. Nothing here requires scraping a log. */
    FoundryResult (*author_diagnostic_next)(FoundryWorkspace workspace, FoundryCursor *cursor,
                                            FoundryAuthorDiagnostic *out);

    /* -- Authoring: products ----------------------------------------------------------- */

    /* Compile the **saved** bytes into a private candidate. Refused while any document is
     * dirty or has changed on disk. A successful build is kept until it is released. */
    FoundryResult (*author_build)(FoundryWorkspace workspace, uint64_t expected_revision,
                                  FoundryBuild *out);
    FoundryResult (*author_build_info)(FoundryBuild build, FoundryAuthorBuildInfo *out);
    /* Refused while a preview is holding this build: releasing deletes the files the
     * loaded content is reading. */
    FoundryResult (*author_build_release)(FoundryBuild build);
    FoundryResult (*author_export_next)(FoundryWorkspace workspace, FoundryCursor *cursor,
                                        FoundryAuthorExportInfo *out);
    /* Write a build to one of the destinations the host configured, by its number. Files
     * are replaced one at a time and `*written` says how many were, so a partial
     * publication is reported rather than implied. */
    FoundryResult (*author_build_export)(FoundryBuild build, uint32_t destination,
                                         uint32_t *written);
    /* Ask the host to make this build the loaded content. FOUNDRY_ERR_UNAVAILABLE where the
     * host granted no preview; FOUNDRY_ERR_REFUSED when it declined, in which case whatever
     * was loaded before still is. */
    FoundryResult (*author_preview_activate)(FoundryBuild build);
    FoundryResult (*author_preview_info)(FoundryWorkspace workspace,
                                         FoundryAuthorPreviewInfo *out);

    /* -- Networking: grants (v5) ------------------------------------------------------- */

    /*
     * Every call answers FOUNDRY_ERR_UNAVAILABLE where the host supplied no network service,
     * and FOUNDRY_ERR_REFUSED for a grant the host did not publish, or any handle into a
     * session on one. Pumping is the host's: nothing here waits or does network work.
     */

    /* The grants this host published, in the order it gave them. */
    FoundryResult (*net_grant_next)(FoundryCursor *cursor, FoundryNetGrantInfo *out);

    /* -- Networking: sessions ---------------------------------------------------------- */

    /* A session by grant, at most one per grant. FOUNDRY_ERR_NOT_FOUND for a grant the
     * service does not hold. */
    FoundryResult (*net_session_create)(FoundryContentId grant, FoundryNetSession *out);
    /* Ends it now: its listener, every peer and every event still queued for it. */
    FoundryResult (*net_session_close)(FoundryNetSession session);
    FoundryResult (*net_session_info)(FoundryNetSession session, FoundryNetSessionInfo *out);

    /* -- Networking: channels ---------------------------------------------------------- */

    /* While the session is configuring. Unique, bounded, and at most one latest-state
     * channel, which must run server to client. */
    FoundryResult (*net_channel_register)(FoundryNetSession session,
                                          const FoundryNetChannelDesc *desc);
    /* In registration order while configuring; in id order once frozen. */
    FoundryResult (*net_channel_next)(FoundryNetSession session, FoundryCursor *cursor,
                                      FoundryNetChannelDesc *out);

    /* -- Networking: starting ---------------------------------------------------------- */

    /* A server session listens at its grant's endpoint, freezing its channels. */
    FoundryResult (*net_session_listen)(FoundryNetSession session);
    /* A client session connects to its grant's server. It may connect again once its last
     * connection has ended, as a fresh participant. */
    FoundryResult (*net_session_connect)(FoundryNetSession session, FoundryNetPeer *out);

    /* -- Networking: peers ------------------------------------------------------------- */

    /* A session's peers in slot order. A connection added or removed during the walk makes
     * the cursor FOUNDRY_ERR_INVALID_ARGUMENT; begin again. */
    FoundryResult (*net_peer_next)(FoundryNetSession session, FoundryCursor *cursor,
                                   FoundryNetPeer *out);
    FoundryResult (*net_peer_info)(FoundryNetPeer peer, FoundryNetPeerInfo *out);
    /* `reason` is a FOUNDRY_NET_DISCONNECT_ value, told to the peer if it can still be. */
    FoundryResult (*net_peer_disconnect)(FoundryNetPeer peer, int32_t reason);

    /* -- Networking: events and statistics --------------------------------------------- */

    /* The oldest event of a published session; FOUNDRY_END when there is none. Every
     * connection's events were reserved when it could first produce them, so none is
     * dropped — and a consumer that stops reading them stops new peers being admitted. */
    FoundryResult (*net_event_next)(FoundryNetEvent *out);
    FoundryResult (*net_stats)(FoundryNetStats *out);

    /* -- Networking: initial state ----------------------------------------------------- */

    /* A server sends a synchronizing peer its one complete baseline, stamped with the tick
     * it describes, on the session's latest-state channel. Never replaced. */
    FoundryResult (*net_baseline_send)(FoundryNetPeer peer, uint64_t tick, const void *bytes,
                                       uint32_t size);
    /* A client acknowledges the baseline it took and applied, by the sequence and tick its
     * delivery named. Only this activates the peer. */
    FoundryResult (*net_baseline_acknowledge)(FoundryNetPeer peer, uint64_t sequence,
                                              uint64_t tick);

    /* -- Networking: sending ----------------------------------------------------------- */

    /* A server publishes a peer's newest complete state, copied. It replaces one not yet
     * sent, waits behind the baseline until activation, and may not go back in ticks. */
    FoundryResult (*net_state_publish)(FoundryNetPeer peer, uint64_t tick, const void *bytes,
                                       uint32_t size);
    /* A reliable message to an active peer, copied: from a client, a command. `*number`
     * counts from 1 on this connection. FOUNDRY_ERR_LIMIT when the queue is full; an
     * accepted message is never dropped, and is not proof the other side applied it. */
    FoundryResult (*net_command_send)(FoundryNetPeer peer, FoundryContentId channel,
                                      const void *bytes, uint32_t size, uint64_t *number);

    /* -- Networking: receiving --------------------------------------------------------- */

    /* What a client would take next, or FOUNDRY_END. FOUNDRY_ERR_REFUSED on a server,
     * whose commands arrive only as admitted batches. */
    FoundryResult (*net_delivery_next)(FoundryNetPeer peer, FoundryNetDelivery *out);
    /* Takes it, copying its payload. `*needed` is always set; a short buffer is
     * FOUNDRY_ERR_LIMIT and takes nothing. */
    FoundryResult (*net_delivery_take)(FoundryNetPeer peer, uint8_t *buffer, uint64_t capacity,
                                       uint64_t *needed, FoundryNetDelivery *out);

    /* -- Networking: admission --------------------------------------------------------- */

    /* Freezes a server session's commands for `tick`, which strictly increases, replacing
     * the previous batch: at most the per-peer budget from each active peer, ordered by
     * participant and then number. What is left waits for a later tick. */
    FoundryResult (*net_batch_admit)(FoundryNetSession session, uint64_t tick, uint32_t *count);
    FoundryResult (*net_batch_command)(FoundryNetSession session, uint32_t index,
                                       FoundryNetCommand *out);
    FoundryResult (*net_batch_copy)(FoundryNetSession session, uint32_t index, uint8_t *buffer,
                                    uint64_t capacity, uint64_t *needed);

    FoundryResult (*render3d_instance_create)(FoundryMod self, FoundryContentId model, const FoundryMat4 * world, FoundryInstance * out);
    FoundryResult (*render3d_instance_destroy)(FoundryInstance instance);
    FoundryResult (*render3d_instance_set_world)(FoundryInstance instance, const FoundryMat4 * world);
    FoundryResult (*render3d_instance_set_material)(FoundryInstance instance, uint32_t slot, FoundryContentId material);
    FoundryResult (*render3d_instance_set_visible)(FoundryInstance instance, FoundryBool visible);
    FoundryResult (*render3d_light_create)(FoundryMod self, const FoundryLight3D * light, FoundryLight * out);
    FoundryResult (*render3d_light_set)(FoundryLight light, const FoundryLight3D * value);
    FoundryResult (*render3d_light_destroy)(FoundryLight light);
    FoundryResult (*render3d_camera_get)(FoundryCamera3D * out);
    FoundryResult (*world_transform_get)(FoundryEntity entity, FoundryTransform * out);
    FoundryResult (*world_transform_set)(FoundryEntity entity, const FoundryTransform * value);
    FoundryResult (*world_parent_get)(FoundryEntity entity, FoundryEntity * out);
    FoundryResult (*world_parent_set)(FoundryEntity entity, FoundryEntity parent, int32_t mode);
    FoundryResult (*world_world_transform)(FoundryEntity entity, FoundryMat4 * out);
    FoundryResult (*physics3d_raycast)(FoundryVec3 origin, FoundryVec3 direction, float max_distance, const FoundryFilter3D * filter, FoundryRayHit3D * out, FoundryBool * hit);
    FoundryResult (*physics3d_shape_cast)(const FoundryShape3D * shape, const FoundryPose3D * pose, FoundryVec3 displacement, const FoundryFilter3D * filter, FoundryHit3D * out, FoundryBool * hit);
    FoundryResult (*physics3d_overlap)(const FoundryShape3D * shape, const FoundryPose3D * pose, const FoundryFilter3D * filter, FoundryOverlap3D * out, uint32_t capacity, uint32_t * count, uint32_t * total);
    FoundryResult (*physics3d_body_create)(FoundryMod self, const FoundryBody3DDesc * desc, FoundryBody3D * out);
    FoundryResult (*physics3d_body_destroy)(FoundryBody3D body);
    FoundryResult (*physics3d_body_set_pose)(FoundryBody3D body, const FoundryPose3D * pose);
    FoundryResult (*physics3d_body_set_filter)(FoundryBody3D body, uint32_t layer, uint32_t mask);
    FoundryResult (*physics3d_body_get)(FoundryBody3D body, FoundryBody3DDesc * out);
    FoundryResult (*physics3d_character_create)(FoundryMod self, const FoundryCharacterConfig * config, FoundryVec3 feet, uint64_t user, FoundryCharacter * out);
    FoundryResult (*physics3d_character_destroy)(FoundryCharacter character);
    FoundryResult (*physics3d_character_move)(FoundryCharacter character, FoundryVec3 displacement, FoundryCharacterMove * out);
    FoundryResult (*physics3d_character_set_feet)(FoundryCharacter character, FoundryVec3 feet);
    FoundryResult (*physics3d_character_feet)(FoundryCharacter character, FoundryVec3 * out);
    FoundryResult (*physics3d_character_body)(FoundryCharacter character, FoundryBody3D * out);

    /* -- Authoring: background jobs (v7) ------------------------------------------------ */

    /* Start a validate or build (FoundryAuthorJobKind). Refuses exactly what author_validate
     * and author_build refuse, and FOUNDRY_ERR_REFUSED while this workspace has a job. */
    FoundryResult (*author_job_start)(FoundryWorkspace workspace, uint32_t kind,
                                      uint64_t expected_revision, FoundryAuthorJob *out);
    /* Pending until the compile returns; then the result, the same at every later poll. */
    FoundryResult (*author_job_poll)(FoundryAuthorJob job, FoundryAuthorJobStatus *out);
    /* Forget a finished job, or cancel a pending one: its handle stops resolving at once,
     * and a cancelled build's candidate is removed once its compile has returned. A
     * succeeded build is not released by this. */
    FoundryResult (*author_job_release)(FoundryAuthorJob job);

    /* -- Input (v8) ------------------------------------------------------------------- */

    /* Every call here answers the step's tick view inside a system's callback and the frame's
     * view anywhere else (ADR-0090). Each is read-only, and each answers
     * FOUNDRY_ERR_UNAVAILABLE on a host that supplied no input. */

    /* Keys held, pressed and released as bit sets by FoundryKey number, the modifiers and
     * whether the window has focus. */
    FoundryResult (*input_keyboard)(FoundryKeyboardState *out);
    /* A key's number from its stable name ("left_shift"); FOUNDRY_ERR_NOT_FOUND for a name
     * this build does not know. */
    FoundryResult (*input_key_from_name)(FoundryStr name, uint32_t *out);
    /* A key's stable name, in static storage. FOUNDRY_ERR_INVALID_ARGUMENT for a number past
     * the last key. */
    FoundryResult (*input_key_name)(uint32_t key, FoundryStr *out);
    /* What the player's layout prints on the key in that position: "A" for FOUNDRY_KEY_Q on
     * AZERTY. Presentation only; bind by number or name. Empty for FOUNDRY_KEY_UNKNOWN.
     * Borrowed until the next input_key_label. */
    FoundryResult (*input_key_label)(uint32_t key, FoundryStr *out);
    /* Positions, motion in its unit, the wheel, buttons and whether the pointer is captured. */
    FoundryResult (*input_mouse)(FoundryMouseState *out);
    /* How many gamepad slots there are: 4 today. Asked, never assumed. */
    FoundryResult (*input_gamepad_slots)(uint32_t *out);
    /* One slot. FOUNDRY_ERR_INVALID_ARGUMENT for a slot past the count. An empty slot answers
     * FOUNDRY_OK with `connected` 0. */
    FoundryResult (*input_gamepad)(uint32_t slot, FoundryGamepadState *out);
    /* An action's state by content id; FOUNDRY_ERR_NOT_FOUND for one the content does not
     * declare. An action in no enabled context reads as rest. */
    FoundryResult (*input_action)(FoundryContentId action, FoundryActionState *out);
    /* How many effective bindings an action has: the player's, where they rebound it. */
    FoundryResult (*input_action_binding_count)(FoundryContentId action, uint32_t *out);
    /* One effective binding. FOUNDRY_ERR_INVALID_ARGUMENT for an index past the count. Its
     * source name is borrowed until the next input_action_binding. */
    FoundryResult (*input_action_binding)(FoundryContentId action, uint32_t index,
                                          FoundryBinding *out);
    /* Whether a context is enabled; FOUNDRY_ERR_NOT_FOUND for one the content does not
     * declare. Which are enabled is the game's choice. */
    FoundryResult (*input_context_enabled)(FoundryContentId context, FoundryBool *out);
    /* -- Saves (v9) ------------------------------------------------------------------- */

    /* A component type the engine saves, through the layout of its struct: for each field of
     * the schema the mod's package declares, its offset. `desc` is world_register_component's.
     * Every field has exactly one entry, no entry names a field the schema lacks, each fits in
     * `size` at its field's alignment, none overlap, and none is a STRING or LIST; any
     * refusal is FOUNDRY_ERR_INVALID_ARGUMENT, and the reason is in the log. Converters, at
     * most 16, each from one older version (1 to the schema's version - 1, once), run only
     * when a save holds the type at that version. FOUNDRY_ERR_LIMIT when the host's converter
     * slots are spent. world_component_type_savable then answers 1, and a save holds the
     * type's components with no mod code running. */
    FoundryResult (*world_register_saved_component)(FoundryMod self, const FoundryComponentDesc *desc,
                                                    const FoundryFieldLayout *layout, uint32_t layout_count,
                                                    const FoundryConverter *converters, uint32_t converter_count,
                                                    FoundryComponentType *out);

    /* One top-level field of any savable component, by index into its schema, as the type's
     * own codec writes it. Integers widen to 64 bits: _i64 reads I32 and I64, _u64 reads U32
     * and U64, _f64 reads F32 and F64. FOUNDRY_ERR_INVALID_ARGUMENT for an index past the
     * schema or a field of another type; FOUNDRY_ERR_UNSUPPORTED for a NESTED, STRING or LIST
     * field or a type that is not saved; FOUNDRY_ERR_NOT_FOUND when the entity lacks the
     * component or the field is absent; FOUNDRY_ERR_REFUSED when the struct holds a value
     * that cannot be published (a BOOL byte past 1, a NaN). */
    FoundryResult (*world_component_get_bool)(FoundryEntity entity, FoundryComponentType type, uint32_t field, FoundryBool *out);
    FoundryResult (*world_component_get_i64)(FoundryEntity entity, FoundryComponentType type, uint32_t field, int64_t *out);
    FoundryResult (*world_component_get_u64)(FoundryEntity entity, FoundryComponentType type, uint32_t field, uint64_t *out);
    FoundryResult (*world_component_get_f64)(FoundryEntity entity, FoundryComponentType type, uint32_t field, double *out);
    FoundryResult (*world_component_get_id)(FoundryEntity entity, FoundryComponentType type, uint32_t field, FoundryContentId *out);

    /* Writes one field of a component of a type the caller registered with a layout, or of a
     * type the caller's own package declares in content (a foundry:component_type record);
     * FOUNDRY_ERR_REFUSED for anyone else's, or a type registered without one. A value out of
     * the field's range, or a float that is not finite (also after narrowing to F32), is
     * FOUNDRY_ERR_INVALID_ARGUMENT, as is a field of another type. */
    FoundryResult (*world_component_set_bool)(FoundryMod self, FoundryEntity entity, FoundryComponentType type, uint32_t field, FoundryBool value);
    FoundryResult (*world_component_set_i64)(FoundryMod self, FoundryEntity entity, FoundryComponentType type, uint32_t field, int64_t value);
    FoundryResult (*world_component_set_u64)(FoundryMod self, FoundryEntity entity, FoundryComponentType type, uint32_t field, uint64_t value);
    FoundryResult (*world_component_set_f64)(FoundryMod self, FoundryEntity entity, FoundryComponentType type, uint32_t field, double value);
    FoundryResult (*world_component_set_id)(FoundryMod self, FoundryEntity entity, FoundryComponentType type, uint32_t field, FoundryContentId value);

    /* Where a field sits in the struct of a type registered with a layout, or declared in
     * content, whose layout is C's natural one: fields in schema order, each at its natural
     * alignment. So a converter can fill a struct its code did not declare.
     * FOUNDRY_ERR_UNSUPPORTED for a type with its own codec, FOUNDRY_ERR_INVALID_ARGUMENT for
     * a field past its schema. */
    FoundryResult (*world_component_type_field_offset)(FoundryComponentType type, uint32_t field, uint32_t *out);
    /* Converters, as world_register_saved_component takes them, for a type the caller's own
     * package declares in content, before a load reads a save holding an old version of it.
     * Once per type: FOUNDRY_ERR_ALREADY_EXISTS after the first. FOUNDRY_ERR_REFUSED for a type
     * declared by another package or not declared in content; FOUNDRY_ERR_INVALID_ARGUMENT for
     * none, or any converter world_register_saved_component would refuse. */
    FoundryResult (*world_component_converters)(FoundryMod self, FoundryComponentType type,
                                                const FoundryConverter *converters, uint32_t converter_count);
    /* A F32 or F64 field at full width, as record_get_f32 reads it narrowed. A converter
     * reading an old F64 field wants every bit of it. */
    FoundryResult (*record_get_f64)(FoundryRecord record, uint32_t field, double *out);

    /* The mod's own storage: one struct per package, not tied to an entity, under a schema
     * its package declares and a layout as above, at most 64 KiB. Saved with the game and
     * filled before the mod's next update after a load; zeroed when a save has none. Kept
     * whole while the mod is absent, so a player who disables it for an evening keeps its
     * progress. FOUNDRY_ERR_ALREADY_EXISTS on a second registration, FOUNDRY_ERR_LIMIT past
     * the bound, FOUNDRY_ERR_UNAVAILABLE on a host that keeps no storage. */
    FoundryResult (*mod_storage_register)(FoundryMod self, FoundrySchemaId schema,
                                          const FoundryFieldLayout *layout, uint32_t layout_count, uint32_t size,
                                          const FoundryConverter *converters, uint32_t converter_count);
    /* The struct, aligned to 8 bytes, to read and write in place; lives as long as the world.
     * FOUNDRY_ERR_NOT_FOUND before mod_storage_register. */
    FoundryResult (*mod_storage_bytes)(FoundryMod self, void **out, uint32_t *size);

    /* How the packages the last loaded save was written under differ from the ones loaded
     * now. The engine refuses nothing for a difference; what to do is the game's policy.
     * FOUNDRY_ERR_UNAVAILABLE until the host has loaded a save and published its report. */
    FoundryResult (*save_package_report)(FoundryPackageReport *out);
    /* One package of one list (FoundryPackageList). FOUNDRY_ERR_INVALID_ARGUMENT for a list
     * this header does not name or an index past its count. The name is borrowed until the
     * host's next load. */
    FoundryResult (*save_package_report_entry)(uint32_t list, uint32_t index, FoundryPackageEntry *out);
} FoundryApi_v9;

/* == Policy and the host (v10) ========================================================== */

/*
 * What the host lets this mod do, and how much of it; and what a mod may learn about the
 * program it is in (public-api-v10.md §3; ADR-0105, ADR-0108).
 *
 * **Every struct v10 adds begins with `size`.** Set it to `sizeof` the struct before the call.
 * A size this host does not know is FOUNDRY_ERR_INVALID_ARGUMENT, so a later header can append
 * a field without a second call.
 *
 * **`self` is the mod whose code is running**, as `foundry_mod_init` was handed it; another
 * mod's is FOUNDRY_ERR_REFUSED. A client the application runs itself has no FoundryMod: it
 * passes a zeroed one, and the application sets its policy apart from every mod's.
 *
 * A grant is consent, not security: native code shares the process.
 */

/* What a host can grant. A call that needs one answers FOUNDRY_ERR_REFUSED without it.
 * Numbers are only ever appended. A manifest's `wants` names them in lower case, "camera". */
typedef uint32_t FoundryGrant;

/* Held: at most one consumer has each at a time, between mod_hold_acquire and
 * mod_hold_release. The host's own come back when a hold ends. */
/* Placing the frame's 3D camera. */
#define FOUNDRY_GRANT_CAMERA ((FoundryGrant)1)
/* Capturing the pointer. */
#define FOUNDRY_GRANT_POINTER ((FoundryGrant)2)
/* Choosing the frame's environment and tone. */
#define FOUNDRY_GRANT_LOOK ((FoundryGrant)3)
/* Playlists, stingers and the music's gain. */
#define FOUNDRY_GRANT_MUSIC ((FoundryGrant)4)
/* The listener, bus gains and effect settings. */
#define FOUNDRY_GRANT_MIX ((FoundryGrant)5)

/* Not held: granted is enough. */
/* Lights that cast, within a limit. */
#define FOUNDRY_GRANT_SHADOWS ((FoundryGrant)6)
/* Enabling and disabling other packages' input contexts. */
#define FOUNDRY_GRANT_INPUT_CONTEXTS ((FoundryGrant)7)
/* Changing the player's bindings. */
#define FOUNDRY_GRANT_BINDINGS ((FoundryGrant)8)
/* Rumbling a pad. */
#define FOUNDRY_GRANT_RUMBLE ((FoundryGrant)9)
/* Reading the audio outputs' names, and choosing one. */
#define FOUNDRY_GRANT_AUDIO_OUTPUTS ((FoundryGrant)10)
/* Changing the language. */
#define FOUNDRY_GRANT_LANGUAGE ((FoundryGrant)11)

/* 16 bytes. How much of one thing a mod may own at once, and how much it owns now. */
typedef struct FoundryLimit {
    uint64_t limit;
    uint64_t used;
} FoundryLimit;

/* 312 bytes. What any version's calls created counts as used; only v10's calls stop at the
 * limit, with FOUNDRY_ERR_LIMIT, and releasing something makes room again. */
typedef struct FoundryModLimits {
    uint32_t size;
    uint32_t reserved;
    FoundryLimit instances;
    FoundryLimit lights;
    FoundryLimit casting_lights;
    FoundryLimit bodies;
    FoundryLimit characters;
    /* Mesh, index and texture bytes at full size. */
    FoundryLimit geometry_bytes;
    FoundryLimit meshes;
    FoundryLimit textures;
    FoundryLimit materials;
    /* Each emitter's declared capacity. */
    FoundryLimit particles;
    FoundryLimit emitters;
    FoundryLimit nav_meshes;
    FoundryLimit crowds;
    FoundryLimit agents;
    FoundryLimit animated_instances;
    FoundryLimit voices;
    FoundryLimit screens;
    FoundryLimit jobs;
    /* Input and output together. */
    FoundryLimit job_bytes;
} FoundryModLimits;

#define FOUNDRY_OS_OTHER 0u
#define FOUNDRY_OS_MACOS 1u
#define FOUNDRY_OS_WINDOWS 2u
#define FOUNDRY_OS_LINUX 3u

/* Nothing is drawn: a server, a test. */
#define FOUNDRY_RENDERER_NONE 0u
#define FOUNDRY_RENDERER_METAL 1u
#define FOUNDRY_RENDERER_VULKAN 2u

/* 48 bytes. */
typedef struct FoundryHostInfo {
    uint32_t size;
    /* The application's own package: which game this is, and its version. */
    uint32_t application_version;
    FoundryContentId application;
    /* Foundry's version; 0.0.0 for a build no release named. Ask `get_api` what the table
     * offers, never this. */
    uint32_t foundry_major;
    uint32_t foundry_minor;
    uint32_t foundry_patch;
    /* FOUNDRY_OS_* and FOUNDRY_RENDERER_*. A later host may answer a number this header does
     * not name. */
    uint32_t os;
    uint32_t renderer;
    FoundryBool has_window;
    uint8_t reserved[11];
} FoundryHostInfo;

/* 48 bytes. The last completed frame, as counts. What it cost is profiler_*'s to say. */
typedef struct FoundryRender3DStats {
    uint32_t size;
    /* Retained instances, every consumer's, drawn or not. */
    uint32_t instances;
    uint32_t draws;
    uint32_t triangles;
    uint32_t culled;
    uint32_t lights;
    uint32_t shadow_draws;
    uint32_t shadow_tiles;
    /* Point and spot casters the shadow atlas had no room for. */
    uint32_t shadow_lights_dropped;
    uint32_t particles;
    /* Particles their emitters had no room to spawn. */
    uint32_t particles_dropped;
    uint32_t reserved;
} FoundryRender3DStats;

/* == Work a mod collects later (v10) ===================================================== */

/*
 * A job, and an asset asked for without waiting (public-api-v10.md §4; ADR-0106).
 *
 * **Say when you need the result as you start it,** in `after_ticks`:
 *   0  for something the player sees or hears. It is there as soon as it is done, and polling it
 *      from a system is FOUNDRY_ERR_REFUSED, because when that is differs between machines.
 *   N  for the simulation. It stays pending until the start of the Nth tick from now, even if it
 *      finished long before. If it has not finished by then, the game waits for it. Ask far
 *      enough ahead: the player feels the wait, and the log names your mod.
 *
 * What is in flight ends with the program, and a save does not hold it. After a load, start again
 * what your restored state still needs.
 */
typedef struct FoundryJob { uint64_t bits; } FoundryJob;
typedef struct FoundryAssetRequest { uint64_t bits; } FoundryAssetRequest;

/*
 * The work itself. It runs once, usually on another thread, with these two buffers and nothing
 * else. Both are aligned to 16 bytes, NULL when empty, and yours alone until it returns; `output`
 * starts as zeros. Return FOUNDRY_OK, or the error `job_poll` should answer.
 *
 * **No table call works in here,** of any version: each answers FOUNDRY_ERR_UNAVAILABLE, except
 * `result_name`, which only names a code. Leave your mod's own globals alone too, unless nothing
 * else touches them. The same input must give the same output. It cannot be stopped, so it must
 * return.
 */
typedef FoundryResult (*FoundryJobFn)(const void *input, uint64_t input_size, void *output, uint64_t output_size);

/* 40 bytes. */
typedef struct FoundryJobDesc {
    uint32_t size;
    uint32_t after_ticks;
    FoundryJobFn run;
    /* Copied before job_start returns. NULL only when `input_size` is 0. */
    const void *input;
    uint64_t input_size;
    uint64_t output_size;
} FoundryJobDesc;

#define FOUNDRY_WORK_PENDING 0u
#define FOUNDRY_WORK_SUCCEEDED 1u
#define FOUNDRY_WORK_FAILED 2u

/* 32 bytes. */
typedef struct FoundryJobStatus {
    uint32_t size;
    /* FOUNDRY_WORK_*. */
    uint32_t state;
    /* When it failed, what the job returned; FOUNDRY_ERR_INTERNAL if that was no result code. */
    FoundryResult result;
    uint32_t reserved;
    /* When it succeeded, what it wrote, borrowed until job_release. */
    const void *output;
    uint64_t output_size;
} FoundryJobStatus;

/* 24 bytes. */
typedef struct FoundryAssetStatus {
    uint32_t size;
    /* FOUNDRY_WORK_*. */
    uint32_t state;
    /* When it failed, what asset_acquire would have answered. */
    FoundryResult result;
    uint32_t reserved;
    FoundryAsset asset;
} FoundryAssetStatus;

/* == A mod's turn in the frame (v10) ==================================================== */

/*
 * What a frame callback is given (public-api-v10.md §4.3; ADR-0107), 32 bytes, for the length of
 * the call. The host sets `size`.
 */
typedef struct FoundryFrame {
    uint32_t size;
    /* Seconds since the last frame. For motion on the screen, never for simulation. */
    float delta;
    /* How far this frame is between the last tick and the next, 0 to 1. */
    float alpha;
    uint32_t reserved;
    /* The frame, in the logical points v1's drawing calls use. */
    FoundryRenderVec2 extent;
    uint64_t index;
} FoundryFrame;

/*
 * Called once a frame, after the game's own 2D and before its overlays, mods in load order. The
 * renderer's frame and the UI's are already open.
 *
 * **Draw here, and decide nothing.** Sprites, text, UI, and your own instances, lights and sounds
 * are all yours to change. Calls that change entities, components, bodies or characters answer
 * FOUNDRY_ERR_REFUSED: remember what the player chose, and act on it in a system.
 *
 * **Close what you open.** Panels, rows, scrolls, ids, disabled scopes and profiler scopes left
 * open are closed for you; three frames in a row of it turns the callback off. `ui_begin`, `ui_end`
 * and theme changes are the host's here, and refused. Your widget ids are your own: another mod's
 * "ok" button is a different one. A render view you select lasts until you return.
 */
typedef void (*FoundryFrameFn)(void *ctx, const FoundryFrame *frame);

/* 24 bytes. */
typedef struct FoundryFrameCallbackDesc {
    uint32_t size;
    uint32_t reserved;
    /* Handed back to `run`. Yours, and alive until you unregister or stop. */
    void *ctx;
    FoundryFrameFn run;
} FoundryFrameCallbackDesc;

/* == Runtime geometry (v10) ============================================================ */

/*
 * Meshes, textures and materials you compute (public-api-v10.md §5; ADR-0063). They are named by
 * handle, belong to your mod, are never saved and never content.
 *
 * **A call copies what you give it and returns.** The copy reaches the screen a frame or more later.
 * Nothing but the `_state` calls depends on when, so a system may make, change and place geometry
 * and stay deterministic. Change something again before it was sent and only the newest is sent.
 *
 * **Destroy in any order.** An instance keeps its mesh and materials, and a material its textures,
 * until it goes itself. What you destroyed counts against your limits until then.
 *
 * Only your own handles are accepted here; another mod's are FOUNDRY_ERR_REFUSED.
 */
typedef struct FoundryRuntimeMesh { uint64_t bits; } FoundryRuntimeMesh;
typedef struct FoundryRuntimeTexture { uint64_t bits; } FoundryRuntimeTexture;
typedef struct FoundryRuntimeMaterial { uint64_t bits; } FoundryRuntimeMaterial;

/* What the `_state` calls answer. PENDING: the newest contents are not drawn yet, and what was
 * there before is. FAILED: the device refused the newest contents. */
#define FOUNDRY_RUNTIME_PENDING 0u
#define FOUNDRY_RUNTIME_READY 1u
#define FOUNDRY_RUNTIME_FAILED 2u

/* A run of triangles with one material. */
typedef struct FoundrySubmesh {
    uint32_t first_index;
    uint32_t index_count;
} FoundrySubmesh;

/* Work the tangents out from the normals and uvs, as Foundry's own importer does. It may add
 * vertices where the uvs have a seam, and is slow for a large mesh. */
#define FOUNDRY_MESH_GENERATE_TANGENTS 1u

/* 80 bytes. Triangles, counter-clockwise from the front. Every array but `positions` and `indices`
 * may be NULL, and each vertex array holds `vertex_count` entries. */
typedef struct FoundryRuntimeMeshDesc {
    uint32_t size;
    uint32_t flags;
    const FoundryVec3 *positions;
    /* Unit vectors. foundry:shading.lit needs them. */
    const FoundryVec3 *normals;
    /* x, y, z a unit vector and w the sign of the bitangent, 1 or -1. A normal map needs them. */
    const float (*tangents)[4];
    const float (*uvs)[2];
    /* r, g, b, a in 0 to 1, multiplied into the material's colour. */
    const float (*colors)[4];
    const uint32_t *indices;
    uint32_t vertex_count;
    uint32_t index_count;
    /* NULL and 0 for one submesh with every index. */
    const FoundrySubmesh *submeshes;
    uint32_t submesh_count;
    uint32_t reserved;
} FoundryRuntimeMeshDesc;

/* Colours a person sees, such as a base colour or an emission. */
#define FOUNDRY_COLOR_SPACE_SRGB 0u
/* Numbers, such as a normal map, roughness or occlusion. */
#define FOUNDRY_COLOR_SPACE_LINEAR 1u
#define FOUNDRY_FILTER_LINEAR 0u
#define FOUNDRY_FILTER_NEAREST 1u
#define FOUNDRY_WRAP_REPEAT 0u
#define FOUNDRY_WRAP_CLAMP 1u
#define FOUNDRY_WRAP_MIRROR 2u

/* 48 bytes. `pixels` is r, g, b, a bytes, the top row first, with no padding: `pixel_bytes` is
 * exactly width * height * 4. */
typedef struct FoundryRuntimeTextureDesc {
    uint32_t size;
    uint32_t width;
    uint32_t height;
    uint32_t color_space;
    uint32_t filter;
    uint32_t wrap;
    /* 1 for smaller versions to draw from a distance, made for you, and a third more memory. */
    uint32_t mipmaps;
    uint32_t reserved;
    const uint8_t *pixels;
    uint64_t pixel_bytes;
} FoundryRuntimeTextureDesc;

/* A compiled texture by ID, or one of your own. Both zero is none; both set is refused. */
typedef struct FoundryTextureRef {
    FoundryContentId content;
    FoundryRuntimeTexture runtime;
} FoundryTextureRef;

/* A compiled material by ID, or one of your own. Both set is refused. */
typedef struct FoundryMaterialRef {
    FoundryContentId content;
    FoundryRuntimeMaterial runtime;
} FoundryMaterialRef;

#define FOUNDRY_MATERIAL_DOUBLE_SIDED 1u
#define FOUNDRY_MATERIAL_NO_SHADOW 2u
#define FOUNDRY_ALPHA_OPAQUE 0u
#define FOUNDRY_ALPHA_MASK 1u
#define FOUNDRY_ALPHA_BLEND 2u

/* 152 bytes. The fields of a foundry:material, with the same meanings and ranges; one a shading
 * model does not read is ignored. Start from foundry_runtime_material(), since all zeroes is an
 * invisible black. */
typedef struct FoundryRuntimeMaterialDesc {
    uint32_t size;
    uint32_t flags;
    /* foundry:shading.lit, for one. Zero is foundry:shading.unlit. */
    FoundryContentId shading;
    float base_color[4];
    uint32_t alpha_mode;
    float alpha_cutoff;
    float metallic;
    float roughness;
    float normal_scale;
    float occlusion_strength;
    float emissive[3];
    float emissive_strength;
    /* sRGB: base colour and emissive. Linear: the other three. The wrong one is refused. */
    FoundryTextureRef base_color_texture;
    FoundryTextureRef metallic_roughness_texture;
    FoundryTextureRef normal_texture;
    FoundryTextureRef occlusion_texture;
    FoundryTextureRef emissive_texture;
} FoundryRuntimeMaterialDesc;

/* White, unlit, opaque and untextured: what a foundry:material with no fields is. */
static inline FoundryRuntimeMaterialDesc foundry_runtime_material(void)
{
    FoundryRuntimeMaterialDesc d;
    uint8_t *bytes = (uint8_t *)&d;
    uint32_t i;
    for (i = 0; i < (uint32_t)sizeof d; i++) bytes[i] = 0;
    d.size = (uint32_t)sizeof d;
    d.base_color[0] = d.base_color[1] = d.base_color[2] = d.base_color[3] = 1.0f;
    d.alpha_cutoff = 0.5f;
    d.roughness = 1.0f;
    d.normal_scale = 1.0f;
    d.occlusion_strength = 1.0f;
    d.emissive_strength = 1.0f;
    return d;
}

/* == Particles and lights (v10) ======================================================== */

/* A running foundry:particle_emitter of yours: never saved, never content. */
typedef struct FoundryParticleEmitter { uint64_t bits; } FoundryParticleEmitter;

/* FoundryLight3D, and what it cannot say. Set `size` to sizeof(FoundryLight3DDesc). */
typedef struct FoundryLight3DDesc {
    uint32_t size;
    /* 0 directional, 1 point, 2 spot. */
    int32_t kind;
    FoundryVec3 color;
    /* Lux for a directional light, candela for the others. */
    float intensity;
    /* Metres, 0 for no end. */
    float range;
    /* Radians, for a spot. The other kinds ignore both. */
    float inner_cone;
    float outer_cone;
    FoundryVec3 position;
    /* A unit quaternion, for a point light as well, which does nothing with it. */
    FoundryQuat rotation;
    /* How big the light is, which softens its shadow with distance: metres, or radians for a
     * directional light. 0 is a point. */
    float source_radius;
    /* Needs FOUNDRY_GRANT_SHADOWS. */
    FoundryBool casts_shadow;
    uint8_t reserved[3];
} FoundryLight3DDesc;

/* == Bodies (v10) ====================================================================== */

/* FoundryShape3D's kinds. The last three are for physics3d_body_create_ex alone, and leave the
 * shape's own numbers zero. */
#define FOUNDRY_SHAPE_SPHERE 0
#define FOUNDRY_SHAPE_CAPSULE 1
#define FOUNDRY_SHAPE_BOX 2
/* The convex hull of 4 to FOUNDRY_MAX_HULL_POINTS `positions`. */
#define FOUNDRY_SHAPE_HULL 3
/* The triangles of `positions` and `indices`, solid from both sides. Only on a static body. */
#define FOUNDRY_SHAPE_MESH 4
/* The foundry:collision_hull or foundry:collision_mesh `content` names. */
#define FOUNDRY_SHAPE_CONTENT 5

#define FOUNDRY_MAX_HULL_POINTS 64u

/* 136 bytes. Start from foundry_body3d(), since all zeroes has no rotation and no scale. */
typedef struct FoundryBody3DDescEx {
    uint32_t size;
    /* 0 static, 1 kinematic. */
    int32_t kind;
    FoundryShape3D shape;
    FoundryPose3D pose;
    /* For a hull or a mesh, compiled or not: 0.01 to 100 an axis. 1 for the other shapes. */
    FoundryVec3 scale;
    uint32_t layer;
    uint32_t mask;
    /* How far a character walking into it pushes it: 0 not at all, 1 as far as it walks. Only a
     * kinematic body. */
    float push;
    uint32_t reserved;
    uint64_t user;
    /* What it is made of, which every hit on it answers. Any ID you like: Foundry gives it no
     * meaning. A compiled mesh's triangle may have its own, which wins. */
    FoundryContentId surface;
    FoundryContentId content;
    /* Copied. Metres, counter-clockwise from outside. */
    const FoundryVec3 *positions;
    const uint32_t *indices;
    uint32_t position_count;
    uint32_t index_count;
} FoundryBody3DDescEx;

/* A static body at the origin, on layer 1, meeting every layer. Give it a shape. */
static inline FoundryBody3DDescEx foundry_body3d(void)
{
    FoundryBody3DDescEx d;
    uint8_t *bytes = (uint8_t *)&d;
    uint32_t i;
    for (i = 0; i < (uint32_t)sizeof d; i++) bytes[i] = 0;
    d.size = (uint32_t)sizeof d;
    d.pose.rotation.w = 1.0f;
    d.scale.x = d.scale.y = d.scale.z = 1.0f;
    d.layer = 1u;
    d.mask = UINT32_MAX;
    d.positions = 0;
    d.indices = 0;
    return d;
}

/* 16 bytes: what a body did to the characters in its way. Set `size` before the call. */
typedef struct FoundryBodyMove3D {
    uint32_t size;
    /* Characters it moved aside. The ones standing on it are not among them. */
    uint32_t pushed;
    /* Characters it is still inside of, as many as were written, and as many as there are. */
    uint32_t crushed;
    uint32_t crushed_total;
} FoundryBodyMove3D;

/* 80 bytes. Set `size` before the call. Zero but for that when nothing was hit. */
typedef struct FoundryHit3DEx {
    uint32_t size;
    /* UINT32_MAX when it was not a mesh. */
    uint32_t triangle;
    /* Metres along the way, and the part of it in 0 to 1. */
    float distance;
    float fraction;
    FoundryVec3 point;
    /* Toward what was cast, and the surface's own. */
    FoundryVec3 normal;
    FoundryVec3 surface_normal;
    FoundryBool started_inside;
    /* The triangle is solid from its front alone. */
    FoundryBool one_sided;
    uint8_t reserved[2];
    FoundryBody3D body;
    uint64_t user;
    /* The triangle's, or its body's when it has none. Zero for neither. */
    FoundryContentId surface;
} FoundryHit3DEx;

/* 64 bytes. */
typedef struct FoundryContact3D {
    FoundryBody3D body;
    uint64_t user;
    FoundryContentId surface;
    /* On the body's surface. */
    FoundryVec3 point;
    /* The way out of the body, and how many metres of it. */
    FoundryVec3 normal;
    float depth;
    uint32_t triangle;
    FoundryBool one_sided;
    uint8_t reserved[7];
} FoundryContact3D;

/* 40 bytes. Set `size` to sizeof(FoundryCharacterConfigEx). */
typedef struct FoundryCharacterConfigEx {
    uint32_t size;
    /* How far another character walking into this one pushes it, as a body's. */
    float push;
    FoundryCharacterConfig config;
} FoundryCharacterConfigEx;

/* 104 bytes. Set `size` before the call. */
typedef struct FoundryCharacterMoveEx {
    uint32_t size;
    /* How far what it stands on turned it about the world's up, radians. */
    float carried_yaw;
    FoundryCharacterMove move;
    /* What it stands on. Zero for nothing, or for something with no surface. */
    FoundryContentId ground_surface;
    /* What it pushed last, a character's own body where that was one, and how far. */
    FoundryBody3D pushed_body;
    float pushed_distance;
    /* How far what it stands on carried it, before its own move. */
    FoundryVec3 carried;
} FoundryCharacterMoveEx;

/* 96 bytes. Set `size` before the call. What the collision world holds, and the work done since
 * the game last took the counts. */
typedef struct FoundryPhysics3DReport {
    uint32_t size;
    uint32_t bodies_static;
    /* Characters' own included. */
    uint32_t bodies_kinematic;
    uint32_t characters;
    uint32_t meshes;
    uint32_t meshes_baked;
    uint32_t hulls;
    uint32_t hull_faces;
    uint64_t triangles;
    uint32_t tree_nodes;
    uint32_t tree_height;
    /* Rays, casts, sweeps, overlaps, contacts and character moves. */
    uint32_t queries[6];
    uint32_t bodies_visited;
    uint32_t bodies_tested;
    uint32_t triangles_tested;
    uint32_t pairs_closed;
    uint32_t pairs_gjk;
    uint32_t refits;
} FoundryPhysics3DReport;

/* == Navigation (v10) ================================================================== */

/*
 * A navigation mesh is the floor an agent may stand on, built from a foundry:nav_mesh recipe's
 * collision. A crowd is agents walking one. Both are yours alone, seen by nobody else's agents, and
 * neither is saved: after a load, build again what your restored state still needs.
 *
 * **An agent wishes and you move it.** nav_crowd_step says how far each would go this tick; carry
 * that out with your own body or character, and say where it ended with nav_crowd_place.
 */
typedef struct FoundryNavMesh { uint64_t bits; } FoundryNavMesh;
typedef struct FoundryNavCrowd { uint64_t bits; } FoundryNavCrowd;
/* One crowd's: passed with the crowd it was added to. */
typedef struct FoundryNavAgent { uint64_t bits; } FoundryNavAgent;

#define FOUNDRY_NAV_MAX_BOXES 256u
/* Every area a mesh may have, and floor that no volume marks. */
#define FOUNDRY_NAV_MAX_AREAS 9u

/* 40 bytes. A closed box standing in the way, or to stand on. Half-sizes above 0. */
typedef struct FoundryNavBox {
    FoundryVec3 half_extents;
    FoundryPose3D pose;
} FoundryNavBox;

/* 40 bytes. Set `size` before the call. */
typedef struct FoundryNavMeshState {
    uint32_t size;
    /* FOUNDRY_WORK_*. */
    uint32_t state;
    /* When it failed: FOUNDRY_ERR_INVALID_ARGUMENT for geometry nothing can be built from, none at
     * all included, and FOUNDRY_ERR_LIMIT for too much of it. */
    FoundryResult result;
    /* What it was built from, your boxes included, and the recipe's that did not load. */
    uint32_t sources;
    uint32_t sources_omitted;
    /* Zero until it succeeds, from here down. */
    uint32_t polygons;
    /* Pieces that no floor joins. A link may still. */
    uint32_t islands;
    uint32_t links;
    /* Links left out because an end was on no floor, and regions that could not be shaped. */
    uint32_t links_unattached;
    uint32_t regions_skipped;
} FoundryNavMeshState;

/* How a corner of a path is left: on foot, or by a link. `1u << FOUNDRY_NAV_JUMP` and its like
 * exclude a kind in FoundryNavFilter. */
#define FOUNDRY_NAV_WALK 0u
#define FOUNDRY_NAV_JUMP 1u
#define FOUNDRY_NAV_DROP 2u
#define FOUNDRY_NAV_LADDER 3u

/* 16 bytes. */
typedef struct FoundryNavAreaCost {
    /* A foundry:nav_area, or zero for floor that no volume marks. */
    FoundryContentId area;
    /* Multiplies what the area costs: 1 or more, or 0 to keep out of it. */
    float scale;
    uint32_t reserved;
} FoundryNavAreaCost;

/* 16 bytes: what may be walked. All zeroes is everything, at its own cost. An area this mesh does
 * not have changes nothing. */
typedef struct FoundryNavFilter {
    /* Up to FOUNDRY_NAV_MAX_AREAS, copied. */
    const FoundryNavAreaCost *areas;
    uint32_t area_count;
    uint32_t excluded_links;
} FoundryNavFilter;

/* 32 bytes. Set `size` before the call. */
typedef struct FoundryNavLocation {
    uint32_t size;
    /* A rebuilt mesh numbers them afresh. */
    uint32_t polygon;
    FoundryVec3 point;
    uint32_t reserved;
    /* The foundry:nav_area it is in, or zero. */
    FoundryContentId area;
} FoundryNavLocation;

/* 56 bytes. */
typedef struct FoundryNavPathDesc {
    uint32_t size;
    FoundryVec3 from;
    FoundryVec3 to;
    /* How far from each of them the floor may be, along each axis. */
    FoundryVec3 extent;
    FoundryNavFilter filter;
} FoundryNavPathDesc;

/* 32 bytes. */
typedef struct FoundryNavCorner {
    FoundryVec3 point;
    /* FOUNDRY_NAV_*: how to go on from here. */
    uint32_t by;
    /* For a link: where it lands, and how high a jump goes above its higher end. */
    FoundryVec3 land;
    float arc;
} FoundryNavCorner;

/* 28 bytes. Set `size` before the call. */
typedef struct FoundryNavPath {
    uint32_t size;
    /* Corners written, and as many as there are. */
    uint32_t count;
    uint32_t total;
    /* It gets there; an incomplete one ends as near as could be reached. */
    FoundryBool complete;
    uint8_t reserved[3];
    FoundryVec3 end;
} FoundryNavPath;

/* 24 bytes. Start from foundry_nav_crowd(). */
typedef struct FoundryNavCrowdDesc {
    uint32_t size;
    /* Up to 256, all of which count against your agent limit from now on. */
    uint32_t max_agents;
    /* Paths one step may look for, 1 or more; the rest wait their turn. */
    uint32_t max_searches_per_step;
    /* Polygons one search may visit, 1 to 65536. */
    uint32_t max_nodes;
    /* Steps of barely moving before an agent says it is blocked. */
    uint32_t blocked_ticks;
    /* How far ahead agents keep out of each other's way: 0.1 to 60 seconds. */
    float horizon;
} FoundryNavCrowdDesc;

static inline FoundryNavCrowdDesc foundry_nav_crowd(void)
{
    FoundryNavCrowdDesc d;
    d.size = (uint32_t)sizeof d;
    d.max_agents = 16u;
    d.max_searches_per_step = 8u;
    d.max_nodes = 4096u;
    d.blocked_ticks = 60u;
    d.horizon = 1.5f;
    return d;
}

/* 56 bytes. Start from foundry_nav_agent(). Metres and seconds. The recipe's own agent decides
 * where the floor is; this decides how one walks it and how much room others leave it. */
typedef struct FoundryNavAgentDesc {
    uint32_t size;
    float radius;
    float height;
    float speed;
    float acceleration;
    /* How near its target it has arrived, 0.01 or more. */
    float arrival_radius;
    /* The fewest steps between two searches while its target moves, 1 or more. */
    uint32_t replan_ticks;
    /* How far from its target the floor may be, along each axis. */
    FoundryVec3 target_extent;
    FoundryNavFilter filter;
} FoundryNavAgentDesc;

/* Someone 1.8 metres tall, walking. */
static inline FoundryNavAgentDesc foundry_nav_agent(void)
{
    FoundryNavAgentDesc d;
    d.size = (uint32_t)sizeof d;
    d.radius = 0.3f;
    d.height = 1.8f;
    d.speed = 1.4f;
    d.acceleration = 8.0f;
    d.arrival_radius = 0.25f;
    d.replan_ticks = 15u;
    d.target_extent.x = d.target_extent.z = 0.5f;
    d.target_extent.y = 2.0f;
    d.filter.areas = 0;
    d.filter.area_count = 0u;
    d.filter.excluded_links = 0u;
    return d;
}

/* No target. */
#define FOUNDRY_NAV_AGENT_IDLE 0u
#define FOUNDRY_NAV_AGENT_WALKING 1u
#define FOUNDRY_NAV_AGENT_ON_LINK 2u
/* At its target, or as near as could be reached. */
#define FOUNDRY_NAV_AGENT_ARRIVED 3u
/* Trying, and barely moving. */
#define FOUNDRY_NAV_AGENT_BLOCKED 4u
/* On no floor of this mesh. It asks for nothing until nav_crowd_place finds some. */
#define FOUNDRY_NAV_AGENT_OFF_MESH 5u

/* 52 bytes. Set `size` before the call. */
typedef struct FoundryNavWish {
    uint32_t size;
    /* FOUNDRY_NAV_AGENT_*. */
    uint32_t state;
    /* How far to move this tick. */
    FoundryVec3 displacement;
    /* Crossing a jump, a drop or a ladder, through the air: set your body there and do not sweep
     * it. nav_crowd_place is ignored meanwhile. */
    FoundryBool on_link;
    /* Its path gets to its target. */
    FoundryBool complete;
    uint8_t reserved[2];
    /* Its feet, once moved. */
    FoundryVec3 position;
    FoundryVec3 velocity;
    /* How much of a link is crossed, 0 to 1. */
    float link_t;
} FoundryNavWish;

/* 48 bytes. Set `size` before the call. */
typedef struct FoundryNavCrowdReport {
    uint32_t size;
    uint32_t agents;
    /* By FOUNDRY_NAV_AGENT_*. */
    uint32_t agents_in[6];
    uint32_t searches_last_step;
    uint32_t searches_most;
    uint64_t searches_total;
} FoundryNavCrowdReport;

/* == Animation (v10) ================================================================== */

/*
 * A figure is an entity with a foundry:animator component, and what draws it is an instance that
 * follows the entity. The animator is the world's: it is saved, and it is what a tick plays, before
 * your systems run. The instance is yours, and is not saved.
 */

#define FOUNDRY_ANIMATOR_MAX_LAYERS 3u
#define FOUNDRY_ANIMATOR_MAX_LEGS 4u

/* From the clip's start, or its end when played backward. */
#define FOUNDRY_ANIMATOR_RESTART 0u
/* From where it is if it still plays, and otherwise from where the clip before it is. */
#define FOUNDRY_ANIMATOR_KEEP 1u

/* 32 bytes. Start from foundry_animator_play(). */
typedef struct FoundryAnimatorPlay {
    uint32_t size;
    /* FOUNDRY_ANIMATOR_RESTART or FOUNDRY_ANIMATOR_KEEP. */
    uint32_t phase;
    /* A clip or a blend, as the set names it. */
    FoundryStr clip;
    /* Seconds until it is all that shows. Zero cuts. */
    float fade;
    /* Below zero plays backward. At most 16 either way. */
    float speed;
} FoundryAnimatorPlay;

static inline FoundryAnimatorPlay foundry_animator_play(void)
{
    FoundryAnimatorPlay d;
    d.size = (uint32_t)sizeof d;
    d.phase = FOUNDRY_ANIMATOR_RESTART;
    d.clip.ptr = 0;
    d.clip.len = 0u;
    d.fade = 0.0f;
    d.speed = 1.0f;
    return d;
}

/* 80 bytes. Set `size` before the call. */
typedef struct FoundryAnimatorState {
    uint32_t size;
    /* How many its machine has, or 1. Zero, as all below but the IDs, unless `resolved`. */
    uint32_t layers;
    FoundryContentId set;
    /* Zero for none. */
    FoundryContentId machine;
    /* The layer's newest clip. */
    FoundryStr clip;
    /* Its machine's state. Empty with no machine, and before the first tick. */
    FoundryStr state;
    /* Ticks in that state. */
    uint64_t ticks;
    /* How far through the clip it is, 0 to 1. */
    float fraction;
    float speed;
    /* How much of the layer shows, 0 to 1. */
    float weight;
    /* Its set and machine build. Otherwise it stands still, and plays on once they do. */
    FoundryBool resolved;
    /* The clip does not loop, and is at its end. */
    FoundryBool finished;
    uint8_t reserved[2];
} FoundryAnimatorState;

/* 20 bytes. Set `size` before the call. */
typedef struct FoundryRootMotion {
    uint32_t size;
    /* In the figure's own frame as the tick began: turn it by the way it faced. */
    FoundryVec3 translation;
    /* Radians about up. */
    float yaw;
} FoundryRootMotion;

/* 28 bytes. A ray in the world. */
typedef struct FoundryFootProbe {
    FoundryVec3 origin;
    FoundryVec3 direction;
    float distance;
} FoundryFootProbe;

/* 28 bytes. */
typedef struct FoundryFootGround {
    /* In the world. The normal need not be a unit. Neither is read without a hit. */
    FoundryVec3 point;
    FoundryVec3 normal;
    /* False for a leg over nothing, which is left as its clip has it. */
    FoundryBool hit;
    uint8_t reserved[3];
} FoundryFootGround;

/* == Sound, the mix and music (v10) =================================================== */

/*
 * A sound you start is yours, and stops when your mod goes. The mix and the music are everybody's:
 * they need FOUNDRY_GRANT_MIX and FOUNDRY_GRANT_MUSIC, and the hold on each. What you set there
 * stands beside what the game sets, so the player's volumes still count, and all of it is undone
 * when your hold ends.
 *
 * Times are frames of audio_clock, which moves with the audio device and not with ticks. Whatever
 * follows it is FOUNDRY_ERR_REFUSED in a system. A system may start a sound and change one, but a
 * sound may end at any moment, so decide nothing there by what these calls answer.
 */

/* As the sound's record says. */
#define FOUNDRY_AUDIO_PRIORITY_DEFAULT (-1)

/* A voice is as loud as its gain times its envelope: one for how loud it is meant to be, the other
 * for coming and going. */
#define FOUNDRY_FADE_ENVELOPE 0u
#define FOUNDRY_FADE_GAIN 1u

#define FOUNDRY_FADE_LINEAR 0u
/* Two sounds that cross by this keep one loudness. */
#define FOUNDRY_FADE_EQUAL_POWER 1u

/* 16 bytes. Set `size` before the call, as in each below that a call fills. */
typedef struct FoundryAudioClock {
    uint32_t size;
    /* Frames in a second. */
    uint32_t rate;
    /* Where the next buffer begins. */
    uint64_t frame;
} FoundryAudioClock;

/* 24 bytes. */
typedef struct FoundrySoundInfo {
    uint32_t size;
    /* Decoded as it plays: start it a second ahead for a start on its frame. */
    FoundryBool streamed;
    /* Its record gives a region to loop. */
    FoundryBool loops;
    uint8_t reserved[2];
    /* How long it lasts on the clock, at a pitch of 1. */
    uint64_t frames;
    /* How long it is in its own frames, which FoundryPlayDesc.start_frame counts. */
    uint64_t source_frames;
} FoundrySoundInfo;

/* 36 bytes. Everybody's sounds, and all but the first and last since the game began. */
typedef struct FoundryAudioReport {
    uint32_t size;
    uint32_t voices;
    /* Voices taken for one of no lower priority, and how many of those had no time to fade. */
    uint32_t stolen;
    uint32_t cut;
    /* Starts whose frame had passed, which began at once. */
    uint32_t late_starts;
    /* Buffers in which a streamed sound was not decoded in time. */
    uint32_t underruns;
    /* Plays on a bus the game's mix does not have, heard on its root. */
    uint32_t misrouted;
    /* Changes refused because too many came at once. */
    uint32_t dropped;
    /* Frames between the clock and what leaves the mix. */
    uint32_t latency;
} FoundryAudioReport;

/* 88 bytes. Start from foundry_play(). */
typedef struct FoundryPlayDesc {
    uint32_t size;
    /* 0 to 255, or FOUNDRY_AUDIO_PRIORITY_DEFAULT. When no voice is free the lowest gives way. */
    int32_t priority;
    FoundryContentId sound;
    /* The clock's frame its first sample lands on. Zero is as soon as it can. */
    uint64_t start_at;
    /* The frame of the sound to begin on. */
    uint64_t start_frame;
    /* A foundry:audio_bus and a foundry:audio_attenuation in place of the sound's. Zero is its own. */
    FoundryContentId bus;
    FoundryContentId attenuation;
    /* 0 to 4. */
    float gain;
    /* -1 left, 1 right. Not read with a position. */
    float pan;
    float pitch;
    /* 0 to 1. Zero for one that audio_voice_fade will bring in. */
    float envelope;
    /* Metres, in the world. Read when `spatial`, as are occlusion and attenuation. */
    FoundryVec3 position;
    /* 0 in the open, 1 fully behind something. */
    float occlusion;
    FoundryBool looping;
    FoundryBool spatial;
    uint8_t reserved[6];
} FoundryPlayDesc;

static inline FoundryPlayDesc foundry_play(FoundryContentId sound)
{
    FoundryPlayDesc d;
    uint32_t i;
    d.size = (uint32_t)sizeof d;
    d.priority = FOUNDRY_AUDIO_PRIORITY_DEFAULT;
    d.sound = sound;
    d.start_at = 0u;
    d.start_frame = 0u;
    d.bus.hash = 0u;
    d.attenuation.hash = 0u;
    d.gain = 1.0f;
    d.pan = 0.0f;
    d.pitch = 1.0f;
    d.envelope = 1.0f;
    d.position.x = 0.0f;
    d.position.y = 0.0f;
    d.position.z = 0.0f;
    d.occlusion = 0.0f;
    d.looping = 0;
    d.spatial = 0;
    for (i = 0u; i < 6u; ++i) d.reserved[i] = 0u;
    return d;
}

/* 16 bytes. */
typedef struct FoundryVoiceState {
    uint32_t size;
    FoundryBool started;
    uint8_t reserved[3];
    /* The frame it started on. Zero until it has. */
    uint64_t started_at;
} FoundryVoiceState;

/* 32 bytes. */
typedef struct FoundryFadeDesc {
    uint32_t size;
    /* FOUNDRY_FADE_ENVELOPE or FOUNDRY_FADE_GAIN. */
    uint32_t what;
    /* The clock's frame it begins on. Zero is as soon as it can. */
    uint64_t at;
    /* How long it takes. Zero sets it at once. */
    uint32_t frames;
    /* 0 to 1 for an envelope, 0 to 4 for a gain. */
    float to;
    /* FOUNDRY_FADE_LINEAR or FOUNDRY_FADE_EQUAL_POWER. A gain's is linear. */
    uint32_t curve;
    /* The voice ends with it. An envelope's only. */
    FoundryBool stop;
    uint8_t reserved[3];
} FoundryFadeDesc;

/* 40 bytes. Metres, in the world. The directions need not be units, but may not be parallel. */
typedef struct FoundryListener {
    uint32_t size;
    FoundryVec3 position;
    FoundryVec3 forward;
    FoundryVec3 up;
} FoundryListener;

/* == Words and panels (v10) =========================================================== */

/*
 * Scalable text, the player's language, and layouts of your own (public-api-v10.md §10).
 *
 * **Which language is chosen is the player's affair and no system's.** Two players of one game read
 * different words, and measure them differently. So text, strings, languages and layouts are all
 * FOUNDRY_ERR_REFUSED in a system.
 */

#define FOUNDRY_ALIGN_LEFT 0
#define FOUNDRY_ALIGN_CENTER 1
#define FOUNDRY_ALIGN_RIGHT 2

/* 32 bytes. Start from foundry_text(). */
typedef struct FoundryTextStyle {
    uint32_t size;
    /* 4 to 256. */
    uint32_t pixel_size;
    /* A foundry:font. What it has no glyph for is drawn from the chosen language's fonts. */
    FoundryContentId font;
    /* Breaks lines at this width, in the units it is drawn in. Zero does not break them. */
    float wrap_width;
    /* FOUNDRY_ALIGN_*, within the wrap width, or within the widest line when there is none. */
    int32_t alignment;
    /* For text whose scale changes from frame to frame: it stays sharp. */
    FoundryBool distance;
    uint8_t reserved[7];
} FoundryTextStyle;

static inline FoundryTextStyle foundry_text(FoundryContentId font, uint32_t pixel_size)
{
    FoundryTextStyle s;
    uint32_t i;
    s.size = (uint32_t)sizeof s;
    s.pixel_size = pixel_size;
    s.font = font;
    s.wrap_width = 0.0f;
    s.alignment = FOUNDRY_ALIGN_LEFT;
    s.distance = 0;
    for (i = 0; i < 7u; i++) s.reserved[i] = 0;
    return s;
}

#define FOUNDRY_ARG_INT 0u
#define FOUNDRY_ARG_FLOAT 1u
#define FOUNDRY_ARG_STRING 2u

/* 56 bytes. What a message names in braces. Start from one of the three below. */
typedef struct FoundryStringArg {
    /* At most 32 bytes. */
    FoundryStr name;
    /* FOUNDRY_ARG_*: which of the three that follow is read. */
    uint32_t kind;
    uint32_t reserved;
    int64_t integer;
    double number;
    FoundryStr text;
} FoundryStringArg;

static inline FoundryStringArg foundry_arg_int(FoundryStr name, int64_t value)
{
    FoundryStringArg a;
    a.name = name;
    a.kind = FOUNDRY_ARG_INT;
    a.reserved = 0u;
    a.integer = value;
    a.number = 0.0;
    a.text.ptr = 0;
    a.text.len = 0u;
    return a;
}

static inline FoundryStringArg foundry_arg_float(FoundryStr name, double value)
{
    FoundryStringArg a = foundry_arg_int(name, 0);
    a.kind = FOUNDRY_ARG_FLOAT;
    a.number = value;
    return a;
}

static inline FoundryStringArg foundry_arg_string(FoundryStr name, FoundryStr value)
{
    FoundryStringArg a = foundry_arg_int(name, 0);
    a.kind = FOUNDRY_ARG_STRING;
    a.text = value;
    return a;
}

/* 40 bytes. Set `size` before the call. */
typedef struct FoundryLocale {
    uint32_t size;
    FoundryBool chosen;
    uint8_t reserved[3];
    /* "pl", and what its speakers call it. Borrowed. */
    FoundryStr tag;
    FoundryStr name;
} FoundryLocale;

/*
 * A foundry:ui_layout, run by you each frame. Begin it, give its nodes what they show, run it, and
 * ask what the player did:
 *
 *     api->ui_screen_begin(screen);
 *     api->ui_screen_value(screen, volume, FOUNDRY_UI_EVERY_ITEM, settings.volume);
 *     api->ui_screen_run(screen);
 *     api->ui_screen_changed(screen, volume, &change);
 *     if (change.changed) settings.volume = change.value;
 *
 * **Nodes go by name,** since a layout is content that another mod may replace. A name it lacks is
 * FOUNDRY_OK and does nothing: ui_screen_report counts those.
 *
 * **What you give is copied.** Nothing of yours is written, and a change is yours to keep: give the
 * old value again next frame and the widget goes back to it.
 */
typedef struct FoundryUiScreen { uint64_t bits; } FoundryUiScreen;

/* For `item`, when the node is in no repeat, or for all the repeat's items that are given none of
 * their own. */
#define FOUNDRY_UI_EVERY_ITEM 0xFFFFFFFFu

/* 16 bytes. Set `size` before the call. */
typedef struct FoundryUiChange {
    uint32_t size;
    FoundryBool changed;
    /* To what, by the node's kind: a checkbox, a slider, or one of several. */
    FoundryBool checked;
    uint8_t reserved[2];
    float value;
    uint32_t choice;
} FoundryUiChange;

/* 40 bytes. Set `size` before the call. */
typedef struct FoundryUiScreenReport {
    uint32_t size;
    /* What the layout's nodes needed and were not given, and what you gave that no node uses. */
    uint32_t missing;
    uint32_t unused;
    /* Nodes too narrow for their words, which a longer language shows first; the worst of them,
     * borrowed, and by how much. */
    uint32_t overflowing;
    FoundryStr widest;
    float widest_by;
    uint32_t reserved;
} FoundryUiScreenReport;

/* 36 bytes. Start from foundry_ui_text(). */
typedef struct FoundryUiTextOptions {
    uint32_t size;
    /* FOUNDRY_ALIGN_*. */
    int32_t alignment;
    /* Breaks lines at this width. Zero is the region's own. */
    float width;
    /* Above 0, times the style's. */
    float scale;
    /* In place of the style's, when `has_color`. */
    FoundryUiColor color;
    FoundryBool has_color;
    /* As FoundryTextStyle's. */
    FoundryBool distance;
    uint8_t reserved[2];
} FoundryUiTextOptions;

static inline FoundryUiTextOptions foundry_ui_text(void)
{
    FoundryUiTextOptions o;
    o.size = (uint32_t)sizeof o;
    o.alignment = FOUNDRY_ALIGN_LEFT;
    o.width = 0.0f;
    o.scale = 1.0f;
    o.color.r = o.color.g = o.color.b = o.color.a = 1.0f;
    o.has_color = 0;
    o.distance = 0;
    o.reserved[0] = o.reserved[1] = 0;
    return o;
}

#define FOUNDRY_UI_AXIS_VERTICAL 0
#define FOUNDRY_UI_AXIS_HORIZONTAL 1

/* Under its anchor, or to the right of it: on the other side when there is no room. */
#define FOUNDRY_UI_POPUP_BELOW 0
#define FOUNDRY_UI_POPUP_RIGHT 1

#define FOUNDRY_UI_EASE_LINEAR 0
#define FOUNDRY_UI_EASE_OUT_CUBIC 1
#define FOUNDRY_UI_EASE_IN_OUT_CUBIC 2

/* The values `saved` takes. */
#define FOUNDRY_BINDINGS_UNCHANGED 0
/* In the player's file. */
#define FOUNDRY_BINDINGS_SAVED 1
/* In force until the game ends. The file could not be written, or this run may not write it. */
#define FOUNDRY_BINDINGS_THIS_RUN 2

/* 16 bytes. Set `size` before the call. */
typedef struct FoundryBindingChange {
    uint32_t size;
    /* FOUNDRY_BINDINGS_*. */
    int32_t saved;
    /* With FOUNDRY_ERR_ALREADY_EXISTS, the action that reads it. Zero otherwise. */
    FoundryContentId conflict;
} FoundryBindingChange;

/* A binding with the numbers a record's has when it gives none. `source` is a source's name, such as
 * "key.space". */
static inline FoundryBinding foundry_binding(FoundryStr source)
{
    FoundryBinding b;
    int i;
    b.source = source;
    b.axis = FOUNDRY_AXIS_X;
    b.scale = 1.0f;
    b.threshold = 0.5f;
    b.deadzone = 0.15f;
    b.overridden = 0;
    for (i = 0; i < 7; ++i) b.reserved[i] = 0;
    return b;
}

/* The system's own output, followed as it changes, in place of an index. */
#define FOUNDRY_AUDIO_OUTPUT_DEFAULT 0xFFFFFFFFu

/* v9 unchanged followed by 152 calls; version=10, size=sizeof(FoundryApi_v10). */
typedef struct FoundryApi_v10 {
    /* Always 10, and `sizeof(FoundryApi_v10)` as the host built it. Both are redundant with
     * `get_api`, and both are here for the case the query cannot reach: a crash dump on a
     * player's machine, where the one thing worth knowing is whether the mod was built
     * against this header. Eight bytes, and every other answer involves asking the player to
     * reproduce something. */
    uint32_t version;
    uint32_t size;

    /* -- Results and logging ----------------------------------------------------------- */

    /* The name of a result code — "FOUNDRY_ERR_NOT_FOUND" — so a mod can log legibly without
     * shipping its own copy of the table and letting it go stale. Empty for a code this host
     * has never issued, which is the honest answer rather than an invented one. Always
     * available: it needs no subsystem. */
    FoundryStr (*result_name)(FoundryResult result);

    /* Writes one line to the engine's log, tagged with the mod's own scope. Available on a
     * host with no subsystems at all, deliberately: a mod refusing itself has to be able to
     * say why. */
    FoundryResult (*log_write)(FoundryMod self, FoundryLogLevel level, FoundryStr message);

    /* Walks the in-memory log ring, oldest first, from a cursor starting at
     * FOUNDRY_CURSOR_BEGIN. Returns FOUNDRY_END when there is nothing more. */
    FoundryResult (*log_next)(FoundryCursor *cursor, FoundryLogRecord *out);

    /* -- Content identity -------------------------------------------------------------- */

    /* Hashes a `namespace:name` string, validating its shape first — the same validation the
     * content compiler applies, so a string this refuses would never have compiled either.
     * `foundry_content_id` in this header hashes without validating; this is the checked
     * form, and needs no subsystem. */
    FoundryResult (*id_from_string)(FoundryStr text, FoundryContentId *out);

    /* The spelling of an id, borrowed from the package that supplied it. FOUNDRY_ERR_NOT_FOUND
     * when nothing loaded carries that id: a hash cannot be reversed, so an id nobody spells
     * has no name to give. */
    FoundryResult (*id_to_string)(FoundryContentId id, FoundryStr *out);

    /* The same spelling, copied into the caller's buffer, for a mod that needs the bytes past
     * the call. Writes `*needed` with the length whether or not it fitted and returns
     * FOUNDRY_ERR_LIMIT rather than truncating — silent truncation of a name is how a mod
     * ships with a bug nobody can see. `buffer` may be NULL when `capacity` is 0, which is
     * how a caller asks for the length alone. */
    FoundryResult (*id_copy_string)(FoundryContentId id, uint8_t *buffer, uint64_t capacity,
                                    uint64_t *needed);

    /* -- The frame --------------------------------------------------------------------- */

    /* The engine's frame counter, which is what a log line's `frame` stamp lines up with. */
    FoundryResult (*frame_index)(uint64_t *out);

    /* Wall-clock length of the previous frame. **Presentation only.** Simulation time is the
     * tick, never this: a mod that integrates motion against a wall clock has made its own
     * behaviour depend on how fast the machine is. */
    FoundryResult (*frame_delta_ns)(uint64_t *out);

    /* Total simulated time, which is an exact multiple of the tick and is therefore the same
     * number on every machine that ran the same ticks. */
    FoundryResult (*elapsed_ns)(uint64_t *out);

    /* The exact length of one simulation step. Nanoseconds rather than a rate in hertz,
     * because the engine's timestep is an exact rational and a rounded rate would not
     * reproduce it. */
    FoundryResult (*tick_delta_ns)(uint64_t *out);

    /* -- The profiler ------------------------------------------------------------------ */

    /* Opens a named timing span, so a mod's own work appears in the profiler beside the
     * engine's. Strictly nested, and every span a mod opens it must close. */
    FoundryResult (*scope_begin)(FoundryStr name);

    /* Closes the innermost span this mod opened. FOUNDRY_ERR_REFUSED when none is open,
     * rather than closing one the engine or the game opened. */
    FoundryResult (*scope_end)(void);

    /* -- Memory ------------------------------------------------------------------------ */

    /* Opens a named counter in the engine's memory report. The name is copied. */
    FoundryResult (*memory_counter_open)(FoundryMod self, FoundryStr name,
                                         FoundryMemoryCounter *out);

    /* Publishes a mod's own numbers into a counter it opened. */
    FoundryResult (*memory_counter_set)(FoundryMemoryCounter counter,
                                        const FoundryMemoryStats *stats);

    /* -- Content ----------------------------------------------------------------------- */

    /* Bumped whenever content changes under the program — a hot reload, a package added.
     * **The one signal a mod needs**: anything derived from content, including every record
     * handle and every borrowed string, is derived again when this moves. */
    FoundryResult (*content_generation)(uint64_t *out);

    /* The record a content id names, after every package has been merged and every override
     * applied. What a mod gets is the definition that *won*, which is the same one the game
     * sees — there is no privileged view. */
    FoundryResult (*content_find)(FoundryContentId id, FoundryRecord *out);

    /* Every record, in merge order. */
    FoundryResult (*content_next)(FoundryCursor *cursor, FoundryRecord *out);

    /* Every record of one schema, in merge order. How a mod finds "all the items" without
     * knowing what any package called them. */
    FoundryResult (*content_next_of_schema)(FoundrySchemaId schema, FoundryCursor *cursor,
                                            FoundryRecord *out);

    /* -- Reading a record -------------------------------------------------------------- */

    /*
     * A record is read by asking its schema what each field is and then calling the matching
     * reader. That is how a mod reads a record type it has never heard of — including one
     * another mod declared — and it is what the debug overlay's inspector already does.
     *
     * A field a record does not carry answers FOUNDRY_ERR_NOT_FOUND, which is different from
     * a field that is not in the schema at all (FOUNDRY_ERR_INVALID_ARGUMENT) and different
     * again from asking for it with the wrong reader (also INVALID_ARGUMENT). A record
     * written against an older version of its schema answers newer fields with their
     * declared defaults, which is what makes a schema able to grow.
     */

    /* A nested block has no identity of its own — that is what nested means — so `record_id`,
     * `record_name` and `record_package` answer FOUNDRY_ERR_NOT_FOUND for one. */
    FoundryResult (*record_id)(FoundryRecord record, FoundryContentId *out);
    FoundryResult (*record_name)(FoundryRecord record, FoundryStr *out);
    FoundryResult (*record_schema)(FoundryRecord record, FoundrySchemaId *out);
    FoundryResult (*record_package)(FoundryRecord record, FoundryPackage *out);

    FoundryResult (*record_field_count)(FoundryRecord record, uint32_t *out);
    FoundryResult (*record_field_index)(FoundryRecord record, FoundryStr name, uint32_t *out);
    FoundryResult (*record_field_name)(FoundryRecord record, uint32_t field, FoundryStr *out);
    FoundryResult (*record_field_type)(FoundryRecord record, uint32_t field,
                                       FoundryFieldType *out);
    /* Whether the record actually carries a value for the field, as opposed to the field
     * being absent. A missing optional field and a field set to its default are different
     * things, and collapsing them would make "this item drops nothing" and "this item's drop
     * was never specified" indistinguishable. */
    FoundryResult (*record_field_present)(FoundryRecord record, uint32_t field,
                                          FoundryBool *out);

    FoundryResult (*record_get_bool)(FoundryRecord record, uint32_t field, FoundryBool *out);
    /* Every signed integer field, widened. What the file stores is what the schema declared;
     * this is what covers all of them. */
    FoundryResult (*record_get_i64)(FoundryRecord record, uint32_t field, int64_t *out);
    FoundryResult (*record_get_u64)(FoundryRecord record, uint32_t field, uint64_t *out);
    FoundryResult (*record_get_f32)(FoundryRecord record, uint32_t field, float *out);
    /* Borrowed from the package's own bytes, and not NUL-terminated. */
    FoundryResult (*record_get_string)(FoundryRecord record, uint32_t field, FoundryStr *out);
    /* The second of the two calls in `_v1` that copy rather than borrow. Same rules as
     * `id_copy_string`: `needed` is always written, and too small is a refusal. */
    FoundryResult (*record_copy_string)(FoundryRecord record, uint32_t field, uint8_t *buffer,
                                        uint64_t capacity, uint64_t *needed);
    FoundryResult (*record_get_id)(FoundryRecord record, uint32_t field, FoundryContentId *out);

    /* An inline struct, as something that answers the same field calls one level down. This
     * composes to any depth and needs no path language invented for the boundary.
     *
     * The view it hands back is borrowed like everything else here, and it is borrowed from a
     * ring: it stays valid until enough further views have been opened to recycle its slot,
     * and a recycled one answers FOUNDRY_ERR_INVALID_HANDLE rather than reading whatever now
     * sits there. Reading a record never needs more than a few at once. */
    FoundryResult (*record_nested)(FoundryRecord record, uint32_t field, FoundryRecord *out);

    FoundryResult (*record_list_len)(FoundryRecord record, uint32_t field, uint32_t *out);
    FoundryResult (*record_list_get_i64)(FoundryRecord record, uint32_t field, uint32_t index,
                                         int64_t *out);
    FoundryResult (*record_list_get_f32)(FoundryRecord record, uint32_t field, uint32_t index,
                                         float *out);
    FoundryResult (*record_list_get_string)(FoundryRecord record, uint32_t field,
                                            uint32_t index, FoundryStr *out);
    FoundryResult (*record_list_get_id)(FoundryRecord record, uint32_t field, uint32_t index,
                                        FoundryContentId *out);
    FoundryResult (*record_list_nested)(FoundryRecord record, uint32_t field, uint32_t index,
                                        FoundryRecord *out);

    /* -- Packages ---------------------------------------------------------------------- */

    FoundryResult (*package_count)(uint32_t *out);
    /* Every loaded package, **in load order**, which is the order overrides were applied in
     * and therefore the only order worth walking them in. */
    FoundryResult (*package_next)(FoundryCursor *cursor, FoundryPackage *out);
    FoundryResult (*package_find)(FoundryContentId id, FoundryPackage *out);
    FoundryResult (*package_id)(FoundryPackage package, FoundryContentId *out);
    FoundryResult (*package_name)(FoundryPackage package, FoundryStr *out);
    FoundryResult (*package_version)(FoundryPackage package, uint32_t *out);
    /* Position in the load order. Zero is package zero — the engine's own content, loaded
     * through the same path a mod's is. */
    FoundryResult (*package_order)(FoundryPackage package, uint32_t *out);

    /* -- Schemas ----------------------------------------------------------------------- */

    FoundryResult (*schema_count)(uint32_t *out);
    FoundryResult (*schema_next)(FoundryCursor *cursor, FoundrySchema *out);
    FoundryResult (*schema_find)(FoundrySchemaId id, FoundrySchema *out);
    FoundryResult (*schema_id)(FoundrySchema schema, FoundrySchemaId *out);
    FoundryResult (*schema_version)(FoundrySchema schema, uint32_t *out);
    FoundryResult (*schema_field_count)(FoundrySchema schema, uint32_t *out);
    FoundryResult (*schema_field_name)(FoundrySchema schema, uint32_t field, FoundryStr *out);
    FoundryResult (*schema_field_type)(FoundrySchema schema, uint32_t field,
                                       FoundryFieldType *out);

    /* -- Assets ------------------------------------------------------------------------ */

    /* Loads an asset if it is not loaded, and adds a reference either way. **This is the one
     * reference count a mod owns**, and the one thing in `_v1` a mod must balance: an asset
     * acquired and never released stays in memory for the life of the process. */
    FoundryResult (*asset_acquire)(FoundryContentId id, FoundryAsset *out);
    FoundryResult (*asset_release)(FoundryAsset asset);
    /* Finds one already loaded, without acquiring it. */
    FoundryResult (*asset_find)(FoundryContentId id, FoundryAsset *out);
    FoundryResult (*asset_next)(FoundryCursor *cursor, FoundryAsset *out);
    FoundryResult (*asset_content_id)(FoundryAsset asset, FoundryContentId *out);
    FoundryResult (*asset_schema)(FoundryAsset asset, FoundrySchemaId *out);
    /* Zero means evictable, not freed — a real answer to "why is this still in memory". */
    FoundryResult (*asset_refcount)(FoundryAsset asset, uint32_t *out);

    /* -- Scene ------------------------------------------------------------------------- */

    /* Registers the in-memory half of a component whose schema the mod's content package
     * already declared. Registration is startup-only, like the engine's own component types. */
    FoundryResult (*world_register_component)(FoundryMod self,
                                              const FoundryComponentDesc *desc,
                                              FoundryComponentType *out);
    FoundryResult (*world_find_component_type)(FoundrySchemaId schema,
                                               FoundryComponentType *out);
    /* Registered types, in registration order. A changed registry invalidates the cursor. */
    FoundryResult (*world_component_type_next)(FoundryCursor *cursor,
                                                FoundryComponentType *out);
    FoundryResult (*world_component_type_schema)(FoundryComponentType type,
                                                  FoundrySchemaId *out);
    FoundryResult (*world_component_type_name)(FoundryComponentType type, FoundryStr *out);
    FoundryResult (*world_component_type_size)(FoundryComponentType type, uint32_t *out);
    FoundryResult (*world_component_type_alignment)(FoundryComponentType type, uint32_t *out);
    /* How many entities have one — the number a query over this type would visit, not a
     * count of registered types. */
    FoundryResult (*world_component_type_count)(FoundryComponentType type, uint32_t *out);
    /* Whether a save carries it, which is also whether `world_read_component` can show it.
     * False for a type registered through `world_register_component`: raw C storage has no
     * serialized form the engine could invent for it. */
    FoundryResult (*world_component_type_savable)(FoundryComponentType type,
                                                   FoundryBool *out);

    FoundryResult (*world_create_entity)(FoundryEntity *out);
    FoundryResult (*world_destroy_entity)(FoundryEntity entity);
    FoundryResult (*world_contains)(FoundryEntity entity, FoundryBool *out);
    FoundryResult (*world_entity_count)(uint32_t *out);
    /* Live entities, in slot-index order. A structural change invalidates the cursor. */
    FoundryResult (*world_next_entity)(FoundryCursor *cursor, FoundryEntity *out);

    /* `initial` is either NULL with zero size (construct or zero initialize), or exactly
     * the registered component size. Its bytes are copied before this call returns. */
    FoundryResult (*world_add_component)(FoundryEntity entity, FoundryComponentType type,
                                         const void *initial, uint32_t initial_size);
    FoundryResult (*world_remove_component)(FoundryEntity entity, FoundryComponentType type);
    FoundryResult (*world_has_component)(FoundryEntity entity, FoundryComponentType type,
                                         FoundryBool *out);

    FoundryResult (*world_register_system)(FoundryMod self, const FoundrySystemDesc *desc);
    /* Opens a query over one or more component types. The returned cursor names the query
     * until it ends, is recycled, or the world changes shape. A type the world does not
     * know is FOUNDRY_ERR_INVALID_HANDLE rather than a walk that quietly matches nothing.
     *
     * Iteration is driven by the FIRST named type, so name the most selective one first. */
    FoundryResult (*world_query_begin)(const FoundryComponentType *types, uint32_t count,
                                       FoundryCursor *out);
    FoundryResult (*world_query_next)(FoundryCursor *cursor, FoundryEntity *out);

    /* `entity_template` rather than `template`, which is a C++ keyword: this header has to
     * compile as C++ too, and a parameter name is documentation rather than ABI. */
    FoundryResult (*world_spawn)(FoundryContentId entity_template, FoundryEntity *out);
    FoundryResult (*world_spawn_scene)(FoundryContentId scene, uint32_t *out);
    /* Schema-described data for any savable component, read through the type's own
     * serializer rather than by casting its bytes — so it works for a type this build was
     * never compiled against. FOUNDRY_ERR_UNSUPPORTED for a type with no serializer, which
     * today means every type registered through `world_register_component`.
     *
     * The record is borrowed FOR THE CURRENT FRAME ONLY, and is the one borrow at this
     * boundary with that lifetime: it is serialized into the frame arena rather than read
     * out of a loaded package. Using it on a later frame is FOUNDRY_ERR_INVALID_HANDLE. */
    FoundryResult (*world_read_component)(FoundryEntity entity, FoundryComponentType type,
                                          FoundryRecord *out);
    /* The one raw-storage fast path: only the mod that registered `type` receives it, and
     * the pointer is invalid after the next structural world mutation. A marker type — one
     * registered with size zero — yields NULL and a size of zero, which is FOUNDRY_OK. */
    FoundryResult (*world_component_bytes)(FoundryMod self, FoundryEntity entity,
                                           FoundryComponentType type, void **out,
                                           uint32_t *size);

    /* -- Render2d --------------------------------------------------------------------- */

    FoundryResult (*render_texture_of_asset)(FoundryAsset asset, FoundryTexture *out);
    FoundryResult (*render_destroy_texture)(FoundryTexture texture);
    FoundryResult (*render_draw_sprite)(const FoundryRenderSprite *sprite);
    FoundryResult (*render_draw_text)(const FoundryRenderFont *font, FoundryStr text,
                                      const FoundryRenderTextOptions *options);
    FoundryResult (*render_add_view)(const FoundryRenderViewDesc *desc, FoundryView *out);
    FoundryResult (*render_select_view)(FoundryView view);
    FoundryResult (*render_camera_get)(FoundryRenderCamera *out);
    FoundryResult (*render_camera_set)(const FoundryRenderCamera *camera);
    FoundryResult (*render_world_to_screen)(FoundryRenderVec2 world, FoundryRenderVec2 *out);
    FoundryResult (*render_screen_to_world)(FoundryRenderVec2 screen, FoundryRenderVec2 *out);
    FoundryResult (*render_stats)(FoundryRenderStats *out);

    /* -- UI --------------------------------------------------------------------------- */

    FoundryResult (*ui_begin)(const FoundryUiRect *viewport);
    FoundryResult (*ui_end)(void);
    FoundryResult (*ui_push_id)(FoundryUiId id);
    FoundryResult (*ui_pop_id)(void);
    FoundryResult (*ui_begin_panel)(FoundryUiId id, const FoundryUiRect *bounds);
    FoundryResult (*ui_end_panel)(void);
    FoundryResult (*ui_begin_row)(FoundryUiId id, float height);
    FoundryResult (*ui_end_row)(void);
    FoundryResult (*ui_begin_scroll)(FoundryUiId id, const FoundryUiRect *bounds, float content);
    FoundryResult (*ui_end_scroll)(void);
    FoundryResult (*ui_label)(FoundryStr text);
    FoundryResult (*ui_button)(FoundryUiId id, FoundryStr text, FoundryBool *out);
    FoundryResult (*ui_checkbox)(FoundryUiId id, FoundryStr text, FoundryBool *checked,
                                 FoundryBool *changed);
    FoundryResult (*ui_slider)(FoundryUiId id, FoundryStr text, float *value, float min, float max,
                               FoundryBool *changed);
    FoundryResult (*ui_slider_int)(FoundryUiId id, FoundryStr text, int32_t *value, int32_t min,
                                   int32_t max, FoundryBool *changed);
    FoundryResult (*ui_separator)(void);
    FoundryResult (*ui_spacer)(float size);
    FoundryResult (*ui_collapsing_header)(FoundryUiId id, FoundryStr text, FoundryBool *open);
    FoundryResult (*ui_text_field)(FoundryUiId id, uint8_t *buffer, uint64_t capacity,
                                   uint64_t *length, FoundryBool *changed);
    FoundryResult (*ui_plot)(const float *samples, uint64_t count,
                             const FoundryUiPlotOptions *options);
    FoundryResult (*ui_style_get)(FoundryUiStyle *out);
    FoundryResult (*ui_style_set)(const FoundryUiStyle *style);
    FoundryResult (*ui_wants_keyboard)(FoundryBool *out);
    FoundryResult (*ui_wants_pointer)(FoundryBool *out);

    /* -- Audio ------------------------------------------------------------------------ */

    FoundryResult (*audio_play)(FoundryContentId id, float gain, float pan, float pitch,
                                FoundryBool looping, FoundryVoice *out);
    FoundryResult (*audio_stop)(FoundryVoice voice);
    FoundryResult (*audio_set_gain)(FoundryVoice voice, float gain);
    FoundryResult (*audio_set_pan)(FoundryVoice voice, float pan);
    FoundryResult (*audio_set_pitch)(FoundryVoice voice, float pitch);
    FoundryResult (*audio_set_master_gain)(float gain);

    /* -- Physics2d -------------------------------------------------------------------- */

    FoundryResult (*physics_create_body)(const FoundryPhysicsBodyDesc *desc, FoundryBody *out);
    FoundryResult (*physics_destroy_body)(FoundryBody body);
    FoundryResult (*physics_move_body)(FoundryBody body, FoundryPhysicsVec2 motion,
                                       FoundryPhysicsHit *hits, uint32_t capacity,
                                       FoundryPhysicsMoveResult *out);
    FoundryResult (*physics_query_point)(FoundryPhysicsVec2 point, uint32_t mask,
                                         FoundryPhysicsQueryHit *hits, uint32_t capacity,
                                         uint32_t *count, uint32_t *total);
    FoundryResult (*physics_query_aabb)(FoundryPhysicsVec2 min, FoundryPhysicsVec2 max,
                                        uint32_t mask, FoundryPhysicsQueryHit *hits,
                                        uint32_t capacity, uint32_t *count, uint32_t *total);
    FoundryResult (*physics_query_ray)(FoundryPhysicsVec2 from, FoundryPhysicsVec2 to,
                                       uint32_t mask, FoundryPhysicsHit *hits, uint32_t capacity,
                                       uint32_t *count, uint32_t *total);
    FoundryResult (*physics_body_contacts)(FoundryBody body, FoundryPhysicsQueryHit *hits,
                                           uint32_t capacity, uint32_t *count, uint32_t *total);
    /* Copies one `foundry:script` payload made by the host's exact built-in source
     * loader. `needed` and `revision` are required and are written for a valid asset
     * even when capacity is too small; that case returns FOUNDRY_ERR_LIMIT and copies
     * nothing. `(NULL, 0)` is the sizing probe. A successful copy has exactly `needed`
     * bytes and no terminator. Balance the asset reference with `asset_release`.
     *
     * A stale handle is FOUNDRY_ERR_INVALID_HANDLE. Another asset kind or loader is
     * FOUNDRY_ERR_UNSUPPORTED. An absent engine or source loader is
     * FOUNDRY_ERR_UNAVAILABLE. */
    FoundryResult (*script_source_copy)(FoundryAsset asset, uint8_t *buffer,
                                        uint64_t capacity, uint64_t *needed,
                                        uint64_t *revision);

    /* -- Mod management (v3) ---------------------------------------------------------- */

    /*
     * What a player has installed and chosen, answered when the host supplied its mod set.
     * A host that did not answers FOUNDRY_ERR_UNAVAILABLE to every call here.
     *
     * **Nothing here changes the running game.** A selection applies at the next start
     * (ADR-0040): this session keeps the packages it started with, which is what `loaded`
     * reports, while everything named `pending` describes the next start.
     *
     * Every walk's cursor is refused with FOUNDRY_ERR_INVALID_ARGUMENT after a successful
     * change, and every borrowed string lasts until one. Start the walk again.
     */

    /* Every copy of every package found, duplicates included: each folder the host searches,
     * in the host's order, and each folder's packages sorted by file name. */
    FoundryResult (*mods_installed_next)(FoundryCursor *cursor, FoundryModInfo *out);
    /* The player's list, in the player's order, which is the order `mods_move` edits. The
     * next start loads it in this order wherever dependencies allow. */
    FoundryResult (*mods_pending_next)(FoundryCursor *cursor, FoundryModPending *out);
    /* The dependencies of `package`, in its manifest's order. Asked of the copy the next start
     * would load, or of the first copy found when none would. FOUNDRY_ERR_NOT_FOUND when no
     * copy is installed. */
    FoundryResult (*mods_requirement_next)(FoundryContentId package, FoundryCursor *cursor,
                                           FoundryModRequirement *out);
    /* Every record `package` provides that another package in the pending order provides
     * too, sorted by the record's spelling. `package` won when it is `winner`. Nothing, not
     * an error, for a package that would not load. */
    FoundryResult (*mods_conflict_next)(FoundryContentId package, FoundryCursor *cursor,
                                        FoundryModConflict *out);
    /* Every package in the pending order that provides `record`, in load order; the last is
     * the winner. Nothing for a record no package provides. */
    FoundryResult (*mods_provider_next)(FoundryContentId record, FoundryCursor *cursor,
                                        FoundryModProvider *out);
    /* Every profile, by key, including ones whose files cannot be used. */
    FoundryResult (*mods_profile_next)(FoundryCursor *cursor, FoundryModProfile *out);
    FoundryResult (*mods_profile_active)(FoundryModProfileState *out);

    /*
     * Changes. **Each one answers FOUNDRY_ERR_REFUSED unless the host granted writes** when
     * it supplied the set. A host that shows its own mod screen grants them; one without a
     * screen has no reason to. The grant is the host's, made once, and not per mod.
     *
     * Consent to run a package's native code is not here and never will be: it is the
     * player's, given on the host's own screen, and no code can grant it to itself.
     */

    /* Enables a package at the end of the player's list, or removes it from the list. Either
     * is a no-op when already so. A required package is FOUNDRY_ERR_REFUSED, and enabling an
     * id that no installed package or profile has ever named is FOUNDRY_ERR_NOT_FOUND. */
    FoundryResult (*mods_set_enabled)(FoundryContentId id, FoundryBool enabled);
    /* Moves an enabled package to index `to` of the player's list, clamped to its end. Any
     * index is accepted: `pending_position` shows where dependencies let it land.
     * FOUNDRY_ERR_NOT_FOUND when the player has not enabled it. */
    FoundryResult (*mods_move)(FoundryContentId id, uint32_t to);
    /* Discards every pending change, the pending profile included. */
    FoundryResult (*mods_revert)(void);
    /* Writes the pending selection into the pending profile and makes it the one the next
     * start uses. FOUNDRY_ERR_UNAVAILABLE when the host keeps no profiles.
     * FOUNDRY_ERR_INTERNAL when the profile was written but the host could not record that
     * the next start should use it. */
    FoundryResult (*mods_apply)(void);
    /* Profiles. A name is 1 to 64 bytes of UTF-8 without control characters, or
     * FOUNDRY_ERR_INVALID_ARGUMENT. Create and copy write at once, under the smallest
     * unused key, select nothing, and answer FOUNDRY_ERR_LIMIT past 64 profiles. A copy of
     * the pending profile includes its unapplied changes. */
    FoundryResult (*mods_profile_create)(FoundryStr name, uint32_t *out);
    FoundryResult (*mods_profile_copy)(uint32_t source, FoundryStr name, uint32_t *out);
    /* Written at once. */
    FoundryResult (*mods_profile_rename)(uint32_t key, FoundryStr name);
    /* FOUNDRY_ERR_REFUSED for the saved or the pending profile, so the last one never goes. */
    FoundryResult (*mods_profile_delete)(uint32_t key);
    /* Makes `key` the pending profile and its list the pending list, dropping unapplied
     * changes. FOUNDRY_ERR_REFUSED for a profile whose file cannot be used. */
    FoundryResult (*mods_profile_select)(uint32_t key);

    /* -- Content themes and the game widget set (v3) ------------------------------------ */

    /*
     * A theme is content: a `foundry:ui_theme` record naming an atlas, a font, sizes,
     * colours, nine-slice patches and named icons. Any package may override it.
     *
     * Resolving one returns a handle the host owns, with the theme's textures held. There is
     * no release: the host keeps up to 16 at once and lets them all go when
     * `content_generation` moves, after which each handle is FOUNDRY_ERR_INVALID_HANDLE and
     * the theme stack is emptied. Resolve again then; the same id returns the same handle
     * until it does.
     *
     * FOUNDRY_ERR_NOT_FOUND for an id no package provides, and FOUNDRY_ERR_REFUSED for a
     * record of another schema or a theme whose fields fail validation, which the host's log
     * names. FOUNDRY_ERR_REFUSED inside a frame.
     */
    FoundryResult (*ui_theme_resolve)(FoundryContentId id, FoundryTheme *out);
    /* Makes a theme's style and skin the context's for the frames that follow, up to 8
     * deep; `ui_theme_pop` restores what was there. **Only between frames**: one frame is
     * drawn with one font and one atlas, so both answer FOUNDRY_ERR_REFUSED inside one. */
    FoundryResult (*ui_theme_push)(FoundryTheme theme);
    FoundryResult (*ui_theme_pop)(void);
    /* Everything described inside is drawn faded and takes no hover, press or focus, while
     * still keeping the pointer from reaching the game. Nests. `ui_end` closes any left
     * open and answers FOUNDRY_ERR_REFUSED. */
    FoundryResult (*ui_begin_disabled)(void);
    FoundryResult (*ui_end_disabled)(void);
    /* The part of the current region not yet used: `x` and `y` are where the next widget
     * goes. How a caller finds where the rows of a reorder list begin. */
    FoundryResult (*ui_region_remaining)(FoundryUiRect *out);
    /* A row of tabs. `*selected` is the tab drawn selected on the way in, below `count`, and
     * the one to draw next frame on the way out. At most 256. A tab's identity is `id` and
     * its index, never its label. */
    FoundryResult (*ui_tabs)(FoundryUiId id, const FoundryStr *labels, uint32_t count,
                             uint32_t *selected);
    /* A full-width row that knows whether it is selected. `*clicked` on a completed click. */
    FoundryResult (*ui_selectable)(FoundryUiId id, FoundryStr text, FoundryBool selected,
                                   FoundryBool *clicked);
    /* Reorder grips over `count` rows the caller has already described in a vertical
     * region, each one line high and separated by the style's spacing. `bounds` covers them
     * all, from where the first began. Dragging a grip draws an insertion line, may leave the
     * list, and completes a move on release. */
    FoundryResult (*ui_reorder_list)(FoundryUiId id, const FoundryUiRect *bounds,
                                     uint32_t count, FoundryUiReorderMove *out);
    /* A button that moves row `index` of `count` one way. It draws disabled, and never
     * completes a move, when that move is impossible. */
    FoundryResult (*ui_reorder_button)(FoundryUiId id, FoundryStr text, uint32_t index,
                                       uint32_t count, FoundryUiReorderDirection direction,
                                       FoundryUiReorderMove *out);
    /* The pushed theme's icon called `name`, drawn at `size`. `*found` is false for a name
     * the theme lacks, and the space is kept anyway, so an absent optional icon moves no
     * column after it. Both icon and image answer FOUNDRY_ERR_REFUSED in a frame with no
     * theme pushed around it: an atlas is only ever the pushed theme's. */
    FoundryResult (*ui_icon)(FoundryStr name, FoundryUiVec2 size, FoundryUiColor tint,
                             FoundryBool *found);
    /* A region of the pushed theme's atlas, drawn at `size`. */
    FoundryResult (*ui_image)(const FoundryUiImageSource *source, FoundryUiVec2 size,
                              FoundryUiColor tint);

    /* -- Authoring: workspaces (v4, ADR-0042) ------------------------------------------ */

    /* The workspaces this host granted, in a stable order. Nothing here opens one: a
     * workspace is a directory the application decided to grant, and a client that could
     * name a path would be a client with a private path into the filesystem. */
    FoundryResult (*author_workspace_next)(FoundryCursor *cursor, FoundryWorkspace *out);
    FoundryResult (*author_workspace_info)(FoundryWorkspace workspace,
                                           FoundryAuthorWorkspaceInfo *out);
    FoundryResult (*author_workspace_revision)(FoundryWorkspace workspace, uint64_t *out);
    /* The bounds this workspace was configured with, so a FOUNDRY_ERR_LIMIT can be
     * explained rather than guessed at. */
    FoundryResult (*author_workspace_limits)(FoundryWorkspace workspace,
                                             FoundryAuthorLimits *out);

    /* -- Authoring: documents ---------------------------------------------------------- */

    FoundryResult (*author_document_next)(FoundryWorkspace workspace, FoundryCursor *cursor,
                                          FoundryDocument *out);
    FoundryResult (*author_document_info)(FoundryDocument document,
                                          FoundryAuthorDocumentInfo *out);
    /* A new `.fdt` file, named relative to the package root, in a directory that already
     * exists. It lives in memory until a save publishes it. */
    FoundryResult (*author_document_create)(FoundryWorkspace workspace,
                                            uint64_t expected_revision, FoundryStr path,
                                            FoundryDocument *out);
    /* Adopt the bytes on disk. Refused while the draft is dirty: discard first, which is a
     * separate deliberate action. Both answer FOUNDRY_OK with the unchanged revision when
     * there was nothing to do. */
    FoundryResult (*author_document_refresh)(FoundryDocument document,
                                             uint64_t expected_revision, uint64_t *revision);
    /* Restore the last saved baseline and clear the history, as one revisioned action. */
    FoundryResult (*author_document_discard)(FoundryDocument document,
                                             uint64_t expected_revision, uint64_t *revision);
    FoundryResult (*author_document_copy_source)(FoundryDocument document, uint8_t *buffer,
                                                 uint64_t capacity, uint64_t *needed);

    /* -- Authoring: the schema tree ---------------------------------------------------- */

    /* Every schema an author may write in this package, by the spelling that goes in the
     * file: the engine's own, every dependency's, and every one this package declares. */
    FoundryResult (*author_schema_next)(FoundryWorkspace workspace, FoundryCursor *cursor,
                                        FoundrySchemaNode *out);
    FoundryResult (*author_schema_find)(FoundryWorkspace workspace, FoundryStr name,
                                        FoundrySchemaNode *out);
    FoundryResult (*author_schema_node_info)(FoundrySchemaNode node,
                                             FoundryAuthorSchemaNodeInfo *out);
    /* One field of a schema or of a nested block, or — for a list — its element type,
     * which is its one child. */
    FoundryResult (*author_schema_node_child)(FoundrySchemaNode node, uint32_t index,
                                              FoundrySchemaNode *out);
    /* The declared default as a traversable value, or FOUNDRY_ERR_NOT_FOUND. */
    FoundryResult (*author_schema_node_default)(FoundrySchemaNode node,
                                                FoundrySourceNode *out);

    /* -- Authoring: the source, dependency and preview trees --------------------------- */

    /* The record definitions written in this document. An imported record belongs to the
     * file it was written in and is walked there. */
    FoundryResult (*author_record_next)(FoundryDocument document, FoundryCursor *cursor,
                                        FoundrySourceNode *out);
    FoundryResult (*author_dependency_next)(FoundryWorkspace workspace, FoundryCursor *cursor,
                                            FoundryAuthorPackageInfo *out);
    FoundryResult (*author_dependency_record_next)(FoundryWorkspace workspace,
                                                   uint32_t package, FoundryCursor *cursor,
                                                   FoundrySourceNode *out);
    /* The records the last preview activation published, read through the same node calls
     * as a draft. FOUNDRY_ERR_UNAVAILABLE without a preview grant, FOUNDRY_ERR_NOT_FOUND
     * before anything has been activated. */
    FoundryResult (*author_preview_record_next)(FoundryWorkspace workspace,
                                                FoundryCursor *cursor,
                                                FoundrySourceNode *out);
    FoundryResult (*author_node_info)(FoundrySourceNode node, FoundryAuthorNodeInfo *out);
    FoundryResult (*author_node_child)(FoundrySourceNode node, uint32_t index,
                                       FoundrySourceNode *out);
    FoundryResult (*author_node_field)(FoundrySourceNode node, FoundryStr name,
                                       FoundrySourceNode *out);
    /* The exact value, as text plus its declared type. FOUNDRY_ERR_UNSUPPORTED for a
     * container, which `author_node_info` already describes. */
    FoundryResult (*author_node_scalar)(FoundrySourceNode node, FoundryAuthorValue *out);
    /* The same text, into the caller's buffer: what to use rather than keeping a borrow. */
    FoundryResult (*author_node_copy_text)(FoundrySourceNode node, uint8_t *buffer,
                                           uint64_t capacity, uint64_t *needed);

    /* -- Authoring: commands ----------------------------------------------------------- */

    /*
     * Every command carries the revision the caller believes it is editing, and a stale one
     * is FOUNDRY_ERR_REFUSED with nothing changed. Each is atomic in memory: a failure
     * leaves the old bytes, the old revision and the whole history intact.
     *
     * Each also invalidates **every** outstanding node handle, including ones it did not
     * touch, because a node is a position in a parse and the command replaced the parse.
     */
    FoundryResult (*author_record_create)(FoundryDocument document, uint64_t expected_revision,
                                          FoundryStr schema, FoundryStr id,
                                          FoundryAuthorEdit *out);
    FoundryResult (*author_record_duplicate)(FoundrySourceNode record,
                                             FoundryDocument destination,
                                             uint64_t expected_revision, FoundryStr id,
                                             FoundryAuthorEdit *out);
    /* A whole-record override of a read-only dependency definition, copied exactly. A
     * future upstream field is not merged into it later; the client says so. */
    FoundryResult (*author_record_override)(FoundrySourceNode dependency_record,
                                            FoundryDocument destination,
                                            uint64_t expected_revision,
                                            FoundryAuthorEdit *out);
    FoundryResult (*author_record_delete)(FoundrySourceNode record, uint64_t expected_revision,
                                          FoundryAuthorEdit *out);
    FoundryResult (*author_value_set)(FoundrySourceNode node, uint64_t expected_revision,
                                      const FoundryAuthorValue *value, FoundryAuthorEdit *out);
    FoundryResult (*author_value_unset)(FoundrySourceNode node, uint64_t expected_revision,
                                        FoundryAuthorEdit *out);
    FoundryResult (*author_list_insert)(FoundrySourceNode list, uint64_t expected_revision,
                                        uint32_t index, const FoundryAuthorValue *value,
                                        FoundryAuthorEdit *out);
    FoundryResult (*author_list_remove)(FoundrySourceNode list, uint64_t expected_revision,
                                        uint32_t index, FoundryAuthorEdit *out);
    FoundryResult (*author_list_move)(FoundrySourceNode list, uint64_t expected_revision,
                                      uint32_t from, uint32_t to, FoundryAuthorEdit *out);
    FoundryResult (*author_undo)(FoundryWorkspace workspace, uint64_t expected_revision,
                                 FoundryAuthorEdit *out);
    FoundryResult (*author_redo)(FoundryWorkspace workspace, uint64_t expected_revision,
                                 FoundryAuthorEdit *out);

    /* -- Authoring: persistence -------------------------------------------------------- */

    /* One file, published atomically. `durable` and `outcome` are separate answers: a
     * publication that succeeded with weaker crash durability is not a failure. */
    FoundryResult (*author_save_document)(FoundryDocument document, uint64_t expected_revision,
                                          FoundryAuthorSaveResult *out);
    /* Every dirty file, in stable relative-name order, stopping at the first failure. */
    FoundryResult (*author_save_all)(FoundryWorkspace workspace, uint64_t expected_revision,
                                     FoundryAuthorSaveAll *out);
    /* What the last save-all did, file by file. */
    FoundryResult (*author_save_entry_next)(FoundryWorkspace workspace, FoundryCursor *cursor,
                                            FoundryAuthorSaveEntry *out);

    /* -- Authoring: diagnostics -------------------------------------------------------- */

    /* Compile the current drafts without keeping anything. The diagnostics are the answer;
     * the result code says only whether the attempt could be made. */
    FoundryResult (*author_validate)(FoundryWorkspace workspace, uint64_t expected_revision);
    /* The last operation's diagnostic snapshot, readable until the next operation replaces
     * it. Nothing here requires scraping a log. */
    FoundryResult (*author_diagnostic_next)(FoundryWorkspace workspace, FoundryCursor *cursor,
                                            FoundryAuthorDiagnostic *out);

    /* -- Authoring: products ----------------------------------------------------------- */

    /* Compile the **saved** bytes into a private candidate. Refused while any document is
     * dirty or has changed on disk. A successful build is kept until it is released. */
    FoundryResult (*author_build)(FoundryWorkspace workspace, uint64_t expected_revision,
                                  FoundryBuild *out);
    FoundryResult (*author_build_info)(FoundryBuild build, FoundryAuthorBuildInfo *out);
    /* Refused while a preview is holding this build: releasing deletes the files the
     * loaded content is reading. */
    FoundryResult (*author_build_release)(FoundryBuild build);
    FoundryResult (*author_export_next)(FoundryWorkspace workspace, FoundryCursor *cursor,
                                        FoundryAuthorExportInfo *out);
    /* Write a build to one of the destinations the host configured, by its number. Files
     * are replaced one at a time and `*written` says how many were, so a partial
     * publication is reported rather than implied. */
    FoundryResult (*author_build_export)(FoundryBuild build, uint32_t destination,
                                         uint32_t *written);
    /* Ask the host to make this build the loaded content. FOUNDRY_ERR_UNAVAILABLE where the
     * host granted no preview; FOUNDRY_ERR_REFUSED when it declined, in which case whatever
     * was loaded before still is. */
    FoundryResult (*author_preview_activate)(FoundryBuild build);
    FoundryResult (*author_preview_info)(FoundryWorkspace workspace,
                                         FoundryAuthorPreviewInfo *out);

    /* -- Networking: grants (v5) ------------------------------------------------------- */

    /*
     * Every call answers FOUNDRY_ERR_UNAVAILABLE where the host supplied no network service,
     * and FOUNDRY_ERR_REFUSED for a grant the host did not publish, or any handle into a
     * session on one. Pumping is the host's: nothing here waits or does network work.
     */

    /* The grants this host published, in the order it gave them. */
    FoundryResult (*net_grant_next)(FoundryCursor *cursor, FoundryNetGrantInfo *out);

    /* -- Networking: sessions ---------------------------------------------------------- */

    /* A session by grant, at most one per grant. FOUNDRY_ERR_NOT_FOUND for a grant the
     * service does not hold. */
    FoundryResult (*net_session_create)(FoundryContentId grant, FoundryNetSession *out);
    /* Ends it now: its listener, every peer and every event still queued for it. */
    FoundryResult (*net_session_close)(FoundryNetSession session);
    FoundryResult (*net_session_info)(FoundryNetSession session, FoundryNetSessionInfo *out);

    /* -- Networking: channels ---------------------------------------------------------- */

    /* While the session is configuring. Unique, bounded, and at most one latest-state
     * channel, which must run server to client. */
    FoundryResult (*net_channel_register)(FoundryNetSession session,
                                          const FoundryNetChannelDesc *desc);
    /* In registration order while configuring; in id order once frozen. */
    FoundryResult (*net_channel_next)(FoundryNetSession session, FoundryCursor *cursor,
                                      FoundryNetChannelDesc *out);

    /* -- Networking: starting ---------------------------------------------------------- */

    /* A server session listens at its grant's endpoint, freezing its channels. */
    FoundryResult (*net_session_listen)(FoundryNetSession session);
    /* A client session connects to its grant's server. It may connect again once its last
     * connection has ended, as a fresh participant. */
    FoundryResult (*net_session_connect)(FoundryNetSession session, FoundryNetPeer *out);

    /* -- Networking: peers ------------------------------------------------------------- */

    /* A session's peers in slot order. A connection added or removed during the walk makes
     * the cursor FOUNDRY_ERR_INVALID_ARGUMENT; begin again. */
    FoundryResult (*net_peer_next)(FoundryNetSession session, FoundryCursor *cursor,
                                   FoundryNetPeer *out);
    FoundryResult (*net_peer_info)(FoundryNetPeer peer, FoundryNetPeerInfo *out);
    /* `reason` is a FOUNDRY_NET_DISCONNECT_ value, told to the peer if it can still be. */
    FoundryResult (*net_peer_disconnect)(FoundryNetPeer peer, int32_t reason);

    /* -- Networking: events and statistics --------------------------------------------- */

    /* The oldest event of a published session; FOUNDRY_END when there is none. Every
     * connection's events were reserved when it could first produce them, so none is
     * dropped — and a consumer that stops reading them stops new peers being admitted. */
    FoundryResult (*net_event_next)(FoundryNetEvent *out);
    FoundryResult (*net_stats)(FoundryNetStats *out);

    /* -- Networking: initial state ----------------------------------------------------- */

    /* A server sends a synchronizing peer its one complete baseline, stamped with the tick
     * it describes, on the session's latest-state channel. Never replaced. */
    FoundryResult (*net_baseline_send)(FoundryNetPeer peer, uint64_t tick, const void *bytes,
                                       uint32_t size);
    /* A client acknowledges the baseline it took and applied, by the sequence and tick its
     * delivery named. Only this activates the peer. */
    FoundryResult (*net_baseline_acknowledge)(FoundryNetPeer peer, uint64_t sequence,
                                              uint64_t tick);

    /* -- Networking: sending ----------------------------------------------------------- */

    /* A server publishes a peer's newest complete state, copied. It replaces one not yet
     * sent, waits behind the baseline until activation, and may not go back in ticks. */
    FoundryResult (*net_state_publish)(FoundryNetPeer peer, uint64_t tick, const void *bytes,
                                       uint32_t size);
    /* A reliable message to an active peer, copied: from a client, a command. `*number`
     * counts from 1 on this connection. FOUNDRY_ERR_LIMIT when the queue is full; an
     * accepted message is never dropped, and is not proof the other side applied it. */
    FoundryResult (*net_command_send)(FoundryNetPeer peer, FoundryContentId channel,
                                      const void *bytes, uint32_t size, uint64_t *number);

    /* -- Networking: receiving --------------------------------------------------------- */

    /* What a client would take next, or FOUNDRY_END. FOUNDRY_ERR_REFUSED on a server,
     * whose commands arrive only as admitted batches. */
    FoundryResult (*net_delivery_next)(FoundryNetPeer peer, FoundryNetDelivery *out);
    /* Takes it, copying its payload. `*needed` is always set; a short buffer is
     * FOUNDRY_ERR_LIMIT and takes nothing. */
    FoundryResult (*net_delivery_take)(FoundryNetPeer peer, uint8_t *buffer, uint64_t capacity,
                                       uint64_t *needed, FoundryNetDelivery *out);

    /* -- Networking: admission --------------------------------------------------------- */

    /* Freezes a server session's commands for `tick`, which strictly increases, replacing
     * the previous batch: at most the per-peer budget from each active peer, ordered by
     * participant and then number. What is left waits for a later tick. */
    FoundryResult (*net_batch_admit)(FoundryNetSession session, uint64_t tick, uint32_t *count);
    FoundryResult (*net_batch_command)(FoundryNetSession session, uint32_t index,
                                       FoundryNetCommand *out);
    FoundryResult (*net_batch_copy)(FoundryNetSession session, uint32_t index, uint8_t *buffer,
                                    uint64_t capacity, uint64_t *needed);

    FoundryResult (*render3d_instance_create)(FoundryMod self, FoundryContentId model, const FoundryMat4 * world, FoundryInstance * out);
    FoundryResult (*render3d_instance_destroy)(FoundryInstance instance);
    FoundryResult (*render3d_instance_set_world)(FoundryInstance instance, const FoundryMat4 * world);
    FoundryResult (*render3d_instance_set_material)(FoundryInstance instance, uint32_t slot, FoundryContentId material);
    FoundryResult (*render3d_instance_set_visible)(FoundryInstance instance, FoundryBool visible);
    FoundryResult (*render3d_light_create)(FoundryMod self, const FoundryLight3D * light, FoundryLight * out);
    FoundryResult (*render3d_light_set)(FoundryLight light, const FoundryLight3D * value);
    FoundryResult (*render3d_light_destroy)(FoundryLight light);
    FoundryResult (*render3d_camera_get)(FoundryCamera3D * out);
    FoundryResult (*world_transform_get)(FoundryEntity entity, FoundryTransform * out);
    FoundryResult (*world_transform_set)(FoundryEntity entity, const FoundryTransform * value);
    FoundryResult (*world_parent_get)(FoundryEntity entity, FoundryEntity * out);
    FoundryResult (*world_parent_set)(FoundryEntity entity, FoundryEntity parent, int32_t mode);
    FoundryResult (*world_world_transform)(FoundryEntity entity, FoundryMat4 * out);
    FoundryResult (*physics3d_raycast)(FoundryVec3 origin, FoundryVec3 direction, float max_distance, const FoundryFilter3D * filter, FoundryRayHit3D * out, FoundryBool * hit);
    FoundryResult (*physics3d_shape_cast)(const FoundryShape3D * shape, const FoundryPose3D * pose, FoundryVec3 displacement, const FoundryFilter3D * filter, FoundryHit3D * out, FoundryBool * hit);
    FoundryResult (*physics3d_overlap)(const FoundryShape3D * shape, const FoundryPose3D * pose, const FoundryFilter3D * filter, FoundryOverlap3D * out, uint32_t capacity, uint32_t * count, uint32_t * total);
    FoundryResult (*physics3d_body_create)(FoundryMod self, const FoundryBody3DDesc * desc, FoundryBody3D * out);
    FoundryResult (*physics3d_body_destroy)(FoundryBody3D body);
    FoundryResult (*physics3d_body_set_pose)(FoundryBody3D body, const FoundryPose3D * pose);
    FoundryResult (*physics3d_body_set_filter)(FoundryBody3D body, uint32_t layer, uint32_t mask);
    FoundryResult (*physics3d_body_get)(FoundryBody3D body, FoundryBody3DDesc * out);
    FoundryResult (*physics3d_character_create)(FoundryMod self, const FoundryCharacterConfig * config, FoundryVec3 feet, uint64_t user, FoundryCharacter * out);
    FoundryResult (*physics3d_character_destroy)(FoundryCharacter character);
    FoundryResult (*physics3d_character_move)(FoundryCharacter character, FoundryVec3 displacement, FoundryCharacterMove * out);
    FoundryResult (*physics3d_character_set_feet)(FoundryCharacter character, FoundryVec3 feet);
    FoundryResult (*physics3d_character_feet)(FoundryCharacter character, FoundryVec3 * out);
    FoundryResult (*physics3d_character_body)(FoundryCharacter character, FoundryBody3D * out);

    /* -- Authoring: background jobs (v7) ------------------------------------------------ */

    /* Start a validate or build (FoundryAuthorJobKind). Refuses exactly what author_validate
     * and author_build refuse, and FOUNDRY_ERR_REFUSED while this workspace has a job. */
    FoundryResult (*author_job_start)(FoundryWorkspace workspace, uint32_t kind,
                                      uint64_t expected_revision, FoundryAuthorJob *out);
    /* Pending until the compile returns; then the result, the same at every later poll. */
    FoundryResult (*author_job_poll)(FoundryAuthorJob job, FoundryAuthorJobStatus *out);
    /* Forget a finished job, or cancel a pending one: its handle stops resolving at once,
     * and a cancelled build's candidate is removed once its compile has returned. A
     * succeeded build is not released by this. */
    FoundryResult (*author_job_release)(FoundryAuthorJob job);

    /* -- Input (v8) ------------------------------------------------------------------- */

    /* Every call here answers the step's tick view inside a system's callback and the frame's
     * view anywhere else (ADR-0090). Each is read-only, and each answers
     * FOUNDRY_ERR_UNAVAILABLE on a host that supplied no input. */

    /* Keys held, pressed and released as bit sets by FoundryKey number, the modifiers and
     * whether the window has focus. */
    FoundryResult (*input_keyboard)(FoundryKeyboardState *out);
    /* A key's number from its stable name ("left_shift"); FOUNDRY_ERR_NOT_FOUND for a name
     * this build does not know. */
    FoundryResult (*input_key_from_name)(FoundryStr name, uint32_t *out);
    /* A key's stable name, in static storage. FOUNDRY_ERR_INVALID_ARGUMENT for a number past
     * the last key. */
    FoundryResult (*input_key_name)(uint32_t key, FoundryStr *out);
    /* What the player's layout prints on the key in that position: "A" for FOUNDRY_KEY_Q on
     * AZERTY. Presentation only; bind by number or name. Empty for FOUNDRY_KEY_UNKNOWN.
     * Borrowed until the next input_key_label. */
    FoundryResult (*input_key_label)(uint32_t key, FoundryStr *out);
    /* Positions, motion in its unit, the wheel, buttons and whether the pointer is captured. */
    FoundryResult (*input_mouse)(FoundryMouseState *out);
    /* How many gamepad slots there are: 4 today. Asked, never assumed. */
    FoundryResult (*input_gamepad_slots)(uint32_t *out);
    /* One slot. FOUNDRY_ERR_INVALID_ARGUMENT for a slot past the count. An empty slot answers
     * FOUNDRY_OK with `connected` 0. */
    FoundryResult (*input_gamepad)(uint32_t slot, FoundryGamepadState *out);
    /* An action's state by content id; FOUNDRY_ERR_NOT_FOUND for one the content does not
     * declare. An action in no enabled context reads as rest. */
    FoundryResult (*input_action)(FoundryContentId action, FoundryActionState *out);
    /* How many effective bindings an action has: the player's, where they rebound it. */
    FoundryResult (*input_action_binding_count)(FoundryContentId action, uint32_t *out);
    /* One effective binding. FOUNDRY_ERR_INVALID_ARGUMENT for an index past the count. Its
     * source name is borrowed until the next input_action_binding. */
    FoundryResult (*input_action_binding)(FoundryContentId action, uint32_t index,
                                          FoundryBinding *out);
    /* Whether a context is enabled; FOUNDRY_ERR_NOT_FOUND for one the content does not
     * declare. Which are enabled is the game's choice. */
    FoundryResult (*input_context_enabled)(FoundryContentId context, FoundryBool *out);
    /* -- Saves (v9) ------------------------------------------------------------------- */

    /* A component type the engine saves, through the layout of its struct: for each field of
     * the schema the mod's package declares, its offset. `desc` is world_register_component's.
     * Every field has exactly one entry, no entry names a field the schema lacks, each fits in
     * `size` at its field's alignment, none overlap, and none is a STRING or LIST; any
     * refusal is FOUNDRY_ERR_INVALID_ARGUMENT, and the reason is in the log. Converters, at
     * most 16, each from one older version (1 to the schema's version - 1, once), run only
     * when a save holds the type at that version. FOUNDRY_ERR_LIMIT when the host's converter
     * slots are spent. world_component_type_savable then answers 1, and a save holds the
     * type's components with no mod code running. */
    FoundryResult (*world_register_saved_component)(FoundryMod self, const FoundryComponentDesc *desc,
                                                    const FoundryFieldLayout *layout, uint32_t layout_count,
                                                    const FoundryConverter *converters, uint32_t converter_count,
                                                    FoundryComponentType *out);

    /* One top-level field of any savable component, by index into its schema, as the type's
     * own codec writes it. Integers widen to 64 bits: _i64 reads I32 and I64, _u64 reads U32
     * and U64, _f64 reads F32 and F64. FOUNDRY_ERR_INVALID_ARGUMENT for an index past the
     * schema or a field of another type; FOUNDRY_ERR_UNSUPPORTED for a NESTED, STRING or LIST
     * field or a type that is not saved; FOUNDRY_ERR_NOT_FOUND when the entity lacks the
     * component or the field is absent; FOUNDRY_ERR_REFUSED when the struct holds a value
     * that cannot be published (a BOOL byte past 1, a NaN). */
    FoundryResult (*world_component_get_bool)(FoundryEntity entity, FoundryComponentType type, uint32_t field, FoundryBool *out);
    FoundryResult (*world_component_get_i64)(FoundryEntity entity, FoundryComponentType type, uint32_t field, int64_t *out);
    FoundryResult (*world_component_get_u64)(FoundryEntity entity, FoundryComponentType type, uint32_t field, uint64_t *out);
    FoundryResult (*world_component_get_f64)(FoundryEntity entity, FoundryComponentType type, uint32_t field, double *out);
    FoundryResult (*world_component_get_id)(FoundryEntity entity, FoundryComponentType type, uint32_t field, FoundryContentId *out);

    /* Writes one field of a component of a type the caller registered with a layout, or of a
     * type the caller's own package declares in content (a foundry:component_type record);
     * FOUNDRY_ERR_REFUSED for anyone else's, or a type registered without one. A value out of
     * the field's range, or a float that is not finite (also after narrowing to F32), is
     * FOUNDRY_ERR_INVALID_ARGUMENT, as is a field of another type. */
    FoundryResult (*world_component_set_bool)(FoundryMod self, FoundryEntity entity, FoundryComponentType type, uint32_t field, FoundryBool value);
    FoundryResult (*world_component_set_i64)(FoundryMod self, FoundryEntity entity, FoundryComponentType type, uint32_t field, int64_t value);
    FoundryResult (*world_component_set_u64)(FoundryMod self, FoundryEntity entity, FoundryComponentType type, uint32_t field, uint64_t value);
    FoundryResult (*world_component_set_f64)(FoundryMod self, FoundryEntity entity, FoundryComponentType type, uint32_t field, double value);
    FoundryResult (*world_component_set_id)(FoundryMod self, FoundryEntity entity, FoundryComponentType type, uint32_t field, FoundryContentId value);

    /* Where a field sits in the struct of a type registered with a layout, or declared in
     * content, whose layout is C's natural one: fields in schema order, each at its natural
     * alignment. So a converter can fill a struct its code did not declare.
     * FOUNDRY_ERR_UNSUPPORTED for a type with its own codec, FOUNDRY_ERR_INVALID_ARGUMENT for
     * a field past its schema. */
    FoundryResult (*world_component_type_field_offset)(FoundryComponentType type, uint32_t field, uint32_t *out);
    /* Converters, as world_register_saved_component takes them, for a type the caller's own
     * package declares in content, before a load reads a save holding an old version of it.
     * Once per type: FOUNDRY_ERR_ALREADY_EXISTS after the first. FOUNDRY_ERR_REFUSED for a type
     * declared by another package or not declared in content; FOUNDRY_ERR_INVALID_ARGUMENT for
     * none, or any converter world_register_saved_component would refuse. */
    FoundryResult (*world_component_converters)(FoundryMod self, FoundryComponentType type,
                                                const FoundryConverter *converters, uint32_t converter_count);
    /* A F32 or F64 field at full width, as record_get_f32 reads it narrowed. A converter
     * reading an old F64 field wants every bit of it. */
    FoundryResult (*record_get_f64)(FoundryRecord record, uint32_t field, double *out);

    /* The mod's own storage: one struct per package, not tied to an entity, under a schema
     * its package declares and a layout as above, at most 64 KiB. Saved with the game and
     * filled before the mod's next update after a load; zeroed when a save has none. Kept
     * whole while the mod is absent, so a player who disables it for an evening keeps its
     * progress. FOUNDRY_ERR_ALREADY_EXISTS on a second registration, FOUNDRY_ERR_LIMIT past
     * the bound, FOUNDRY_ERR_UNAVAILABLE on a host that keeps no storage. */
    FoundryResult (*mod_storage_register)(FoundryMod self, FoundrySchemaId schema,
                                          const FoundryFieldLayout *layout, uint32_t layout_count, uint32_t size,
                                          const FoundryConverter *converters, uint32_t converter_count);
    /* The struct, aligned to 8 bytes, to read and write in place; lives as long as the world.
     * FOUNDRY_ERR_NOT_FOUND before mod_storage_register. */
    FoundryResult (*mod_storage_bytes)(FoundryMod self, void **out, uint32_t *size);

    /* How the packages the last loaded save was written under differ from the ones loaded
     * now. The engine refuses nothing for a difference; what to do is the game's policy.
     * FOUNDRY_ERR_UNAVAILABLE until the host has loaded a save and published its report. */
    FoundryResult (*save_package_report)(FoundryPackageReport *out);
    /* One package of one list (FoundryPackageList). FOUNDRY_ERR_INVALID_ARGUMENT for a list
     * this header does not name or an index past its count. The name is borrowed until the
     * host's next load. */
    FoundryResult (*save_package_report_entry)(uint32_t list, uint32_t index, FoundryPackageEntry *out);

    /* -- Policy and the host (v10) ----------------------------------------------------- */

    /* Whether this mod has a grant (FOUNDRY_GRANT_*). FOUNDRY_ERR_INVALID_ARGUMENT for a number
     * this host does not know. What a mod was granted does not change while it runs. */
    FoundryResult (*mod_granted)(FoundryMod self, FoundryGrant grant, FoundryBool *out);
    /* Every limit this mod has, and its use of each. */
    FoundryResult (*mod_limits)(FoundryMod self, FoundryModLimits *out);
    /* Takes a held grant. FOUNDRY_ERR_REFUSED when it was not granted or someone else has it;
     * FOUNDRY_OK again while this mod has it. FOUNDRY_ERR_INVALID_ARGUMENT for a grant that is
     * not held. The host may take it back at any time: the next call that needs it answers
     * FOUNDRY_ERR_REFUSED. A mod's holds end with it. */
    FoundryResult (*mod_hold_acquire)(FoundryMod self, FoundryGrant grant);
    /* Gives it back. FOUNDRY_ERR_NOT_FOUND when this mod does not have it, which after a hold
     * the host took back is nothing to worry about. */
    FoundryResult (*mod_hold_release)(FoundryMod self, FoundryGrant grant);

    /* Which game and which Foundry. FOUNDRY_ERR_UNAVAILABLE on a host that does not say. */
    FoundryResult (*host_info)(FoundryHostInfo *out);
    /* The last frame's 3D counts. FOUNDRY_ERR_UNAVAILABLE on a host that draws no 3D. */
    FoundryResult (*render3d_stats)(FoundryRender3DStats *out);

    /* -- Work collected later (v10) ---------------------------------------------------- */

    /* Starts a job. FOUNDRY_ERR_LIMIT when this mod has too many in flight, or too many bytes
     * in them. A job counts from here until it is released, and one released before its tick
     * counts until that tick. */
    FoundryResult (*job_start)(FoundryMod self, const FoundryJobDesc *desc, FoundryJob *out);
    /* How it is going. FOUNDRY_OK is this call's answer; the job's is in `out`.
     * FOUNDRY_ERR_REFUSED for another mod's job, and for one with `after_ticks` 0 from a
     * system. */
    FoundryResult (*job_poll)(FoundryJob job, FoundryJobStatus *out);
    /* Frees the job and its output. One that has not finished is abandoned: it may still run,
     * and nobody sees the result. */
    FoundryResult (*job_release)(FoundryJob job);

    /* asset_acquire, without holding up the caller. What needs no file is answered now, such as
     * FOUNDRY_ERR_NOT_FOUND for an id nothing declares; the rest arrives in the status. Each
     * request counts as a job until it is released. */
    FoundryResult (*asset_acquire_start)(FoundryMod self, FoundryContentId id, uint32_t after_ticks, FoundryAssetRequest *out);
    /* The first poll that answers FOUNDRY_WORK_SUCCEEDED hands over one reference, as
     * asset_acquire would: give it back with asset_release. Polling again hands over no more.
     * Refused as job_poll is. */
    FoundryResult (*asset_acquire_poll)(FoundryAssetRequest request, FoundryAssetStatus *out);
    /* Ends the request. An asset it handed over stays yours; one it did not is let go. */
    FoundryResult (*asset_acquire_release)(FoundryAssetRequest request);

    /* -- A turn in the frame, the camera and the pointer (v10) ------------------------- */

    /* One callback a mod; registering again replaces it. FOUNDRY_ERR_UNAVAILABLE on a host that
     * never calls one. FOUNDRY_ERR_REFUSED once it was turned off for leaving things open. */
    FoundryResult (*frame_callback_register)(FoundryMod self, const FoundryFrameCallbackDesc *desc);
    /* FOUNDRY_ERR_NOT_FOUND when there is none. */
    FoundryResult (*frame_callback_unregister)(FoundryMod self);

    /* Places the camera, from the next frame until the hold ends. Needs the camera hold
     * (FOUNDRY_GRANT_CAMERA), and FOUNDRY_ERR_REFUSED without it. `width` and `height` are
     * ignored: the size of the frame is the game's. FOUNDRY_ERR_INVALID_ARGUMENT for a position
     * that is not finite, a rotation that is not a unit quaternion, a field of view outside 0 to
     * pi, or a near plane not between 0 and the far one. */
    FoundryResult (*render3d_camera_set)(FoundryMod self, const FoundryCamera3D *camera);
    /* Hides the pointer and holds it in the window, or lets it go. Needs the pointer hold
     * (FOUNDRY_GRANT_POINTER), and FOUNDRY_ERR_REFUSED without it. FOUNDRY_ERR_UNSUPPORTED where
     * the window system cannot: a normal answer. The player leaving the window releases the
     * pointer and not the hold, so read `input_mouse` for what is true and ask again. */
    FoundryResult (*pointer_capture_set)(FoundryMod self, FoundryBool on);

    /* -- Runtime geometry (v10) -------------------------------------------------------- */

    /* Every create and update answers FOUNDRY_ERR_LIMIT past the limits mod_limits reports,
     * before it reads your arrays, and FOUNDRY_ERR_INVALID_ARGUMENT for a value that is not
     * finite, an index past the vertices, or a size that disagrees. A refusal changes nothing.
     * FOUNDRY_ERR_UNAVAILABLE on a host that keeps no geometry for mods. */
    FoundryResult (*runtime_mesh_create)(FoundryMod self, const FoundryRuntimeMeshDesc *desc, FoundryRuntimeMesh *out);
    /* Replaces everything, and may change the counts and arrays. What draws the mesh follows it.
     * It counts as its largest contents until it is destroyed. */
    FoundryResult (*runtime_mesh_update)(FoundryRuntimeMesh mesh, const FoundryRuntimeMeshDesc *desc);
    FoundryResult (*runtime_mesh_destroy)(FoundryRuntimeMesh mesh);
    /* The three `_state` calls are for the screen: FOUNDRY_ERR_REFUSED in a system, where the
     * answer would differ between runs. */
    FoundryResult (*runtime_mesh_state)(FoundryRuntimeMesh mesh, uint32_t *out);

    FoundryResult (*runtime_texture_create)(FoundryMod self, const FoundryRuntimeTextureDesc *desc, FoundryRuntimeTexture *out);
    /* Writes a rectangle, measured in texels from the top left. `size` is width * height * 4.
     * A texture with mipmaps is sent whole again. */
    FoundryResult (*runtime_texture_write)(FoundryRuntimeTexture texture, uint32_t x, uint32_t y, uint32_t width, uint32_t height, const void *pixels, uint64_t size);
    FoundryResult (*runtime_texture_destroy)(FoundryRuntimeTexture texture);
    FoundryResult (*runtime_texture_state)(FoundryRuntimeTexture texture, uint32_t *out);

    /* FOUNDRY_ERR_NOT_FOUND for a shading model or texture ID nothing declares. A material whose
     * textures are on their way draws once they arrive, all at once. */
    FoundryResult (*runtime_material_create)(FoundryMod self, const FoundryRuntimeMaterialDesc *desc, FoundryRuntimeMaterial *out);
    FoundryResult (*runtime_material_set)(FoundryRuntimeMaterial material, const FoundryRuntimeMaterialDesc *desc);
    FoundryResult (*runtime_material_destroy)(FoundryRuntimeMaterial material);
    FoundryResult (*runtime_material_state)(FoundryRuntimeMaterial material, uint32_t *out);

    /* An instance of your own mesh, and then one like any other: render3d_instance_set_world,
     * _set_visible and _destroy work on it. Submesh i takes material i, and any past the last
     * takes the last: 1 to 8 of them. It draws once all of it has arrived. Counts against the
     * instance limit. */
    FoundryResult (*render3d_instance_create_mesh)(FoundryMod self, FoundryRuntimeMesh mesh, const FoundryMaterialRef *materials, uint32_t material_count, const FoundryMat4 *world, FoundryInstance *out);
    /* Prefer this to render3d_instance_set_material: it takes your own materials too, for a slot
     * of either kind of instance. Both parts zero puts the first material back. */
    FoundryResult (*render3d_instance_set_material_ex)(FoundryInstance instance, uint32_t slot, const FoundryMaterialRef *material);
    /* Moves `count` of your instances at once: all of them, or none if any is refused. */
    FoundryResult (*render3d_instances_set_worlds)(FoundryMod self, const FoundryInstance *instances, const FoundryMat4 *worlds, uint32_t count);

    /* -- Particles (v10) --------------------------------------------------------------- */

    /* Runs a foundry:particle_emitter at `world`, from the next tick, stepped on the
     * simulation's tick like the game's own. `stream` tells two of one record apart: any constant
     * you choose. FOUNDRY_ERR_NOT_FOUND for no such record, FOUNDRY_ERR_INVALID_ARGUMENT for
     * another kind or one that does not read. FOUNDRY_ERR_LIMIT past the emitter limit, and past
     * the particle limit, where a record counts as its whole capacity.
     *
     * All but particles_count are FOUNDRY_ERR_REFUSED in a frame callback. */
    FoundryResult (*particles_create)(FoundryMod self, FoundryContentId emitter, const FoundryMat4 *world, uint64_t stream, FoundryParticleEmitter *out);
    FoundryResult (*particles_destroy)(FoundryParticleEmitter emitter);
    FoundryResult (*particles_set_transform)(FoundryParticleEmitter emitter, const FoundryMat4 *world);
    /* After a stop, starts its timeline again. */
    FoundryResult (*particles_play)(FoundryParticleEmitter emitter);
    /* No more are made; those alive finish. */
    FoundryResult (*particles_stop)(FoundryParticleEmitter emitter);
    /* Removes those alive, at the next tick. */
    FoundryResult (*particles_clear)(FoundryParticleEmitter emitter);
    /* How many are alive. */
    FoundryResult (*particles_count)(FoundryParticleEmitter emitter, uint32_t *out);

    /* -- Lights and the look (v10) ----------------------------------------------------- */

    /* render3d_light_create, by the fuller description: a light like any other, which v6's calls
     * may also change and destroy. One that casts is FOUNDRY_ERR_REFUSED without
     * FOUNDRY_GRANT_SHADOWS and FOUNDRY_ERR_LIMIT past the casting limit.
     *
     * **A shadow is never promised.** Casting lights share what room a frame has, and it has one
     * directional shadow, the game's own first. A light without one still lights. */
    FoundryResult (*render3d_light_create_ex)(FoundryMod self, const FoundryLight3DDesc *light, FoundryLight *out);
    FoundryResult (*render3d_light_set_ex)(FoundryLight light, const FoundryLight3DDesc *value);
    /* Makes one light of yours for each that your instance's model places, where the instance is
     * now, all or none. They do not follow it: destroy them and ask again. `count` is how many the
     * model places, written also when `capacity` is less, which is FOUNDRY_ERR_LIMIT; pass 0 and
     * no `out` to ask. One that casts, when you may not cast it, is made without its shadow. */
    FoundryResult (*render3d_model_lights_create)(FoundryMod self, FoundryInstance instance, FoundryLight *out, uint32_t capacity, uint32_t *count);

    /* Chooses the frame's foundry:environment and foundry:tone. Both need the look hold
     * (FOUNDRY_GRANT_LOOK), FOUNDRY_ERR_REFUSED without it, and end with it. Zero is the game's
     * own. What was there before stays until the choice is ready, and comes back for one whose
     * faces, grade or table do not load, which the log names. A tone brings its exposure if its
     * record has one. */
    FoundryResult (*frame_environment_set)(FoundryMod self, FoundryContentId environment);
    FoundryResult (*frame_tone_set)(FoundryMod self, FoundryContentId tone);
    /* The exposure the last frame drew with, in EV100. FOUNDRY_ERR_NOT_FOUND when it had none.
     * FOUNDRY_ERR_REFUSED in a system: it can follow the picture, which no simulation may. */
    FoundryResult (*frame_exposure)(float *ev100);

    /* -- Bodies (v10) ------------------------------------------------------------------ */

    /* physics3d_body_create, by the fuller description: a body like any other, which v6's calls
     * may also move and destroy. A compiled shape loads here and is shared by the bodies that have
     * it. It is a copy, so a reload changes only bodies made later. FOUNDRY_ERR_LIMIT past the
     * body limit; a mesh from an array counts its bytes as runtime geometry until its body goes. */
    FoundryResult (*physics3d_body_create_ex)(FoundryMod self, const FoundryBody3DDescEx *desc, FoundryBody3D *out);
    /* Any body, the game's too. Set out->size. The arrays come back as their counts alone, and
     * `content` only for a body a mod made from it. */
    FoundryResult (*physics3d_body_get_ex)(FoundryBody3D body, FoundryBody3DDescEx *out);
    FoundryResult (*physics3d_body_set_scale)(FoundryBody3D body, FoundryVec3 scale);
    FoundryResult (*physics3d_body_set_push)(FoundryBody3D body, float push);
    /* Moves your kinematic body and whoever it meets: one standing on it is carried when it next
     * moves, turn included, and one in its way is pushed aside, along the walls. One it cannot push
     * clear is crushed: written to `crushed`, up to `capacity`, for you to decide what that means.
     * The body is moved either way. physics3d_body_set_pose is a teleport and meets nobody. */
    FoundryResult (*physics3d_body_move)(FoundryBody3D body, const FoundryPose3D *to, FoundryCharacter *crushed, uint32_t capacity, FoundryBodyMove3D *out);

    /* physics3d_character_create, for a character others may push. FOUNDRY_ERR_LIMIT past the
     * character limit. */
    FoundryResult (*physics3d_character_create_ex)(FoundryMod self, const FoundryCharacterConfigEx *config, FoundryVec3 feet, uint64_t user, FoundryCharacter *out);
    /* physics3d_character_move, saying also what it stands on, what carried it and what it pushed. */
    FoundryResult (*physics3d_character_move_ex)(FoundryCharacter character, FoundryVec3 displacement, FoundryCharacterMoveEx *out);

    /* Prefer these to v6's: the same questions, and a hit says what it hit is made of. Set
     * out->size. `shape` is a sphere, a capsule or a box. */
    FoundryResult (*physics3d_raycast_ex)(FoundryVec3 origin, FoundryVec3 direction, float max_distance, const FoundryFilter3D *filter, FoundryHit3DEx *out, FoundryBool *hit);
    FoundryResult (*physics3d_shape_cast_ex)(const FoundryShape3D *shape, const FoundryPose3D *pose, FoundryVec3 displacement, const FoundryFilter3D *filter, FoundryHit3DEx *out, FoundryBool *hit);
    /* A cast that turns as it goes, from one pose to the other. */
    FoundryResult (*physics3d_shape_sweep)(const FoundryShape3D *shape, const FoundryPose3D *from, const FoundryPose3D *to, const FoundryFilter3D *filter, FoundryHit3DEx *out, FoundryBool *hit);
    /* Everything `shape` is inside of, and the way out of each: a mesh once for each triangle. */
    FoundryResult (*physics3d_contacts)(const FoundryShape3D *shape, const FoundryPose3D *pose, const FoundryFilter3D *filter, FoundryContact3D *out, uint32_t capacity, uint32_t *count, uint32_t *total);
    /* The way characters stand, a unit vector: +Y unless the game chose another. */
    FoundryResult (*physics3d_world_up)(FoundryVec3 *out);
    /* FOUNDRY_ERR_REFUSED in a system: when the game takes the counts is not the simulation's. */
    FoundryResult (*physics3d_report)(FoundryPhysics3DReport *out);

    /* -- Navigation (v10) -------------------------------------------------------------- */

    /* Builds a foundry:nav_mesh, with up to FOUNDRY_NAV_MAX_BOXES boxes of your own beside what it
     * names. `after_ticks` is as FoundryJobDesc's: 0 for something to look at, or N to have it on
     * the Nth tick from now, which waits for it if it must. **A crowd walks only on the second
     * kind.** The recipe's collision loads here, on this thread; the build is another's. A source
     * that does not load is left out and counted. What is built is the content as it is now: after
     * a reload, or when a box moves, build another and nav_crowd_set_mesh.
     * FOUNDRY_ERR_NOT_FOUND for no such record, FOUNDRY_ERR_INVALID_ARGUMENT for another kind or
     * one that does not read, FOUNDRY_ERR_LIMIT past the mesh limit. FOUNDRY_ERR_REFUSED for one
     * with a tick in a frame callback. */
    FoundryResult (*nav_mesh_build)(FoundryMod self, FoundryContentId recipe, const FoundryNavBox *boxes, uint32_t count, uint32_t after_ticks, FoundryNavMesh *out);
    /* All of these answer FOUNDRY_ERR_REFUSED for another mod's mesh, and for one with
     * `after_ticks` 0 from a system. The two after this one do so also until it has succeeded. */
    FoundryResult (*nav_mesh_state)(FoundryNavMesh mesh, FoundryNavMeshState *out);
    /* The floor nearest `point`, no further than `extent` along each axis. FOUNDRY_ERR_NOT_FOUND
     * for none. */
    FoundryResult (*nav_locate)(FoundryNavMesh mesh, FoundryVec3 point, FoundryVec3 extent, FoundryNavLocation *out);
    /* The corners to walk from `from`, which is not one of them, to `to`, which is the last. Up to
     * `capacity` are written; `total` says how many there are. FOUNDRY_ERR_NOT_FOUND when either
     * end is on no floor. One that cannot get there is FOUNDRY_OK, with `complete` 0. */
    FoundryResult (*nav_path)(FoundryNavMesh mesh, const FoundryNavPathDesc *desc, FoundryNavCorner *corners, uint32_t capacity, FoundryNavPath *out);
    /* FOUNDRY_ERR_REFUSED while a crowd walks on it. One still building counts against your limit
     * until its tick. */
    FoundryResult (*nav_mesh_destroy)(FoundryNavMesh mesh);

    /* Every nav_crowd_ call but `_wish` and `_report` is FOUNDRY_ERR_REFUSED in a frame callback,
     * and all are for another mod's crowd. FOUNDRY_ERR_LIMIT past the crowd limit, or the agent
     * limit, where a crowd counts as its `max_agents`. */
    FoundryResult (*nav_crowd_create)(FoundryMod self, FoundryNavMesh mesh, const FoundryNavCrowdDesc *desc, FoundryNavCrowd *out);
    FoundryResult (*nav_crowd_destroy)(FoundryNavCrowd crowd);
    /* Every agent finds its place on the new mesh and its way again, a few a step. One crossing a
     * link lands first. */
    FoundryResult (*nav_crowd_set_mesh)(FoundryNavCrowd crowd, FoundryNavMesh mesh);
    /* One with no target stands still, and the others walk around it: add the player like this and
     * nav_crowd_place it each tick. FOUNDRY_ERR_LIMIT when the crowd is full. */
    FoundryResult (*nav_crowd_add)(FoundryNavCrowd crowd, const FoundryNavAgentDesc *desc, FoundryVec3 feet, FoundryNavAgent *out);
    FoundryResult (*nav_crowd_remove)(FoundryNavCrowd crowd, FoundryNavAgent agent);
    /* From the next step. Set it as often as you like. */
    FoundryResult (*nav_crowd_set_target)(FoundryNavCrowd crowd, FoundryNavAgent agent, FoundryVec3 point);
    FoundryResult (*nav_crowd_clear_target)(FoundryNavCrowd crowd, FoundryNavAgent agent);
    FoundryResult (*nav_crowd_set_speed)(FoundryNavCrowd crowd, FoundryNavAgent agent, float speed);
    /* As FoundryNavAreaCost. Kept for whatever mesh the crowd walks on. FOUNDRY_ERR_NOT_FOUND for
     * an area nothing declares, FOUNDRY_ERR_LIMIT past FOUNDRY_NAV_MAX_AREAS of them. */
    FoundryResult (*nav_crowd_set_area_cost)(FoundryNavCrowd crowd, FoundryNavAgent agent, FoundryContentId area, float scale);
    /* One tick, of at most a second: from your own system, with its own step. */
    FoundryResult (*nav_crowd_step)(FoundryNavCrowd crowd, float dt);
    FoundryResult (*nav_crowd_wish)(FoundryNavCrowd crowd, FoundryNavAgent agent, FoundryNavWish *out);
    /* Where its body's feet ended up. Leave it out for an agent with no body: a step has already
     * moved it. */
    FoundryResult (*nav_crowd_place)(FoundryNavCrowd crowd, FoundryNavAgent agent, FoundryVec3 feet);
    FoundryResult (*nav_crowd_report)(FoundryNavCrowd crowd, FoundryNavCrowdReport *out);

    /* -- animation (v10) -- */

    /* Gives an entity a foundry:animator, which its world saves: a foundry:animation_set to play, and
     * the foundry:animation_machine that decides what of it, or zero to decide with animator_play.
     * FOUNDRY_ERR_NOT_FOUND for either missing, FOUNDRY_ERR_INVALID_ARGUMENT for one that does not
     * build, and FOUNDRY_ERR_ALREADY_EXISTS for an entity that has an animator. To take it away,
     * world_remove_component it. After a load nothing needs adding: it plays on. */
    FoundryResult (*animator_add)(FoundryEntity entity, FoundryContentId set, FoundryContentId machine);
    /* This one and the next two are for an animator with no machine, and FOUNDRY_ERR_REFUSED for one
     * that has. FOUNDRY_ERR_NOT_FOUND for a clip the set does not have. */
    FoundryResult (*animator_play)(FoundryEntity entity, const FoundryAnimatorPlay *desc);
    /* The newest clip's. Zero holds it where it is. */
    FoundryResult (*animator_set_speed)(FoundryEntity entity, float speed);
    /* Puts the newest clip there, 0 to 1. What it passes over neither fires nor moves anybody. */
    FoundryResult (*animator_seek)(FoundryEntity entity, float fraction);
    /* FOUNDRY_ERR_NOT_FOUND for a layer it does not have. Without a machine there is only layer 0. */
    FoundryResult (*animator_state)(FoundryEntity entity, uint32_t layer, FoundryAnimatorState *out);
    /* A parameter of its machine's, by name. FOUNDRY_ERR_NOT_FOUND for one it does not have, and for
     * no machine, or one that does not build. Set it in a system: the next tick sees it. */
    FoundryResult (*animator_param_get)(FoundryEntity entity, FoundryStr name, float *out);
    FoundryResult (*animator_param_set)(FoundryEntity entity, FoundryStr name, float value);
    /* What its clips fired on the last tick, in order: in a system, on this one. Up to `capacity` are
     * written, and `count` is how many there are. */
    FoundryResult (*animator_events)(FoundryEntity entity, FoundryContentId *out, uint32_t capacity, uint32_t *count);
    /* The move its clips made on the last tick, as animator_events: a wish for you to carry out.
     * FOUNDRY_ERR_NOT_FOUND for a set whose clips carry none. */
    FoundryResult (*animator_root_motion)(FoundryEntity entity, FoundryRootMotion *out);
    /* render3d_instance_create, for a model that may be skinned as well. A skinned one is not drawn
     * until it follows an entity. */
    FoundryResult (*render3d_instance_create_ex)(FoundryMod self, FoundryContentId model, const FoundryMat4 *world, FoundryInstance *out);
    /* Draws your skinned instance in the pose of an entity's animator, at the entity's world transform,
     * the instance's own world within it. Frames between two ticks show a place between them. Follow
     * again to start afresh, as when the entity is put somewhere else. A zero entity stops, and then
     * the instance is not drawn. An entity that goes away is not drawn either, and after a load every
     * entity is a new one, so follow yours again.
     * FOUNDRY_ERR_UNSUPPORTED for an instance that takes no pose, and FOUNDRY_ERR_INVALID_ARGUMENT for
     * a set made for another skeleton. */
    FoundryResult (*render3d_instance_follow)(FoundryMod self, FoundryInstance instance, FoundryEntity entity);
    /* Where to look for the ground under each leg the set declares, in its order, in the pose of this
     * moment. Ask after the entity has moved. FOUNDRY_ERR_NOT_FOUND for an instance that follows
     * nothing that can be posed, here and in the next two. */
    FoundryResult (*render3d_instance_foot_probes)(FoundryInstance instance, FoundryFootProbe *out, uint32_t capacity, uint32_t *count);
    /* What was found there, one for each leg, until you say otherwise: on each tick. The legs are bent
     * to stand on it. `hold` keeps a planted foot where it landed, for a body that does not move just
     * as its clips do. A count of 0 clears them, and the figure eases back to its clips.
     * It changes what is drawn and nothing a system can read, as does the next. */
    FoundryResult (*render3d_instance_feet)(FoundryInstance instance, const FoundryFootGround *grounds, uint32_t count, FoundryBool hold);
    /* Turns one of the set's aim chains toward a point in the world, until you say otherwise. Null
     * clears it. FOUNDRY_ERR_NOT_FOUND for a chain the set does not have. */
    FoundryResult (*render3d_instance_aim)(FoundryInstance instance, FoundryStr chain, const FoundryVec3 *point);

    /* -- sound (v10) -- */

    /* FOUNDRY_ERR_REFUSED in a system, as are the next two and audio_voice_state. */
    FoundryResult (*audio_clock)(FoundryAudioClock *out);
    /* What a sound is, loading it if it has not been. */
    FoundryResult (*audio_sound_info)(FoundryContentId sound, FoundrySoundInfo *out);
    FoundryResult (*audio_report)(FoundryAudioReport *out);
    /* audio_play, and all it could not say. FOUNDRY_ERR_LIMIT past your voices: one you stopped counts
     * for a frame or two more. FOUNDRY_ERR_NOT_FOUND for a sound, bus or attenuation that is not one,
     * and FOUNDRY_ERR_INVALID_ARGUMENT for a start_frame past the sound's end. */
    FoundryResult (*audio_play_ex)(FoundryMod self, const FoundryPlayDesc *desc, FoundryVoice *out);
    /* This and the next three are for a voice you started, by audio_play too, and FOUNDRY_ERR_REFUSED for
     * another's. FOUNDRY_ERR_INVALID_HANDLE is how you learn that it ended. */
    FoundryResult (*audio_voice_state)(FoundryVoice voice, FoundryVoiceState *out);
    /* This and the next are heard from the next frame. FOUNDRY_ERR_UNSUPPORTED for a voice that was
     * started without a position. */
    FoundryResult (*audio_voice_set_position)(FoundryVoice voice, const FoundryVec3 *position);
    FoundryResult (*audio_voice_set_occlusion)(FoundryVoice voice, float amount);
    /* From wherever it is by then. One may wait behind the one under way, and a third replaces it. */
    FoundryResult (*audio_voice_fade)(FoundryVoice voice, const FoundryFadeDesc *desc);

    /* -- the mix, which needs FOUNDRY_GRANT_MIX held (v10) -- */

    /* Who hears the sounds that have a position. Null is the game's own again. */
    FoundryResult (*audio_listener_set)(FoundryMod self, const FoundryListener *listener);
    /* A factor on a foundry:audio_bus, 0 to 4, beside its record's and the player's own.
     * FOUNDRY_ERR_NOT_FOUND for a bus the game's mix does not have. */
    FoundryResult (*audio_bus_set_gain)(FoundryMod self, FoundryContentId bus, float gain, uint32_t frames);
    /* Gives the effect in a bus's `slot`, counted as its record lists them, the values of an effect record
     * of the same kind; a filter moves there over `frames`. Zero is the game's own again.
     * FOUNDRY_ERR_INVALID_ARGUMENT for another kind, or one that differs in what cannot change as it
     * runs: a delay's time, a reverb's size or predelay, a limiter's lookahead. */
    FoundryResult (*audio_effect_set)(FoundryMod self, FoundryContentId bus, uint32_t slot, FoundryContentId effect, uint32_t frames);

    /* -- music, which needs FOUNDRY_GRANT_MUSIC held (v10) -- */

    /* Plays a foundry:music_playlist, crossfading from what plays now and on its next bar if it has a
     * tempo. From here to the end of your hold the game's own music and stingers are not heard. What it
     * asks for meanwhile it has then. */
    FoundryResult (*music_play)(FoundryMod self, FoundryContentId playlist);
    /* Silence until you play something or your hold ends. The fade is in seconds, at most 600. */
    FoundryResult (*music_stop)(FoundryMod self, float fade);
    /* Plays a foundry:music_stinger over the music, yours or the game's. */
    FoundryResult (*music_stinger)(FoundryMod self, FoundryContentId stinger);
    /* A factor on the music, 0 to 4, beside the game's own. */
    FoundryResult (*music_set_gain)(FoundryMod self, float gain, float fade);
    /* The playlist heard now, or zero. FOUNDRY_ERR_REFUSED in a system. */
    FoundryResult (*music_current)(FoundryMod self, FoundryContentId *out);

    /* -- words (v10) -- */

    /* render_draw_text in a scalable font. FOUNDRY_ERR_NOT_FOUND for a font that is not one. */
    FoundryResult (*render_draw_face_text)(const FoundryTextStyle *style, FoundryStr text, const FoundryRenderTextOptions *options);
    /* The box it would be drawn in, given the same. */
    FoundryResult (*render_measure_face_text)(const FoundryTextStyle *style, FoundryStr text, const FoundryRenderTextOptions *options, FoundryRenderVec2 *out);
    /* A message of a foundry:string_table's domain, in the player's language or the nearest that has
     * it, with at most 16 arguments. Your own tables are content and need no call to register.
     * `length` is written when it does not fit as well, which is FOUNDRY_ERR_LIMIT, and `buffer` may
     * be NULL when `capacity` is 0. An argument it wants and was not given shows as its name in white
     * brackets. FOUNDRY_ERR_NOT_FOUND for a message no table has. */
    FoundryResult (*string_format)(FoundryContentId domain, FoundryStr key, const FoundryStringArg *args, uint32_t count, uint8_t *buffer, uint64_t capacity, uint64_t *length);
    /* The chosen language's tag, borrowed. Empty when none is, and each domain is then in its own
     * base language. */
    FoundryResult (*locale_current)(FoundryStr *out);
    /* Walks the languages there are, by tag. */
    FoundryResult (*locale_next)(FoundryCursor *cursor, FoundryLocale *out);
    /* Needs FOUNDRY_GRANT_LANGUAGE. One of those tags, or empty for the system's own choice. Every word
     * changes at once, the game's too. FOUNDRY_ERR_NOT_FOUND for a language that is not there. */
    FoundryResult (*locale_choose)(FoundryMod self, FoundryStr tag);

    /* -- layouts (v10) -- */

    /* Keep it for as long as you show it; FOUNDRY_ERR_LIMIT past your screens. Each is a set of widgets
     * of its own, on one layout or on two. FOUNDRY_ERR_NOT_FOUND for what is not a foundry:ui_layout. */
    FoundryResult (*ui_screen_open)(FoundryMod self, FoundryContentId layout, FoundryUiScreen *out);
    FoundryResult (*ui_screen_close)(FoundryUiScreen screen);
    /* Once a frame, while the UI is open. It is laid out over the whole of it, in the player's language.
     * FOUNDRY_ERR_NOT_FOUND for a layout that cannot be used as its content now is: try again next
     * frame, or not. The log says why. A screen begun and never run was left open: ui_end is then
     * refused, or the frame counts against your callback. */
    FoundryResult (*ui_screen_begin)(FoundryUiScreen screen);
    /* From here to ui_screen_run, FOUNDRY_ERR_REFUSED when it has not been begun.
     * The words for `@name`, wherever the layout has it. Those it spells `#key` it finds for itself. */
    FoundryResult (*ui_screen_text)(FoundryUiScreen screen, FoundryStr name, uint32_t item, FoundryStr text);
    /* A slider's, or a progress bar's from 0 to 1. */
    FoundryResult (*ui_screen_value)(FoundryUiScreen screen, FoundryStr node, uint32_t item, float value);
    FoundryResult (*ui_screen_checked)(FoundryUiScreen screen, FoundryStr node, uint32_t item, FoundryBool checked);
    /* A dropdown's, a radio group's or a stepper's: at most 256 to choose from. */
    FoundryResult (*ui_screen_choice)(FoundryUiScreen screen, FoundryStr node, uint32_t item, const FoundryStr *options, uint32_t count, uint32_t selected);
    /* A text field's or area's words, and how many bytes they may grow to. */
    FoundryResult (*ui_screen_field)(FoundryUiScreen screen, FoundryStr node, uint32_t item, FoundryStr text, uint32_t capacity);
    /* This and the next are for a node and all that is in it. */
    FoundryResult (*ui_screen_visible)(FoundryUiScreen screen, FoundryStr node, FoundryBool visible);
    FoundryResult (*ui_screen_enabled)(FoundryUiScreen screen, FoundryStr node, FoundryBool enabled);
    /* How many items a repeat draws, at most 1024. */
    FoundryResult (*ui_screen_count)(FoundryUiScreen screen, FoundryStr node, uint32_t items);
    /* Gives a node the focus, in its repeat's first item. A layout that names one gives it by itself as
     * it opens. FOUNDRY_ERR_NOT_FOUND for a node it lacks. */
    FoundryResult (*ui_screen_focus)(FoundryUiScreen screen, FoundryStr node);
    /* Draws it, and takes what the player does. The answers below are of this run, and
     * FOUNDRY_ERR_REFUSED before it and from the next frame on. */
    FoundryResult (*ui_screen_run)(FoundryUiScreen screen);
    FoundryResult (*ui_screen_clicked)(FoundryUiScreen screen, FoundryStr node, FoundryBool *out);
    FoundryResult (*ui_screen_changed)(FoundryUiScreen screen, FoundryStr node, FoundryUiChange *out);
    /* Which item of its repeat it was clicked or changed in. FOUNDRY_ERR_NOT_FOUND when in none. */
    FoundryResult (*ui_screen_item)(FoundryUiScreen screen, FoundryStr node, uint32_t *out);
    /* A field's words now, whether or not they changed, as string_format gives a message's. */
    FoundryResult (*ui_screen_field_text)(FoundryUiScreen screen, FoundryStr node, uint32_t item, uint8_t *buffer, uint64_t capacity, uint64_t *length);
    FoundryResult (*ui_screen_report)(FoundryUiScreen screen, FoundryUiScreenReport *out);

    /* -- more widgets (v10) -- */

    /* ui_label over as many lines as it takes. */
    FoundryResult (*ui_text_ex)(FoundryStr text, const FoundryUiTextOptions *options);
    /* ui_text_field over 1 to 256 rows. */
    FoundryResult (*ui_text_area)(FoundryUiId id, uint8_t *buffer, uint64_t capacity, uint64_t *length, uint32_t rows, FoundryBool *changed);
    /* One of at most 256, in this and the next two. */
    FoundryResult (*ui_dropdown)(FoundryUiId id, const FoundryStr *options, uint32_t count, uint32_t *selected, FoundryBool *changed);
    FoundryResult (*ui_radio_group)(FoundryUiId id, const FoundryStr *options, uint32_t count, int32_t axis, uint32_t *selected, FoundryBool *changed);
    FoundryResult (*ui_stepper)(FoundryUiId id, const FoundryStr *options, uint32_t count, uint32_t *selected, FoundryBool *changed);
    /* Filled from 0 to 1. */
    FoundryResult (*ui_progress)(float fraction);
    /* A button with an icon of the theme it is drawn in, and `text` beside it when not empty.
     * FOUNDRY_ERR_NOT_FOUND for an icon that theme lacks, and nothing is drawn. */
    FoundryResult (*ui_icon_button)(FoundryUiId id, FoundryStr icon, FoundryStr text, FoundryBool *clicked);

    /* -- layers, focus and motion (v10) -- */

    /* Opens a popup or a modal, to be described from here on with the same id. Its id does not depend on
     * the region you name it in, as a widget's does; ids you have pushed count. */
    FoundryResult (*ui_popup_open)(FoundryUiId id);
    FoundryResult (*ui_popup_close)(FoundryUiId id);
    /* Each frame. When `open` comes back 1, describe what is in it and end it. When it comes back 0, end
     * nothing. A press outside a popup closes it. */
    FoundryResult (*ui_popup_begin)(FoundryUiId id, const FoundryUiRect *anchor, FoundryUiVec2 size, int32_t placement, FoundryBool *open);
    /* In the middle, and holding everything under it: the game's UI as well. Only ui_popup_close closes
     * it. */
    FoundryResult (*ui_modal_begin)(FoundryUiId id, FoundryUiVec2 size, FoundryBool *open);
    /* Ends either. */
    FoundryResult (*ui_popup_end)(void);
    /* For the widget described just before it. */
    FoundryResult (*ui_tooltip)(FoundryStr text);
    /* The focus moves by the player's pad or keys, over the game's widgets and yours alike. Call these
     * where you describe the widget, since its region is part of what it is. */
    FoundryResult (*ui_focus_set)(FoundryUiId id);
    FoundryResult (*ui_focus_get)(FoundryUiId id, FoundryBool *out);
    /* A number on its way to `target`, which it takes `seconds` to reach from wherever it is. It begins
     * at `start`, the first time and after it has gone unasked for a while. */
    FoundryResult (*ui_animate)(FoundryUiId id, float start, float target, float seconds, int32_t ease, float *out);

    /* -- controls that change something (v10) -- */

    /* Switches a foundry:input_context on or off, from the next frame on. One your own package was the
     * first to define is yours to switch; any other takes FOUNDRY_GRANT_INPUT_CONTEXTS.
     * FOUNDRY_ERR_LIMIT when eight are on. Put back when you shut down, if it is still as you left it. */
    FoundryResult (*input_context_set)(FoundryMod self, FoundryContentId context, FoundryBool on);
    /* With FOUNDRY_GRANT_BINDINGS, and never in a system. **This is the player's own choice of controls,
     * in their own file:** it stays when your mod has gone, and your own actions need the grant as well.
     *
     * Replaces all an action's bindings with 0 to 8 of yours; none leaves it unbound. Give back what
     * input_action_binding told you to keep one. A source that another action reads at the same time is
     * FOUNDRY_ERR_ALREADY_EXISTS, `out` names that action, and nothing changes; one this action reads
     * already is kept. FOUNDRY_ERR_REFUSED for an action whose record lets nobody rebind it. `out` may
     * be NULL. */
    FoundryResult (*input_binding_set)(FoundryMod self, FoundryContentId action, const FoundryBinding *bindings, uint32_t count, FoundryBindingChange *out);
    /* Back to the content's own bindings, whatever else reads them. */
    FoundryResult (*input_binding_clear)(FoundryMod self, FoundryContentId action, FoundryBindingChange *out);
    /* With FOUNDRY_GRANT_RUMBLE. How hard the slow, heavy motor and the fast, light one turn, from 0 to
     * 1, for up to 10000 ms; zeros stop them. The last to ask has the motors, the game included, and
     * yours stop when you shut down. FOUNDRY_ERR_NOT_FOUND for an empty slot, FOUNDRY_ERR_UNSUPPORTED
     * for a pad with no motors: carry on without, and let no rule of yours depend on it. */
    FoundryResult (*input_rumble)(FoundryMod self, uint32_t slot, float low, float high, uint32_t milliseconds);

    /* -- audio outputs (v10) -- */

    /* These three with FOUNDRY_GRANT_AUDIO_OUTPUTS, and never in a system.
     *
     * Looks at the outputs there are now, at most 32, and says which was chosen: its index, or
     * FOUNDRY_AUDIO_OUTPUT_DEFAULT. Indices are of your last count, and FOUNDRY_ERR_INVALID_ARGUMENT
     * once somebody else has counted: count, name and choose together. */
    FoundryResult (*audio_output_count)(FoundryMod self, uint32_t *count, uint32_t *chosen);
    /* **Often a person's name** ("Sam's headphones"). Show it to the player and keep it nowhere: write it
     * to no log, file or server. Borrowed until the next count, whoever makes it. May be empty. */
    FoundryResult (*audio_output_name)(FoundryMod self, uint32_t index, FoundryStr *out);
    /* Moves all the game's sound there, for this run. FOUNDRY_AUDIO_OUTPUT_DEFAULT follows the system's.
     * FOUNDRY_ERR_NOT_FOUND for one unplugged since you counted. Put back when you shut down. */
    FoundryResult (*audio_output_choose)(FoundryMod self, uint32_t index);
} FoundryApi_v10;



/* == The entry point =================================================================== */

/*
 * A native mod exports one required symbol and one optional one. **These signatures can
 * never change**, because every mod ever compiled is baked against them, so the whole of the
 * versioning problem has to be solvable without touching them.
 *
 * It is, and the indirection is why: `get_api` lets one host offer every version it still
 * supports while one mod asks for the newest it understands.
 *
 *     FOUNDRY_EXPORT FoundryResult foundry_mod_init(FoundryGetApi get_api, FoundryMod self)
 *     {
 *         const FoundryApi_v1 *api = (const FoundryApi_v1 *)get_api(FOUNDRY_API_VERSION_1);
 *         if (api == NULL) return FOUNDRY_ERR_UNSUPPORTED;
 *         ...
 *         return FOUNDRY_OK;
 *     }
 *
 * A mod that spans two engine generations asks for 2, falls back to 1, and ships one binary.
 * A host that has dropped v1 returns NULL and the mod refuses itself with a message naming
 * the version it wanted, which is the failure this costs one indirection to buy.
 */

/* Returns a `const FoundryApi_vN *`, or NULL if this host does not offer version N. */
typedef const void *(*FoundryGetApi)(uint32_t version);

/*
 * Called once, after the mod's content is merged and before the first frame. A result other
 * than FOUNDRY_OK means the mod declined to load: it is logged with the code's name, the mod
 * is skipped, and the engine carries on. Nothing else is called on a mod that refused.
 */
FOUNDRY_EXPORT FoundryResult foundry_mod_init(FoundryGetApi get_api, FoundryMod self);

/*
 * Optional. Resolved if present and called in reverse load order at teardown; a mod that
 * allocates nothing owes nothing and need not define it.
 */
FOUNDRY_EXPORT void foundry_mod_shutdown(FoundryMod self);

#ifdef __cplusplus
} /* extern "C" */
#endif

#endif /* FOUNDRY_H */
