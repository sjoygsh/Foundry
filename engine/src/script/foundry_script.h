#ifndef FOUNDRY_SCRIPT_H
#define FOUNDRY_SCRIPT_H

/*
 * The private contract between `script`'s Zig side and its C bridge. **Not** a public ABI:
 * nothing outside `engine/src/script/` includes this, and no mod ever sees it. The one public
 * contract a script reaches the engine through is `foundry.h`, included here for its types.
 */

#include <stddef.h>
#include <stdint.h>

#include "described.h"
#include "foundry.h"

typedef struct FoundryScript FoundryScript;

/* The bridge only uses realloc semantics. A zero new_size releases pointer and
 * returns NULL; a failed resize leaves pointer untouched. The callback must not
 * throw or call Lua. */
typedef void *(*FoundryScriptAllocator)(void *userdata, void *pointer,
                                        size_t old_size, size_t new_size);

typedef enum FoundryScriptStatus {
    FOUNDRY_SCRIPT_OK = 0,
    FOUNDRY_SCRIPT_INVALID_ARGUMENT = 1,
    FOUNDRY_SCRIPT_BOOTSTRAP_ERROR = 2,
    FOUNDRY_SCRIPT_COMPILE_ERROR = 3,
    FOUNDRY_SCRIPT_RUNTIME_ERROR = 4,
    FOUNDRY_SCRIPT_INSTRUCTION_LIMIT = 5,
    FOUNDRY_SCRIPT_MEMORY_LIMIT = 6,
    FOUNDRY_SCRIPT_RESULT_ERROR = 7,
    FOUNDRY_SCRIPT_TEARDOWN_ERROR = 8,
    /* A binding budget: engine calls, spawn attempts, owned entities or a copied string. */
    FOUNDRY_SCRIPT_NATIVE_WORK_LIMIT = 9,
    /* The host offered no table version this binding can use. */
    FOUNDRY_SCRIPT_UNSUPPORTED = 10,
} FoundryScriptStatus;

/* What an invocation may do. Preparation — top-level evaluation, and later `init` and
 * `migrate` — may read content and the world but may not change the world or log live
 * (scripting.md §11). Only an update may. A frame draws, and may write the log, but not change
 * the world (lua-3d.md §5). */
typedef enum FoundryScriptPhase {
    FOUNDRY_SCRIPT_PHASE_PREPARE = 0,
    FOUNDRY_SCRIPT_PHASE_UPDATE = 1,
    FOUNDRY_SCRIPT_PHASE_FRAME = 2,
    /* Once, before the first update of a new state: what an update may do, on the preparation
     * budget (lua-3d.md §6). */
    FOUNDRY_SCRIPT_PHASE_SETUP = 3,
} FoundryScriptPhase;

/* A stable reason a script stopped, so a host can act on a class of failure rather than on
 * message text (scripting.md §13). The message keeps the underlying ABI result name; this
 * is the part that is safe to branch on. */
typedef enum FoundryScriptCategory {
    FOUNDRY_SCRIPT_CATEGORY_NONE = 0,
    FOUNDRY_SCRIPT_CATEGORY_SYNTAX = 1,
    FOUNDRY_SCRIPT_CATEGORY_CONTRACT = 2,
    FOUNDRY_SCRIPT_CATEGORY_INVALID_ARGUMENT = 3,
    FOUNDRY_SCRIPT_CATEGORY_STALE_HANDLE = 4,
    FOUNDRY_SCRIPT_CATEGORY_UNAVAILABLE = 5,
    FOUNDRY_SCRIPT_CATEGORY_INSTRUCTION_LIMIT = 6,
    FOUNDRY_SCRIPT_CATEGORY_MEMORY_LIMIT = 7,
    FOUNDRY_SCRIPT_CATEGORY_NATIVE_WORK_LIMIT = 8,
    FOUNDRY_SCRIPT_CATEGORY_MIGRATION = 9,
    FOUNDRY_SCRIPT_CATEGORY_SOURCE_REJECTED = 10,
    FOUNDRY_SCRIPT_CATEGORY_RUNTIME = 11,
} FoundryScriptCategory;

#define FOUNDRY_SCRIPT_MAX_OWNED 256u

/* The entities one script package spawned, and so the only ones it may destroy.
 *
 * **Caller-owned and stable**, deliberately not part of the VM: it belongs to the package,
 * not to whichever VM is running the package's code, so a VM can be replaced without the
 * package forgetting what it owns or gaining the power to claim what it does not
 * (scripting.md §11). Zero-initialise before first use. */
/* What a script made that must not outlive it, oldest first (ADR-0112). Like the ledger below it
 * belongs to the slot, since a VM that failed cannot clean up after itself. */
#define FOUNDRY_SCRIPT_MAX_MADE 1024u
typedef struct FoundryScriptThing {
    uint32_t kind;
    uint32_t extra;
    uint64_t bits;
} FoundryScriptThing;
typedef struct FoundryScriptMade {
    uint32_t count;
    FoundryScriptThing things[FOUNDRY_SCRIPT_MAX_MADE];
} FoundryScriptMade;

typedef struct FoundryScriptLedger {
    uint32_t count;
    uint32_t reserved;
    FoundryEntity entities[FOUNDRY_SCRIPT_MAX_OWNED];
} FoundryScriptLedger;

/* Memory shared by every VM a host runs, charged before each allocation (scripting.md §8).
 * Caller-owned; one per manager. */
typedef struct FoundryScriptBudget {
    size_t limit;
    size_t used;
    /* High-water mark across every VM and manager-owned temporary charged here. */
    size_t peak;
} FoundryScriptBudget;

/* Host-side measurement of the limits in scripting.md §8. This is private scripting
 * instrumentation, not a public ABI or a Lua capability. */
typedef struct FoundryScriptMetrics {
    size_t heap_used;
    size_t heap_peak;
    uint64_t prepare_instructions_peak;
    uint64_t update_instructions_peak;
    uint64_t frame_instructions_peak;
    uint32_t abi_calls_peak;
    uint32_t spawns_peak;
    uint32_t logs_peak;
} FoundryScriptMetrics;

/* -- A package's other files (lua-3d.md §8, ADR-0113) ---------------------------------- */

#define FOUNDRY_SCRIPT_MAX_MODULES 32u
#define FOUNDRY_SCRIPT_MAX_IMPORT_DEPTH 8u
/* Every file of one package together, the entry among them. */
#define FOUNDRY_SCRIPT_MAX_PACKAGE_SOURCE (1024u * 1024u)
#define FOUNDRY_SCRIPT_MAX_CHUNK_NAME 128u

typedef struct FoundryScriptFile {
    FoundryContentId id;
    /* Held for whoever takes the list, which releases it; zero for one that could not be had. */
    FoundryAsset asset;
    uint64_t revision;
    uint32_t bytes;
    /* A job has run it, or been asked to. */
    uint8_t job;
    char name[FOUNDRY_SCRIPT_MAX_CHUNK_NAME + 1];
} FoundryScriptFile;

/* Each module the last load asked for, in the order it did, whether or not the load succeeded. */
typedef struct FoundryScriptFiles {
    uint32_t count;
    uint32_t bytes;
    FoundryScriptFile files[FOUNDRY_SCRIPT_MAX_MODULES];
} FoundryScriptFiles;

/* -- Background work (lua-3d.md §10) ---------------------------------------------------- */

#define FOUNDRY_SCRIPT_JOB_HEAP (4u * 1024u * 1024u)
#define FOUNDRY_SCRIPT_JOB_INSTRUCTIONS 10000000u

/* A heap in one block of memory (`heap.c`): every VM's. `resize` is a FoundryScriptAllocator whose userdata is
 * the heap; the block is aligned to 16 bytes, and so is all that comes from it. */
#define FOUNDRY_SCRIPT_HEAP_LISTS 384u
#define FOUNDRY_SCRIPT_HEAP_MOST (512u * 1024u * 1024u)
typedef struct FoundryScriptHeap {
    uint8_t *memory;
    uint32_t units;
    uint32_t filled[FOUNDRY_SCRIPT_HEAP_LISTS / 32u];
    uint32_t lists[FOUNDRY_SCRIPT_HEAP_LISTS];
} FoundryScriptHeap;
/* 0, with a heap that has nothing to give, for a block too small or too large to be one. */
int foundry_script_heap_init(FoundryScriptHeap *heap, void *memory, size_t size);
void *foundry_script_heap_resize(void *userdata, void *pointer, size_t old_size, size_t new_size);

/* What a job writes at the front of its output, before its bytes: the answer's, or why there is none. */
typedef struct FoundryScriptJobAnswer {
    uint32_t failed;
    uint32_t reserved;
    uint64_t length;
} FoundryScriptJobAnswer;
#define FOUNDRY_SCRIPT_JOB_OUTPUT ((uint64_t)sizeof(FoundryScriptJobAnswer) + FOUNDRY_SCRIPT_JOB_HEAP)

/* A FoundryJobFn: runs the module in `input` (`jobs.c` says how it is laid out) in a VM whose heap is
 * the rest of `output`. It touches nothing but the two, on whatever thread it is. */
FoundryResult foundry_script_job_run(const void *input, uint64_t input_size, void *output,
                                     uint64_t output_size);

/* -- What the language gains (lua-3d.md §9) --------------------------------------------- */

/* The longest string a binding copies in or out (scripting.md §8). */
#define FOUNDRY_SCRIPT_MAX_STRING (16u * 1024u)
/* The longest network payload, which is bytes and not words: the wire's own frame (lua-3d.md §12). */
#define FOUNDRY_SCRIPT_MAX_PAYLOAD (64u * 1024u)
/* The longest string `string.pack` or `table.concat` makes, and the longest a job is given or answers. */
#define FOUNDRY_SCRIPT_MAX_PACKED (1024u * 1024u)
#define FOUNDRY_SCRIPT_MAX_UNPACKED 256
#define FOUNDRY_SCRIPT_MAX_JOINED 65536u

/* `core.trig`, so that a script's angles are the engine's and not a C library's. */
typedef struct FoundryScriptMath {
    void (*sin_cos)(double radians, double *out);
    double (*atan2)(double y, double x);
} FoundryScriptMath;

typedef struct FoundryScriptConfig {
    FoundryScriptAllocator allocator;
    void *allocator_userdata;
    size_t heap_limit;
    uint64_t instruction_limit;
    /* Instructions one preparation — module load, `init`, later `migrate` — may execute.
     * Preparation happens outside simulation and compiles a whole file, so it gets its own
     * larger budget (scripting.md §8). Zero spends `instruction_limit` in both phases. */
    uint64_t prepare_instruction_limit;
    /* Instructions one frame may execute. Zero spends `instruction_limit`. */
    uint64_t frame_instruction_limit;
    uint32_t hook_period;
    size_t fail_after_allocations;
    uint8_t inject_teardown_failure;
    uint8_t inject_result_failure;
    uint8_t inject_compile_failure;
    /* Optional shared budget; NULL charges the VM's own heap limit alone. */
    FoundryScriptBudget *budget;
    /* The table query a native mod is handed, and the identity the host issued this
     * package. NULL `get_api` builds the bare fixture environment with no `foundry` module;
     * otherwise version 2 is required and `ledger` must be supplied. */
    FoundryGetApi get_api;
    FoundryMod self;
    FoundryScriptLedger *ledger;
    /* Binding 3's second ledger, required with it. */
    FoundryScriptMade *made;
    /* The packages whose modules `foundry.import` may name: the script's own first, then those its
     * manifest requires. Borrowed while a module loads. */
    const FoundryStr *packages;
    uint32_t package_count;
    /* Per-invocation budgets (scripting.md §8). Zero takes the default. */
    uint32_t abi_call_limit;
    uint32_t spawn_limit;
    uint32_t log_limit;
    /* The binding version the package asked for: 1, or 2 for M47's components and their
     * migrations (saves.md §6), or 3 for what `calls` describes (lua-3d.md). Zero means 1.
     * Binding 2 also requires FoundryApi_v9, and binding 3 FoundryApi_v10. */
    uint32_t binding;
    /* Binding 3's calls, from `calls.zig`. Borrowed for the VM's life; ignored below 3. */
    const ScriptCall *calls;
    uint32_t call_count;
    /* Required with binding 3, and borrowed as long. */
    const FoundryScriptMath *math;
    /* A job's VM (lua-3d.md §10): binding 3's language and no `foundry`, so `get_api` is NULL. */
    uint8_t job;
} FoundryScriptConfig;

/* Step 1's fixture result: the chunk returns one integer. The module contract that replaces
 * it for real packages is step 5's. */
typedef struct FoundryScriptResult {
    int64_t integer;
} FoundryScriptResult;

#define FOUNDRY_SCRIPT_DEFAULT_HEAP_LIMIT (8u * 1024u * 1024u)
#define FOUNDRY_SCRIPT_DEFAULT_INSTRUCTION_LIMIT 100000u
#define FOUNDRY_SCRIPT_DEFAULT_PREPARE_INSTRUCTION_LIMIT 1000000u
#define FOUNDRY_SCRIPT_DEFAULT_FRAME_INSTRUCTION_LIMIT 100000u
#define FOUNDRY_SCRIPT_DEFAULT_HOOK_PERIOD 100u
#define FOUNDRY_SCRIPT_DEFAULT_ABI_CALLS 2048u
#define FOUNDRY_SCRIPT_DEFAULT_SPAWNS 8u
#define FOUNDRY_SCRIPT_DEFAULT_LOGS 8u
#define FOUNDRY_SCRIPT_NEVER_FAIL ((size_t)-1)
/* The longest chunk name a host may give a module, which is what a diagnostic names the
 * script by. A package's entry content ID is far shorter than this. */
/* The persistent state bounds of scripting.md §8, checked when a state table is validated. */
#define FOUNDRY_SCRIPT_MAX_STATE_DEPTH 16u
#define FOUNDRY_SCRIPT_MAX_STATE_ENTRIES 1024u
#define FOUNDRY_SCRIPT_MAX_STATE_BYTES (64u * 1024u)
/* The largest a snapshot of state that already fits those bounds can encode to: the state's
 * own bytes, plus a tag and a length for every entry and every table it is made of. A state
 * the walk accepts always fits; the bound exists so a host can refuse a buffer request it
 * could not have produced. */
#define FOUNDRY_SCRIPT_MAX_SNAPSHOT (FOUNDRY_SCRIPT_MAX_STATE_BYTES + 48u * FOUNDRY_SCRIPT_MAX_STATE_ENTRIES)

/* What a frame may have waiting for the next tick (lua-3d.md §5). */
#define FOUNDRY_SCRIPT_MAX_MESSAGES 64u
#define FOUNDRY_SCRIPT_MAX_MESSAGE_BYTES (16u * 1024u)
#define FOUNDRY_SCRIPT_MAX_MESSAGE_NAME 64u

/* A binding 2 module's `migrations` table (saves.md §6): at most 16 component types, and at
 * most 64 (type, old version) pairs in all. */
#define FOUNDRY_SCRIPT_MAX_MIGRATION_TYPES 16u
#define FOUNDRY_SCRIPT_MAX_MIGRATIONS 64u

/* One entry of a loaded module's `migrations`: the component type it converts, resolved
 * when the module loaded, and the old version its function reads. */
typedef struct FoundryScriptMigration {
    FoundryComponentType type;
    uint32_t from_version;
    uint32_t reserved;
} FoundryScriptMigration;

/* The allocator and userdata remain caller-owned until destroy returns. The VM asks it for memory once: a
 * block twice its heap limit, whose pages it touches only as it needs them. */
FoundryScriptStatus foundry_script_create(FoundryScript **out,
                                          const FoundryScriptConfig *config);
FoundryScriptStatus foundry_script_execute(FoundryScript *script,
                                           const uint8_t *source,
                                           size_t source_len,
                                           FoundryScriptPhase phase,
                                           FoundryScriptResult *result);
/* -- The author's module (scripting.md §11) -------------------------------------------
 *
 * Three calls replace the fixture's text-in/integer-out for a real package. Each is one
 * protected invocation: `load_module` evaluates the chunk and validates the table it
 * returns, `init_state` calls `init()` and validates the state it returns, and `update`
 * calls `update(state, step)`. Load and init are preparation and may not change the world;
 * only `update` may. `chunk_name` is what diagnostics call this script and is required.
 */
FoundryScriptStatus foundry_script_load_module(FoundryScript *script,
                                               const uint8_t *source,
                                               size_t source_len,
                                               const char *chunk_name);
FoundryScriptStatus foundry_script_init_state(FoundryScript *script);
FoundryScriptStatus foundry_script_update(FoundryScript *script, const FoundryStep *step);
/* Binding 3's `setup(state, own)`: makes what shows the state. A module without one has nothing to
 * call, and calling it is an invalid argument. */
FoundryScriptStatus foundry_script_setup(FoundryScript *script);
int foundry_script_has_setup(const FoundryScript *script);
/* Binding 3's `frame(state, frame, own, view)`, on the module's frame side (lua-3d.md §5). A module
 * without one has nothing to call, and calling it is an invalid argument. */
FoundryScriptStatus foundry_script_frame(FoundryScript *script, const FoundryFrame *frame);
int foundry_script_has_frame(const FoundryScript *script);
/* The `state_version` the loaded module declared, or zero before one is loaded. */
uint32_t foundry_script_state_version(const FoundryScript *script);

/* -- Replacing the code under a package (scripting.md §12) -----------------------------
 *
 * **Two VMs share no heap**, so state crosses between them as a bounded value tree of bytes
 * and never as a Lua value. `snapshot_state` writes that tree: a NULL buffer with zero
 * capacity measures it instead, exactly as `script_source_copy` does, and `*needed` is the
 * byte count either way. Snapshotting reads the live state directly, invoking no script code
 * and no metamethod, and refuses anything scripting.md §11 says cannot persist — which is
 * also how state an update has since corrupted is caught.
 *
 * `restore_state` reads a tree back as this VM's state, for a replacement whose state
 * version is unchanged. `migrate_state` reads it back as a plain table instead, hands it to
 * the module's `migrate(old_state, old_version)`, and validates what that returns. Both
 * refuse an entity this package does not own, so migration cannot acquire one.
 *
 * All three are preparation: they may read content and the world and may change neither.
 */
FoundryScriptStatus foundry_script_snapshot_state(FoundryScript *script, uint8_t *buffer,
                                                  size_t capacity, size_t *needed);
FoundryScriptStatus foundry_script_restore_state(FoundryScript *script,
                                                 const uint8_t *snapshot, size_t length);
FoundryScriptStatus foundry_script_migrate_state(FoundryScript *script,
                                                 const uint8_t *snapshot, size_t length,
                                                 uint32_t old_version);

/* -- Component migrations (saves.md §6) -------------------------------------------------
 *
 * The loaded module's `migrations` entries, in the module's own order of types (sorted by
 * spelling) and of versions (ascending). `migrate_component` runs the one for `type` at
 * `old_version`: it reads `old` into a plain table of field names, calls the function with
 * it as preparation (no world change), and writes the table it returns into `out`, a struct
 * of the type's layout the caller zeroed. A field the function leaves out stays zero; a key
 * that names no field, or a value of the wrong type or range, refuses the conversion whole.
 */
uint32_t foundry_script_migration_count(const FoundryScript *script);
int foundry_script_migration_at(const FoundryScript *script, uint32_t index,
                                FoundryScriptMigration *out);
FoundryScriptStatus foundry_script_migrate_component(FoundryScript *script,
                                                     FoundryComponentType type,
                                                     FoundryRecord old, uint32_t old_version,
                                                     void *out);

FoundryScriptStatus foundry_script_teardown(FoundryScript *script);
void foundry_script_destroy(FoundryScript *script);
void foundry_script_fail_next_allocation(FoundryScript *script);
/* Test-only: fail after this many additional successful Lua allocations. */
void foundry_script_fail_after_allocations(FoundryScript *script,
                                           size_t successful_allocations);
void foundry_script_clear_allocation_failure(FoundryScript *script);
void foundry_script_inject_result_failure(FoundryScript *script, uint8_t enabled);
void foundry_script_inject_compile_failure(FoundryScript *script, uint8_t enabled);
const char *foundry_script_diagnostic(const FoundryScript *script,
                                      size_t *length);
/* Why the last invocation stopped, and the source line it stopped on when Lua knew one.
 * Zero means no line was available, which a diagnostic reports as an absence. */
FoundryScriptCategory foundry_script_category(const FoundryScript *script);
uint32_t foundry_script_error_line(const FoundryScript *script);
/* The module that line is in, or NULL for the entry. */
const char *foundry_script_error_file(const FoundryScript *script);
const FoundryScriptFiles *foundry_script_files(const FoundryScript *script);
/* For a replacement, once it has loaded: reads and compiles the modules that `running` has given to
 * jobs, so that a broken one refuses the replacement as any other file does. One that content no
 * longer has is passed over. */
FoundryScriptStatus foundry_script_carry_jobs(FoundryScript *script, const FoundryScript *running);
/* Engine calls the most recent invocation made. For tests and the budget's own evidence. */
uint32_t foundry_script_abi_calls(const FoundryScript *script);
/* Copies current/high-water budget measurements without entering Lua. */
void foundry_script_metrics(const FoundryScript *script, FoundryScriptMetrics *out);

#endif
