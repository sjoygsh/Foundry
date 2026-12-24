/* Background work (docs/design/lua-3d.md §10, ADR-0106): `foundry.job_start`, `job_poll` and
 * `job_release` on the script's side, and the function that the host's pool runs.
 *
 * A job is a module that returns a function from bytes to bytes. All it needs goes in with it as one
 * block, since no call works on the pool's thread:
 *
 *     JobInput, the module's name and a zero, its text, the bytes it is given.
 *
 * Its answer and the whole heap of its VM are the job's output. So the two sides share no memory at
 * all, and the only code they share keeps nothing between calls. */

#include "bridge_private.h"

#include "lauxlib.h"

#include <stdio.h>
#include <string.h>

typedef struct JobInput {
    uint64_t name_length;
    uint64_t text_length;
    uint64_t bytes_length;
    /* `core.trig` is code, and may be called anywhere. */
    FoundryScriptMath math;
} JobInput;

/* -- On the pool ------------------------------------------------------------------------ */

static void answer_with(uint8_t *output, uint64_t size, int failed, const char *bytes, size_t length) {
    FoundryScriptJobAnswer answer = {0, 0, 0};
    size_t room = (size_t)size - sizeof(answer);
    answer.failed = failed ? 1u : 0u;
    answer.length = length < room ? length : room;
    /* An answer is still in the heap, which begins where the answer is to go. */
    memmove(output + sizeof(answer), bytes, (size_t)answer.length);
    memcpy(output, &answer, sizeof(answer));
}

FoundryResult foundry_script_job_run(const void *input, uint64_t input_size, void *output,
                                     uint64_t output_size) {
    FoundryScriptConfig config;
    FoundryScriptJobHeap heap;
    const FoundryScriptJobHeap *outer;
    FoundryScript *script = NULL;
    FoundryScriptStatus status;
    JobInput given;
    const char *name, *text;
    char why[512];
    int length;

    if (input == NULL || output == NULL || input_size < sizeof(given) ||
        output_size < sizeof(FoundryScriptJobAnswer) + 1u) {
        return FOUNDRY_ERR_INVALID_ARGUMENT;
    }
    memcpy(&given, input, sizeof(given));
    name = (const char *)input + sizeof(given);
    text = name + given.name_length + 1u;

    memset(&config, 0, sizeof(config));
    config.allocator = foundry_script_job_heap_resize;
    config.allocator_userdata = &heap;
    config.heap_limit = (size_t)output_size;
    config.instruction_limit = FOUNDRY_SCRIPT_JOB_INSTRUCTIONS;
    config.hook_period = FOUNDRY_SCRIPT_DEFAULT_HOOK_PERIOD;
    config.fail_after_allocations = FOUNDRY_SCRIPT_NEVER_FAIL;
    config.binding = 3u;
    config.math = &given.math;
    config.job = 1u;

    status = FOUNDRY_SCRIPT_MEMORY_LIMIT;
    /* Put back after, not cleared: a job may run on a thread that has a script of its own under way. */
    outer = foundry_script_job_heap_run(&heap);
    if (foundry_script_job_heap_init(&heap, (uint8_t *)output + sizeof(FoundryScriptJobAnswer),
                                     (size_t)output_size - sizeof(FoundryScriptJobAnswer)) &&
        foundry_script_create(&script, &config) == FOUNDRY_SCRIPT_OK) {
        status = foundry_script_run_bytes(script, text, (size_t)given.text_length, name,
                                          text + given.text_length, (size_t)given.bytes_length);
    }
    (void)foundry_script_job_heap_run(outer);
    /* The VM is never closed: it owns nothing outside its heap, and goes with it. */
    if (status == FOUNDRY_SCRIPT_OK) {
        answer_with((uint8_t *)output, output_size, 0, script->job_answer, script->job_answer_length);
        return FOUNDRY_OK;
    }
    if (status == FOUNDRY_SCRIPT_MEMORY_LIMIT) {
        length = snprintf(why, sizeof(why), "memory_limit: %s: a job has %u MiB for everything it makes",
                          name, (unsigned)(FOUNDRY_SCRIPT_JOB_HEAP >> 20));
    } else if (status == FOUNDRY_SCRIPT_INSTRUCTION_LIMIT) {
        length = snprintf(why, sizeof(why), "instruction_limit: %s: a job may run %u instructions", name,
                          (unsigned)FOUNDRY_SCRIPT_JOB_INSTRUCTIONS);
    } else if (script->error_line != 0) {
        length = snprintf(why, sizeof(why), "%s:%u: %s", name, (unsigned)script->error_line,
                          script->diagnostic);
    } else {
        length = snprintf(why, sizeof(why), "%s: %s", name, script->diagnostic);
    }
    if (length < 0) {
        length = 0;
    } else if ((size_t)length >= sizeof(why)) {
        length = (int)sizeof(why) - 1;
    }
    answer_with((uint8_t *)output, output_size, 1, why, (size_t)length);
    return FOUNDRY_OK;
}

/* -- In the script ---------------------------------------------------------------------- */

static FoundryScript *enter_running(lua_State *state, const char *fn) {
    FoundryScript *script = foundry_script_enter(state, fn);
    if (script->phase == FOUNDRY_SCRIPT_PHASE_PREPARE) {
        luaL_error(state, "contract: %s: may be called only in setup, update or frame", fn);
    }
    return script;
}

/* As a row's failures are: what a correct script meets is an answer. */
static int answer_failure(lua_State *state, FoundryScript *script, const char *fn, FoundryResult result) {
    if (result != FOUNDRY_ERR_LIMIT && result != FOUNDRY_ERR_REFUSED &&
        result != FOUNDRY_ERR_UNAVAILABLE) {
        return foundry_script_raise_result(state, script, fn, result);
    }
    lua_pushnil(state);
    lua_pushstring(state, foundry_script_result_label(result));
    return 2;
}

static int call_start(lua_State *state) {
    static const char fn[] = "foundry.job_start";
    FoundryScript *script = enter_running(state, fn);
    const FoundryScriptFile *file = NULL;
    const char *text, *bytes;
    size_t text_length = 0, bytes_length = 0, name_length;
    lua_Integer after;
    JobInput given;
    FoundryJobDesc desc;
    FoundryJob job = {0};
    FoundryResult result;
    uint8_t *input, *at;

    if (lua_gettop(state) != 3) {
        return luaL_error(state, "invalid_argument: %s: takes a module's id, a string of bytes, and in how many ticks its answer is wanted", fn);
    }
    if (lua_type(state, 2) != LUA_TSTRING) {
        return luaL_error(state, "invalid_argument: %s: argument 2 must be a string", fn);
    }
    bytes = lua_tolstring(state, 2, &bytes_length);
    if (bytes_length > FOUNDRY_SCRIPT_MAX_PACKED) {
        return luaL_error(state, "invalid_argument: %s: argument 2 is longer than 1 MiB", fn);
    }
    if (!lua_isinteger(state, 3)) {
        return luaL_error(state, "invalid_argument: %s: argument 3 must be an integer", fn);
    }
    after = lua_tointeger(state, 3);
    if (after < 0 || after > (lua_Integer)UINT32_MAX) {
        return luaL_error(state, "invalid_argument: %s: argument 3 is out of range", fn);
    }
    text = foundry_script_job_module(state, script, fn, 1, &file, &text_length);
    if (!foundry_script_made_room(script)) {
        return answer_failure(state, script, fn, FOUNDRY_ERR_LIMIT);
    }

    /* One block, which the host copies. */
    name_length = strlen(file->name);
    memset(&given, 0, sizeof(given));
    given.name_length = name_length;
    given.text_length = text_length;
    given.bytes_length = bytes_length;
    given.math = *script->math;
    memset(&desc, 0, sizeof(desc));
    desc.size = (uint32_t)sizeof(desc);
    desc.after_ticks = (uint32_t)after;
    desc.run = foundry_script_job_run;
    desc.input_size = sizeof(given) + name_length + 1u + text_length + bytes_length;
    desc.output_size = FOUNDRY_SCRIPT_JOB_OUTPUT;
    foundry_script_charge_work(state, desc.input_size / FOUNDRY_SCRIPT_BYTES_PER_INSTRUCTION);
    input = (uint8_t *)lua_newuserdatauv(state, (size_t)desc.input_size, 0);
    at = input;
    memcpy(at, &given, sizeof(given));
    at += sizeof(given);
    memcpy(at, file->name, name_length + 1u);
    at += name_length + 1u;
    memcpy(at, text, text_length);
    memcpy(at + text_length, bytes, bytes_length);
    desc.input = input;

    foundry_script_charge(state, script, fn);
    result = script->api10->job_start == NULL ? FOUNDRY_ERR_UNAVAILABLE
                                              : script->api10->job_start(script->self, &desc, &job);
    if (result != FOUNDRY_OK) {
        return answer_failure(state, script, fn, result);
    }
    /* Before Lua has it, since making the value may fail. */
    foundry_script_made_add(script, SCRIPT_MADE_JOB, job.bits);
    foundry_script_push_value(state, TAG_JOB, job.bits, 0);
    return 1;
}

static FoundryJob check_job(lua_State *state, const char *fn) {
    const ScriptValue *value = lua_gettop(state) == 1 ? foundry_script_test_value(state, 1) : NULL;
    FoundryJob job;
    if (value == NULL || value->tag != TAG_JOB) {
        luaL_error(state, "invalid_argument: %s: takes a job", fn);
    }
    job.bits = value->bits;
    return job;
}

static int call_poll(lua_State *state) {
    static const char fn[] = "foundry.job_poll";
    FoundryScript *script = enter_running(state, fn);
    FoundryJob job = check_job(state, fn);
    FoundryJobStatus status;
    FoundryScriptJobAnswer answer;
    FoundryResult result;

    memset(&status, 0, sizeof(status));
    status.size = (uint32_t)sizeof(status);
    foundry_script_charge(state, script, fn);
    result = script->api10->job_poll == NULL ? FOUNDRY_ERR_UNAVAILABLE
                                             : script->api10->job_poll(job, &status);
    if (result != FOUNDRY_OK) {
        return answer_failure(state, script, fn, result);
    }
    if (status.state == FOUNDRY_WORK_PENDING) {
        lua_pushliteral(state, "pending");
        return 1;
    }
    memset(&answer, 0, sizeof(answer));
    if (status.state == FOUNDRY_WORK_SUCCEEDED && status.output_size >= sizeof(answer)) {
        memcpy(&answer, status.output, sizeof(answer));
    }
    if (status.state != FOUNDRY_WORK_SUCCEEDED || status.output_size < sizeof(answer) ||
        answer.length > status.output_size - sizeof(answer)) {
        lua_pushliteral(state, "failed");
        lua_pushstring(state, foundry_script_result_label(
                                  status.result == FOUNDRY_OK ? FOUNDRY_ERR_INTERNAL : status.result));
        return 2;
    }
    foundry_script_charge_work(state, answer.length / FOUNDRY_SCRIPT_BYTES_PER_INSTRUCTION);
    lua_pushstring(state, answer.failed ? "failed" : "succeeded");
    lua_pushlstring(state, (const char *)status.output + sizeof(answer), (size_t)answer.length);
    return 2;
}

static int call_release(lua_State *state) {
    static const char fn[] = "foundry.job_release";
    FoundryScript *script = enter_running(state, fn);
    FoundryJob job = check_job(state, fn);
    FoundryResult result;
    foundry_script_charge(state, script, fn);
    result = script->api10->job_release == NULL ? FOUNDRY_ERR_UNAVAILABLE
                                                : script->api10->job_release(job);
    if (result != FOUNDRY_OK) {
        return answer_failure(state, script, fn, result);
    }
    foundry_script_made_forget(script, SCRIPT_MADE_JOB, job.bits);
    lua_pushboolean(state, 1);
    return 1;
}

static const luaL_Reg jobs[] = {
    {"job_start", call_start},
    {"job_poll", call_poll},
    {"job_release", call_release},
    {NULL, NULL},
};

void foundry_script_install_jobs(lua_State *state) {
    luaL_setfuncs(state, jobs, 0);
}
