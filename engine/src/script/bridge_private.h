#ifndef FOUNDRY_SCRIPT_BRIDGE_PRIVATE_H
#define FOUNDRY_SCRIPT_BRIDGE_PRIVATE_H

/* Shared between `bridge.c` (the VM) and `binding.c` (the `foundry` module). Lua types
 * appear only under `engine/src/script/` (scripting.md §3). */

#include "described.h"
#include "foundry_script.h"

#include "lua.h"

#define FOUNDRY_SCRIPT_DIAGNOSTIC_CAPACITY 4096u
#define FOUNDRY_SCRIPT_MAX_SOURCE (256u * 1024u)
#define FOUNDRY_SCRIPT_TEMPLATE_CACHE 8u

/* Every value the bridge hands a script: immutable (except an RNG's state), tagged, and
 * holding values rather than pointers. No constructor accepts handle bits, so a script can
 * only hold a handle the engine gave it. `serial` scopes a record or cursor to the
 * invocation that made it; zero means the value outlives invocations. */
typedef struct ScriptValue {
    uint32_t tag;
    uint32_t kind;
    uint64_t serial;
    uint64_t bits;
    uint64_t extra;
} ScriptValue;

typedef enum ScriptFailure {
    SCRIPT_FAILURE_NONE = 0,
    SCRIPT_FAILURE_COMPILE,
    SCRIPT_FAILURE_RUNTIME,
    SCRIPT_FAILURE_INSTRUCTION,
    SCRIPT_FAILURE_MEMORY,
    SCRIPT_FAILURE_RESULT,
    SCRIPT_FAILURE_NATIVE_WORK,
} ScriptFailure;

/* A template that passed preflight, for as long as content has not changed under it.
 * Component types are registered at startup only, so the content generation is the whole
 * of what can invalidate the answer. */
typedef struct TemplateCacheEntry {
    uint64_t id;
    uint64_t generation;
    uint8_t valid;
} TemplateCacheEntry;

/* The bounded value tree one VM's state crosses to the next in (scripting.md §11), and where
 * the running invocation has got to in it. Exactly one direction is in flight at a time:
 * `out` writes — NULL measures instead — and `in` reads. The buffer is the caller's. */
typedef struct ScriptSnapshot {
    uint8_t *out;
    const uint8_t *in;
    size_t capacity;
    /* Bytes written so far, or the input's length. */
    size_t length;
    /* Read position within `in`. */
    size_t cursor;
    uint8_t overflow;
} ScriptSnapshot;

/* One `migrations` entry, with the key it was found under so the function can be looked up
 * again in whatever VM is running when a load asks for it. */
typedef struct ScriptMigration {
    FoundryComponentType type;
    uint32_t from_version;
    uint32_t key_length;
    char key[FOUNDRY_SCRIPT_MAX_CHUNK_NAME + 1];
} ScriptMigration;

/* Bytes of a described call's memory that cost no collection. */
#define FOUNDRY_SCRIPT_SMALL 4096u

struct FoundryScript {
    lua_State *state;
    FoundryScriptAllocator allocator;
    void *allocator_userdata;
    /* Where Lua's own memory is: a job's output, or a block of this script's. */
    FoundryScriptHeap *heap;
    size_t block_size;
    FoundryScriptBudget *budget;
    size_t heap_limit;
    size_t heap_used;
    size_t heap_peak;
    size_t allocation_count;
    size_t fail_after_allocations;
    uint64_t instruction_limit;
    uint64_t prepare_instruction_limit;
    uint64_t frame_instruction_limit;
    /* Whichever of the three the current invocation is spending. */
    uint64_t active_instruction_limit;
    uint64_t instructions;
    uint32_t hook_period;
    uint8_t inject_teardown_failure;
    uint8_t inject_result_failure;
    uint8_t inject_compile_failure;
    /* Set before a budget error is raised; every binding refuses work while it is set. */
    uint8_t terminal;
    ScriptFailure failure;
    const uint8_t *source;
    size_t source_len;
    int64_t result;
    int result_is_integer;

    /* -- The `foundry` module ------------------------------------------------------ */
    const FoundryApi_v2 *api;
    /* The same table as v9, for binding 2's calls; NULL under binding 1. */
    const FoundryApi_v9 *api9;
    /* And as v10, for binding 3's; NULL under the others. */
    const FoundryApi_v10 *api10;
    /* What binding 3 adds to the module. */
    const ScriptCall *calls;
    uint32_t call_count;
    const FoundryScriptMath *math;
    /* The stack slot that keeps a described call's memory while it runs. */
    int scratch;
    /* The first of a call's memory, and how much of it the call has taken: in 8s. */
    uint32_t small_used;
    uint64_t small[FOUNDRY_SCRIPT_SMALL / 8u];
    uint32_t binding;
    FoundryMod self;
    FoundryScriptLedger *ledger;
    FoundryScriptMade *made;
    /* Modules (`modules.c`): what may be imported, whether a file is being evaluated and for which
     * side, the files on the way to it, and every file asked for. */
    const FoundryStr *packages;
    uint32_t package_count;
    uint8_t loading;
    /* This VM is a job's. */
    uint8_t job;
    uint8_t frame_side;
    uint32_t import_depth;
    const char *import_chain[FOUNDRY_SCRIPT_MAX_IMPORT_DEPTH + 1u];
    FoundryScriptFiles files;
    FoundryScriptPhase phase;
    /* Bumped by every invocation. A record or cursor carries the one it was made in and is
     * refused in any other (scripting.md §7). Starts at 1, so zero means "unscoped". */
    uint64_t invocation;
    uint32_t abi_call_limit;
    uint32_t spawn_limit;
    uint32_t log_limit;
    uint32_t abi_calls;
    uint32_t spawns;
    uint32_t logs;
    uint64_t prepare_instructions_peak;
    uint64_t update_instructions_peak;
    uint64_t frame_instructions_peak;
    uint32_t abi_calls_peak;
    uint32_t spawns_peak;
    uint32_t logs_peak;
    uint32_t template_cache_next;
    TemplateCacheEntry template_cache[FOUNDRY_SCRIPT_TEMPLATE_CACHE];

    /* -- The author's module (scripting.md §11) ------------------------------------ */
    /* The loaded module table and its state table live in the registry, not on the stack:
     * they outlive every invocation, and nothing a script can reach names the registry. */
    /* The inner function one protected invocation runs; see `invoke` in bridge.c. */
    lua_CFunction pending;
    uint8_t has_module;
    uint8_t has_state;
    uint32_t state_version;
    /* The step the running update was handed, copied before the invocation begins. */
    FoundryStep step;
    /* The frame side (lua-3d.md §5): whether the module has a `frame`, the frame it was handed, and
     * what waits in the queue its messages are in. */
    uint8_t has_frame;
    uint8_t has_setup;
    FoundryFrame frame;
    uint32_t message_count;
    size_t message_bytes;
    /* The state tree being written or read, and the version a migration is coming from. */
    ScriptSnapshot snapshot;
    uint32_t migrate_from;
    /* Binding 2's component migrations, collected when the module loads. */
    uint32_t migration_count;
    ScriptMigration migrations[FOUNDRY_SCRIPT_MAX_MIGRATIONS];
    /* The component migration the running invocation performs. */
    FoundryComponentType pending_type;
    FoundryRecord pending_record;
    uint32_t pending_version;
    void *pending_out;
    /* What this frame has opened and not closed, by ScriptScope. */
    uint32_t open[SCRIPT_SCOPE_COUNT];
    /* The VM whose jobs' modules a replacement is to have as well. */
    const FoundryScript *carried;
    /* A job's input, and what its function returned, which the registry keeps alive. */
    const char *job_input;
    size_t job_input_length;
    const char *job_answer;
    size_t job_answer_length;
    /* What a diagnostic calls this script. `=`-prefixed for Lua, so its own messages spell
     * the name literally rather than wrapping it in `[string "..."]`. */
    char chunk_name[FOUNDRY_SCRIPT_MAX_CHUNK_NAME + 2];

    FoundryScriptCategory category;
    uint32_t error_line;
    const char *error_file;
    size_t diagnostic_length;
    char diagnostic[FOUNDRY_SCRIPT_DIAGNOSTIC_CAPACITY];
};

FoundryScript *foundry_script_from_state(lua_State *state);

/* One protected invocation of `inner`: the only way into a VM, and no Lua error comes out of it. */
FoundryScriptStatus foundry_script_invoke(FoundryScript *script, lua_CFunction inner,
                                          FoundryScriptPhase phase);

/* Installs the `foundry` table into the global environment. Runs inside the bootstrap's
 * protected call. */
void foundry_script_open_binding(lua_State *state);

/* `described.c`: adds each call to the table on top of the stack, under its name. */
void foundry_script_install_calls(lua_State *state, const ScriptCall *calls, uint32_t count);

/* `views.c`: tables a script may read and not write. */
typedef enum ScriptViewKind {
    SCRIPT_VIEW_LIBRARY = 1,
    SCRIPT_VIEW_STATE,
    SCRIPT_VIEW_OWN,
} ScriptViewKind;

/* Binding 3's bootstrap: the view metatable, and an empty `own`, `view` and message queue. */
void foundry_script_open_views(lua_State *state);
/* Replaces the table on top of the stack with its view. */
void foundry_script_push_view(lua_State *state, ScriptViewKind kind);
int foundry_script_is_view(lua_State *state, int index);
/* Replaces a view at `index`, an absolute one, with its table; answers whether it was a view.
 * For C that only reads: a script never gets the table itself. */
int foundry_script_unwrap(lua_State *state, int index);
/* Empties `own`, `view` and the queue: for a start, a reload or a load. */
void foundry_script_reset_sides(lua_State *state, FoundryScript *script);
void foundry_script_push_own(lua_State *state);
void foundry_script_push_frame_view(lua_State *state);
/* Pushes the waiting messages as an array and leaves none waiting. */
void foundry_script_take_messages(lua_State *state, FoundryScript *script);
/* Adds `send` to the table on top of the stack. */
void foundry_script_install_send(lua_State *state);

/* Work done in C, in instructions: they are spent, or the invocation ends. */
void foundry_script_charge_work(lua_State *state, uint64_t units);
/* An instruction moves about this many bytes, so that is what they cost. */
#define FOUNDRY_SCRIPT_BYTES_PER_INSTRUCTION 64u

/* -- The language (language.c) ----------------------------------------------------------- */

/* Each adds binding 3's functions to the library on top of the stack; the last one pushes it. */
void foundry_script_more_math(lua_State *state);
void foundry_script_more_string(lua_State *state);
void foundry_script_table_library(lua_State *state);

/* -- Modules (modules.c) ---------------------------------------------------------------- */

/* Forgets what was imported, before a load. */
void foundry_script_reset_modules(lua_State *state, FoundryScript *script);
/* Adds `import` to the module table on top of the stack. */
void foundry_script_install_import(lua_State *state);
/* The module named by the string at `index`, for a job: its text is pushed, and answered. It is read and
 * checked once, and the package's jobs all run that text, whatever becomes of the file. */
const char *foundry_script_job_module(lua_State *state, FoundryScript *script, const char *fn, int index,
                                      const FoundryScriptFile **file, size_t *length);
/* Gives the chunk on top of the stack the globals of the side being evaluated. */
void foundry_script_use_side(lua_State *state, FoundryScript *script);

/* -- Background work (jobs.c) ----------------------------------------------------------- */

/* The heap this thread's VM counts its pointers from. Answers the one before, which is put back and not
 * cleared: one script's call may run a job, or another script, on the same thread. */
const FoundryScriptHeap *foundry_script_heap_run(const FoundryScriptHeap *heap);
/* Adds `job_start`, `job_poll` and `job_release` to the module table on top of the stack. */
void foundry_script_install_jobs(lua_State *state);
/* In a job's VM: runs the text, and gives the function it returns the bytes. */
FoundryScriptStatus foundry_script_run_bytes(FoundryScript *script, const char *source,
                                             size_t source_length, const char *chunk_name,
                                             const char *input, size_t input_length);

/* The call that would close what the frame just run has left open, or NULL. */
const char *foundry_script_left_open(const FoundryScript *script);

/* What a script made, for a wrapper that is not a row (ADR-0112). Whether there is room for one more. */
int foundry_script_made_room(FoundryScript *script);
void foundry_script_made_add(FoundryScript *script, uint32_t kind, uint64_t bits);
void foundry_script_made_forget(FoundryScript *script, uint32_t kind, uint64_t bits);

/* Whether the world may be changed here: an update, or the setup before it. */
int foundry_script_may_change(const FoundryScript *script);
/* Raises unless this package spawned `entity`. */
void foundry_script_require_owned(lua_State *state, const FoundryScript *script, const char *fn,
                                  FoundryEntity entity);
/* Counts a spawn against this invocation's limit, or raises. */
void foundry_script_count_spawn(lua_State *state, FoundryScript *script, const char *fn);

/* What `described.c` shares with the hand-written wrappers in `binding.c`, so that a budget, a
 * value and a message are made one way. `enter` and `charge` raise as they do there. */
FoundryScript *foundry_script_enter(lua_State *state, const char *fn);
void foundry_script_charge(lua_State *state, FoundryScript *script, const char *fn);
const char *foundry_script_result_label(FoundryResult result);
int foundry_script_raise_result(lua_State *state, FoundryScript *script, const char *fn,
                                FoundryResult result);
const ScriptValue *foundry_script_test_value(lua_State *state, int index);
ScriptValue *foundry_script_push_value(lua_State *state, uint32_t tag, uint64_t bits, int scoped);
void foundry_script_push_u64(lua_State *state, uint64_t value);
/* A value of its own that equals `value`: a generator that draws apart from the first. */
void foundry_script_push_copy(lua_State *state, const ScriptValue *value);
FoundryStr foundry_script_check_text(lua_State *state, FoundryScript *script, int index,
                                     const char *fn);
void foundry_script_push_text(lua_State *state, FoundryScript *script, FoundryStr text,
                              const char *fn);
/* A content or schema id, as a value or a "namespace:name". Zero for anything else; a malformed
 * spelling raises. */
int foundry_script_read_id(lua_State *state, FoundryScript *script, int index, int is_schema,
                           const char *fn, uint64_t *hash);

/* Whether the value at `index` is a bridge value that may live in a script's persistent
 * state and therefore survive into another VM (scripting.md §11): an id, a schema id, an
 * unsigned value, an RNG, or an entity this package still owns. A record, cursor, package
 * or component type is not, because none of them outlives the invocation that made it. */
int foundry_script_value_is_persistable(lua_State *state, int index, const FoundryScript *script);

/* Reads a persistable bridge value at `index` into the three words a snapshot stores, and
 * pushes one back in another VM. `push` re-checks ownership, so a snapshot cannot be the way
 * a package acquires an entity it does not own (scripting.md §11). Both return 0 for a value
 * that is not persistable, having pushed nothing. */
int foundry_script_read_persisted(lua_State *state, int index, const FoundryScript *script,
                                  uint8_t *tag, uint64_t *bits, uint64_t *extra);
int foundry_script_push_persisted(lua_State *state, const FoundryScript *script,
                                  uint8_t tag, uint64_t bits, uint64_t extra);

/* Binding 2's component migrations (saves.md §6), in `binding.c` because they read and write
 * values as the binding does. `collect` reads the module table at `index` and fills
 * `script->migrations`, raising a `contract:` error for a malformed table; `push_fields`
 * pushes the old record as a table of field names; `write_fields` writes the table at `index`
 * into the pending struct. Both of the last two raise `migration:` errors. */
void foundry_script_collect_migrations(lua_State *state, FoundryScript *script, int index);
void foundry_script_push_fields(lua_State *state, FoundryScript *script, FoundryRecord record);
void foundry_script_write_fields(lua_State *state, FoundryScript *script, int index,
                                 FoundryComponentType type, void *out);

/* The shared value metatable's formatter, for the environment's scalar-only `tostring`.
 * Pushes a string and returns 1 when `index` is a bridge value, else pushes nothing and
 * returns 0. Never invokes a metamethod. */
int foundry_script_format_value(lua_State *state, int index);

#endif
