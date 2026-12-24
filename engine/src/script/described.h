#ifndef FOUNDRY_SCRIPT_DESCRIBED_H
#define FOUNDRY_SCRIPT_DESCRIBED_H

/*
 * One bound call, as data (ADR-0110). `calls.zig` writes these and checks each against
 * `foundry.h` while it compiles; `described.c` reads a script's arguments by them and pushes the
 * answers. Private to `engine/src/script/`.
 *
 * A call's arguments are laid out in one zeroed block of storage. An in value is written there
 * from Lua. An out value is written there by the engine. The thunk passes the first kind by value
 * or by pointer, whichever the entry takes, and touches no Lua.
 */

#include <stddef.h>
#include <stdint.h>

#include "foundry.h"

/* What a bridge value is. A handle's tag is what stops one kind being passed for another. */
typedef enum ScriptTag {
    TAG_ID = 1,
    TAG_SCHEMA,
    TAG_RECORD,
    TAG_CURSOR,
    TAG_ENTITY,
    TAG_COMPONENT_TYPE,
    TAG_PACKAGE,
    TAG_U64,
    TAG_RNG,
    TAG_INSTANCE,
    TAG_LIGHT,
    TAG_RUNTIME_MESH,
    TAG_RUNTIME_MATERIAL,
    TAG_RUNTIME_TEXTURE,
    TAG_EMITTER,
    TAG_BODY_2D,
    TAG_GRID_2D,
    TAG_BODY,
    TAG_CHARACTER,
    TAG_NAV_MESH,
    TAG_NAV_CROWD,
    TAG_NAV_AGENT,
    TAG_VOICE,
    TAG_ASSET,
    TAG_TEXTURE,
    TAG_SCREEN,
    TAG_NET_SESSION,
    TAG_NET_PEER,
    TAG_JOB,
    TAG_ASSET_REQUEST,
} ScriptTag;

/* What a script makes and the slot must end for it (ADR-0112), by kind. `made.zig` says how each is
 * ended, when, and in what order. Entities are not here: they outlive the script, in a ledger of
 * their own. */
typedef enum ScriptMadeKind {
    SCRIPT_MADE_NOTHING = 0,
    SCRIPT_MADE_INSTANCE,
    SCRIPT_MADE_LIGHT,
    SCRIPT_MADE_EMITTER,
    /* It ends by itself, and is swept out when the ledger is full. */
    SCRIPT_MADE_VOICE,
    /* Its agents go with it. */
    SCRIPT_MADE_NAV_CROWD,
    SCRIPT_MADE_NAV_MESH,
    /* A mesh built to look at, which only a frame may build or end. */
    SCRIPT_MADE_NAV_VIEW,
    SCRIPT_MADE_CHARACTER,
    SCRIPT_MADE_BODY,
    SCRIPT_MADE_BODY_2D,
    SCRIPT_MADE_MATERIAL,
    SCRIPT_MADE_TEXTURE,
    SCRIPT_MADE_MESH,
    /* Which only a frame may open or close. */
    SCRIPT_MADE_SCREEN,
    SCRIPT_MADE_SPRITE_TEXTURE,
    /* It may still be running when it is let go. */
    SCRIPT_MADE_JOB,
    /* An asset asked for, and one that has handed its reference over, which is then an ASSET's. */
    SCRIPT_MADE_REQUEST,
    SCRIPT_MADE_REQUEST_MET,
    /* References, and `extra` is how many beside the first. */
    SCRIPT_MADE_ASSET,
    /* An input context this script switched on, or off, by its id: its end is the other. */
    SCRIPT_MADE_CONTEXT_ON,
    SCRIPT_MADE_CONTEXT_OFF,
    /* A pad's motors, by its slot. */
    SCRIPT_MADE_RUMBLE,
    /* Its listener and its peers go with it. */
    SCRIPT_MADE_NET_SESSION,
    /* `bits` is the grant. */
    SCRIPT_MADE_HOLD,
} ScriptMadeKind;

typedef enum ScriptKind {
    /* `width` bytes, signed or not. */
    SCRIPT_KIND_INTEGER = 0,
    /* `width` bytes: 4 or 8. Finite, both ways. */
    SCRIPT_KIND_FLOAT,
    /* A FoundryBool, or a wider integer that is 0 or 1. */
    SCRIPT_KIND_FLAG,
    /* A FoundryStr. */
    SCRIPT_KIND_TEXT,
    /* A FoundryContentId, given as an id or as "namespace:name". */
    SCRIPT_KIND_ID,
    /* A FoundrySchemaId, likewise. */
    SCRIPT_KIND_SCHEMA,
    /* Any other single-word handle. */
    SCRIPT_KIND_HANDLE,
    /* An integer that is one of `names`. */
    SCRIPT_KIND_NAME,
    /* An integer whose bits are `names`' values: a table of the names that are set. */
    SCRIPT_KIND_NAME_BITS,
    /* An array of 64-bit words, the same. `width` is the array's size in bytes. Out only. */
    SCRIPT_KIND_NAME_SET,
    /* A struct, as a table. */
    SCRIPT_KIND_STRUCT,
    /* A FoundryUiId, given as the widget's name. In only. */
    SCRIPT_KIND_WIDGET,
    /* A FoundryMat4: sixteen numbers, or in its place a table with `translation`, `rotation` and
     * `scale`, each its identity when left out. Out as the sixteen. */
    SCRIPT_KIND_MATRIX,
    /* The address of many numbers, each an `of` and `stride` bytes of them to a value: a flat table
     * of the numbers, or a string of their bytes, little end first. A field, and in only. */
    SCRIPT_KIND_FLAT,
    /* The address of up to `limit` values, each an `of`, given as a table. Likewise. */
    SCRIPT_KIND_ITEMS,
    /* A FoundryResult, by its label: "ok", "limit". Out only. */
    SCRIPT_KIND_RESULT,
} ScriptKind;

typedef struct ScriptName {
    const char *text;
    uint64_t value;
} ScriptName;

typedef struct ScriptNames {
    const ScriptName *items;
    uint32_t count;
} ScriptNames;

typedef struct ScriptStruct ScriptStruct;

typedef struct ScriptType ScriptType;
struct ScriptType {
    ScriptKind kind;
    uint32_t width;
    uint8_t is_signed;
    /* A handle's ScriptTag, and whether it dies with the invocation. */
    uint8_t tag;
    uint8_t scoped;
    /* A handle or an id that may be nil, for none; or a struct that may be, for its initial. */
    uint8_t maybe;
    /* An integer that is nil when it is `none`. When given, that is its largest value. */
    uint8_t rest;
    uint64_t none;
    /* It ends by itself, so a stale one is an answer and not a mistake. */
    uint8_t fleeting;
    /* A handle's ScriptMadeKind, when the call that answers it makes the thing. */
    uint8_t made;
    /* What a refusal calls it: "a content id", "a number". */
    const char *what;
    const ScriptNames *names;
    const ScriptStruct *fields;
    const ScriptType *of;
    uint32_t stride;
    uint32_t limit;
};

/* What a field is when the one it hangs on has this value. */
typedef struct ScriptCase {
    uint64_t value;
    ScriptType type;
} ScriptCase;

typedef struct ScriptField {
    const char *name;
    ScriptType type;
    uint32_t offset;
    /* Zero for one value; otherwise a fixed array of this many, `stride` bytes apart. */
    uint32_t count;
    uint32_t stride;
    /* Names the array is indexed by, in place of 1 to `count`. */
    const ScriptNames *keys;
    /* For FLAT and ITEMS, where the number of values goes and how wide it is. Fields that share one
     * must have as many as each other. */
    uint32_t count_offset;
    uint32_t count_width;
    /* What the header calls it, which is all an answer has of an array the caller gave. */
    const char *count_name;
    /* For a field that means something only beside another, where that one is, how wide, and what this
     * one is for each value of it. For any other value it is nil. NULL for a field of its own. Out only. */
    const ScriptCase *cases;
    uint32_t case_count;
    uint32_t by_offset;
    uint32_t by_width;
} ScriptField;

struct ScriptStruct {
    const char *name;
    uint32_t size;
    /* It begins with its own `size`, which is filled in. Its other fields default to zero, as they
     * do in C. A struct without one is a value, and every field must be given. */
    uint8_t sized;
    /* Its value is one of its fields, and is given as that: an id, or a handle. */
    uint8_t either;
    /* What it holds before any field is read, where zero would not do, or NULL. A struct with one
     * may be given in part, as a sized one may. */
    const void *initial;
    uint32_t field_count;
    const ScriptField *fields;
};

typedef enum ScriptRole {
    /* The package's own identity. Never from Lua. */
    SCRIPT_ROLE_SELF = 0,
    SCRIPT_ROLE_IN,
    SCRIPT_ROLE_OUT,
    /* A value the entry reads and writes back: given, and answered. */
    SCRIPT_ROLE_CHANGED,
    /* A FoundryUiId taken from the text that follows it, which is the next argument. */
    SCRIPT_ROLE_WIDGET,
    /* An array the entry reads: a table of up to `limit`. The storage holds its address. */
    SCRIPT_ROLE_ITEMS,
    /* Numbers, as SCRIPT_KIND_FLAT has them. `type` is one of them. */
    SCRIPT_ROLE_FLAT,
    /* How many the ITEMS or FLAT before it have. Two arrays before it must agree. */
    SCRIPT_ROLE_COUNT,
    /* An array the entry fills, of at most `limit`, answered as a table. */
    SCRIPT_ROLE_LIST,
    SCRIPT_ROLE_CAPACITY,
    /* How many of the LIST before it were written. Not an answer of its own. */
    SCRIPT_ROLE_FOUND,
    /* A FoundryBool: whether there is an answer at all. When not, the call answers nil. */
    SCRIPT_ROLE_WHETHER,
    /* A buffer for up to `limit` bytes the entry writes, answered as a string. */
    SCRIPT_ROLE_WORDS,
    /* A string of up to `limit` bytes the entry reads, which may be empty and which COUNT follows. Not
     * words, so it may be longer than FOUNDRY_SCRIPT_MAX_STRING. The storage holds its address. */
    SCRIPT_ROLE_PAYLOAD,
    /* The same the other way: a buffer as WORDS has. */
    SCRIPT_ROLE_BYTES,
    /* A buffer with a string in it that the entry may edit, and the next argument is how many bytes it
     * may grow to, at most `limit`. Answered as a string. */
    SCRIPT_ROLE_EDITED,
    /* How long the WORDS, BYTES or EDITED before it are. Not an answer of its own. */
    SCRIPT_ROLE_LENGTH,
    /* A message's arguments: a table of names, each an integer, a number or a string, or nil for none. */
    SCRIPT_ROLE_ARGS,
    /* A FoundryCursor: nil or absent begins a walk, unless `limit` is nonzero, and the next one is
     * the last answer. `walk` tells one walk's from another's. */
    SCRIPT_ROLE_CURSOR,
    /* Nothing Lua gives: zero, or no pointer. */
    SCRIPT_ROLE_ZERO,
} ScriptRole;

typedef struct ScriptParam {
    ScriptRole role;
    ScriptType type;
    uint32_t offset;
    /* An array's most elements, and the bytes from one to the next. */
    uint32_t limit;
    uint32_t stride;
    uint32_t walk;
    /* For an OUT struct that says how many the LIST before it has: where in it, from 1. */
    uint32_t counted;
    /* For an IN that may be nil for no pointer: the byte, from 1, that says it was given. */
    uint32_t present;
} ScriptParam;

/* Makes the call from its storage. An entry the table leaves NULL is FOUNDRY_ERR_UNAVAILABLE. */
typedef FoundryResult (*ScriptThunk)(const FoundryApi_v10 *api, uint8_t *storage);

/* What a call without a handle leaves behind, which the ledger has to know. */
typedef enum ScriptNote {
    SCRIPT_NOTE_NONE = 0,
    /* (self, context, on) */
    SCRIPT_NOTE_CONTEXT,
    /* (self, slot, low, high, milliseconds) */
    SCRIPT_NOTE_RUMBLE,
    /* (request, status) */
    SCRIPT_NOTE_ARRIVED,
    /* (screen), and the two together are its turn in a frame */
    SCRIPT_NOTE_BEGUN,
    SCRIPT_NOTE_RUN,
} ScriptNote;

/* What a frame may leave open by mistake, and the host would close for it and, the third time in a row, never
 * call it again. A screen that was begun is in the ledger with its screen. */
typedef enum ScriptScope {
    SCRIPT_SCOPE_NONE = 0,
    SCRIPT_SCOPE_ID,
    SCRIPT_SCOPE_PANEL,
    SCRIPT_SCOPE_ROW,
    SCRIPT_SCOPE_SCROLL,
    SCRIPT_SCOPE_POPUP,
    SCRIPT_SCOPE_DISABLED,
    SCRIPT_SCOPE_COUNT,
} ScriptScope;

typedef struct ScriptCall {
    /* "foundry.host_info": what a message calls it, and after the dot what Lua does. */
    const char *name;
    /* One bit for each FoundryScriptPhase it may be made in. */
    uint32_t when;
    /* The parameter whose handle, or value, this call puts in the ledger or takes out of it, counted
     * from 1, and its kind. A handle that is answered says so in its own type. */
    uint8_t takes;
    uint8_t ends;
    uint8_t marks;
    /* The parameter, from 1, whose entity this package has to have spawned. */
    uint8_t owned;
    /* The parameter, from 1, whose handle has to be in the ledger: the ABI keeps no owner for it. */
    uint8_t mine;
    /* The parameter, from 1, that is a network peer: its session has to be in the ledger. */
    uint8_t peer;
    /* A ScriptMadeKind the ledger has to have one of, or the answer is `end` and the host is not asked. */
    uint8_t holding;
    /* The parameter, from 1, that is 0 for a mesh to look at. */
    uint8_t looks;
    /* The parameter, from 1, whose OUT says what was in the way of FOUNDRY_ERR_ALREADY_EXISTS. */
    uint8_t tells;
    /* A ScriptNote. */
    uint8_t notes;
    /* A ScriptScope this call opens, where its answer is not false, and one that it closes. */
    uint8_t opens;
    uint8_t closes;
    /* It counts as a spawn. */
    uint8_t spawns;
    uint32_t param_count;
    const ScriptParam *params;
    ScriptThunk thunk;
} ScriptCall;

#define FOUNDRY_SCRIPT_NAME_PREFIX "foundry."
/* The largest block of storage a call may need; `calls.zig` checks each. */
#define FOUNDRY_SCRIPT_CALL_STORAGE 1024u

#endif
