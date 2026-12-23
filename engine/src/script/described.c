/*
 * The one function behind every call binding 3 describes (ADR-0110; lua-3d.md §3).
 *
 * It reads the arguments by the call's description into zeroed storage, lets the thunk make the
 * call, and pushes what came back. Everything that can raise happens before the thunk or after
 * it, never during (scripting.md §4).
 *
 * **Misuse raises and circumstance answers.** An argument of the wrong kind, a call at the wrong
 * time or a stale handle is a mistake in the script. A refusal, a limit or an absence is something
 * a correct script meets, so it gets `nil` and the result's name.
 */

#include "bridge_private.h"

#include "lauxlib.h"

#include <stdio.h>
#include <string.h>

/* Where in the arguments a value is, for a message: "argument 1.position.x". */
typedef struct Path {
    const struct Path *parent;
    /* A field's name, or NULL for a position. */
    const char *name;
    uint32_t index;
} Path;

static size_t write_path(const Path *path, char *text, size_t capacity) {
    size_t used = 0;
    int written;
    if (path->parent != NULL) {
        used = write_path(path->parent, text, capacity);
        if (used >= capacity) {
            return used;
        }
    }
    if (path->name != NULL) {
        written = snprintf(text + used, capacity - used, ".%s", path->name);
    } else if (path->parent != NULL) {
        written = snprintf(text + used, capacity - used, "[%u]", (unsigned)path->index);
    } else {
        written = snprintf(text, capacity, "argument %u", (unsigned)path->index);
    }
    return written < 0 ? used : used + (size_t)written;
}

static int refuse(lua_State *state, const ScriptCall *call, const Path *path, const char *problem) {
    char text[160];
    (void)write_path(path, text, sizeof(text));
    return luaL_error(state, "invalid_argument: %s: %s %s", call->name, text, problem);
}

static int refuse_kind(lua_State *state, const ScriptCall *call, const Path *path,
                       const char *what) {
    char text[160];
    (void)write_path(path, text, sizeof(text));
    return luaL_error(state, "invalid_argument: %s: %s must be %s", call->name, text, what);
}

/* -- In -------------------------------------------------------------------------------- */

static void write_integer(uint8_t *into, uint64_t value, uint32_t width) {
    switch (width) {
        case 1: { uint8_t narrow = (uint8_t)value; memcpy(into, &narrow, 1); break; }
        case 4: { uint32_t narrow = (uint32_t)value; memcpy(into, &narrow, 4); break; }
        default: memcpy(into, &value, 8); break;
    }
}

static void read_integer(lua_State *state, const ScriptCall *call, int index,
                         const ScriptType *type, uint8_t *into, const Path *path) {
    uint64_t value;
    if (!lua_isinteger(state, index)) {
        /* An unsigned value past Lua's integers is a value of its own (scripting.md §7). */
        const ScriptValue *wide = foundry_script_test_value(state, index);
        if (wide == NULL || wide->tag != TAG_U64) {
            refuse_kind(state, call, path, type->what);
            return;
        }
        if (type->is_signed || type->width != 8u) {
            refuse(state, call, path, "is out of range");
        }
        write_integer(into, wide->bits, 8u);
        return;
    }
    value = (uint64_t)lua_tointeger(state, index);
    if (type->is_signed) {
        lua_Integer given = lua_tointeger(state, index);
        if (type->width == 4u && (given < INT32_MIN || given > INT32_MAX)) {
            refuse(state, call, path, "is out of range");
        }
    } else if (lua_tointeger(state, index) < 0 ||
               (type->width < 8u && value >> (type->width * 8u) != 0)) {
        refuse(state, call, path, "is out of range");
    }
    write_integer(into, value, type->width);
}

static void read_float(lua_State *state, const ScriptCall *call, int index,
                       const ScriptType *type, uint8_t *into, const Path *path) {
    double value;
    if (lua_type(state, index) != LUA_TNUMBER) {
        refuse_kind(state, call, path, type->what);
    }
    value = (double)lua_tonumber(state, index);
    if (value - value != 0.0) {
        refuse(state, call, path, "is not finite");
    }
    if (type->width == 4u) {
        float narrow;
        if (value > 3.4028234663852886e38 || value < -3.4028234663852886e38) {
            refuse(state, call, path, "is too large");
        }
        narrow = (float)value;
        memcpy(into, &narrow, sizeof(narrow));
    } else {
        memcpy(into, &value, sizeof(value));
    }
}

static void read_name(lua_State *state, const ScriptCall *call, int index,
                      const ScriptType *type, uint8_t *into, const Path *path) {
    size_t length = 0;
    const char *given;
    uint32_t i;
    if (lua_type(state, index) != LUA_TSTRING) {
        refuse_kind(state, call, path, type->what);
    }
    given = lua_tolstring(state, index, &length);
    for (i = 0; i < type->names->count; ++i) {
        const ScriptName *name = &type->names->items[i];
        if (strlen(name->text) == length && memcmp(name->text, given, length) == 0) {
            write_integer(into, name->value, type->width);
            return;
        }
    }
    {
        /* A short list is worth reading out; a hundred keys are not. */
        char problem[256];
        size_t used = (size_t)snprintf(problem, sizeof(problem), "is not a name this call knows");
        if (type->names->count <= 12u) {
            for (i = 0; i < type->names->count && used < sizeof(problem); ++i) {
                used += (size_t)snprintf(problem + used, sizeof(problem) - used, "%s%s",
                                         i == 0 ? "; it takes " : ", ", type->names->items[i].text);
            }
        }
        refuse(state, call, path, problem);
    }
}

static void read_struct(lua_State *state, FoundryScript *script, const ScriptCall *call, int index,
                        const ScriptStruct *type, uint8_t *into, const Path *path);

/* A widget is known by a name, and the host keeps each mod's names apart. FNV-1a, never zero, which
 * the ABI refuses. */
static uint64_t widget_id(FoundryStr name) {
    uint64_t hash = UINT64_C(14695981039346656037);
    uint64_t i;
    for (i = 0; i < name.len; ++i) {
        hash = (hash ^ name.ptr[i]) * UINT64_C(1099511628211);
    }
    return hash == 0 ? 1u : hash;
}

/* `index` is absolute. What a FoundryStr points at is kept alive by the arguments, which stay on
 * the stack until the call has returned. */
static void read_value(lua_State *state, FoundryScript *script, const ScriptCall *call, int index,
                       const ScriptType *type, uint8_t *into, const Path *path) {
    switch (type->kind) {
        case SCRIPT_KIND_INTEGER:
            read_integer(state, call, index, type, into, path);
            break;
        case SCRIPT_KIND_FLOAT:
            read_float(state, call, index, type, into, path);
            break;
        case SCRIPT_KIND_FLAG:
            if (lua_type(state, index) != LUA_TBOOLEAN) {
                refuse_kind(state, call, path, type->what);
            }
            *into = lua_toboolean(state, index) ? 1u : 0u;
            break;
        case SCRIPT_KIND_TEXT: {
            FoundryStr text;
            if (lua_type(state, index) != LUA_TSTRING) {
                refuse_kind(state, call, path, type->what);
            }
            text = foundry_script_check_text(state, script, index, call->name);
            memcpy(into, &text, sizeof(text));
            break;
        }
        case SCRIPT_KIND_ID:
        case SCRIPT_KIND_SCHEMA: {
            uint64_t hash = 0;
            if (!foundry_script_read_id(state, script, index, type->kind == SCRIPT_KIND_SCHEMA,
                                        call->name, &hash)) {
                refuse_kind(state, call, path, type->what);
            }
            memcpy(into, &hash, sizeof(hash));
            break;
        }
        case SCRIPT_KIND_WIDGET: {
            uint64_t hash;
            if (lua_type(state, index) != LUA_TSTRING) {
                refuse_kind(state, call, path, type->what);
            }
            hash = widget_id(foundry_script_check_text(state, script, index, call->name));
            memcpy(into, &hash, sizeof(hash));
            break;
        }
        case SCRIPT_KIND_HANDLE: {
            const ScriptValue *value = foundry_script_test_value(state, index);
            if (value == NULL || value->tag != type->tag) {
                refuse_kind(state, call, path, type->what);
                return;
            }
            if (value->serial != 0 && value->serial != script->invocation) {
                char text[160];
                (void)write_path(path, text, sizeof(text));
                luaL_error(state, "stale_handle: %s: %s belongs to an earlier invocation; look it up again",
                           call->name, text);
            }
            memcpy(into, &value->bits, sizeof(value->bits));
            break;
        }
        case SCRIPT_KIND_NAME:
            read_name(state, call, index, type, into, path);
            break;
        case SCRIPT_KIND_STRUCT:
            read_struct(state, script, call, index, type->fields, into, path);
            break;
        case SCRIPT_KIND_NAME_BITS:
        case SCRIPT_KIND_NAME_SET:
            /* `calls.zig` builds no row that reads one. */
            refuse(state, call, path, "cannot be given");
            break;
    }
}

static int is_field(const ScriptStruct *type, const char *name, size_t length) {
    uint32_t i;
    for (i = 0; i < type->field_count; ++i) {
        if (strlen(type->fields[i].name) == length &&
            memcmp(type->fields[i].name, name, length) == 0) {
            return 1;
        }
    }
    return 0;
}

static void read_field(lua_State *state, FoundryScript *script, const ScriptCall *call, int index,
                       const ScriptField *field, uint8_t *into, const Path *path) {
    uint32_t i;
    if (field->count == 0) {
        read_value(state, script, call, index, &field->type, into + field->offset, path);
        return;
    }
    (void)foundry_script_unwrap(state, index);
    if (lua_type(state, index) != LUA_TTABLE) {
        refuse_kind(state, call, path, "a table");
    }
    for (i = 0; i < field->count; ++i) {
        Path item = {path, NULL, i + 1u};
        if (field->keys != NULL) {
            item.name = field->keys->items[i].text;
            lua_pushstring(state, item.name);
        } else {
            lua_pushinteger(state, (lua_Integer)i + 1);
        }
        lua_rawget(state, index);
        read_value(state, script, call, lua_gettop(state), &field->type,
                   into + field->offset + i * field->stride, &item);
        lua_pop(state, 1);
    }
}

static void read_struct(lua_State *state, FoundryScript *script, const ScriptCall *call, int index,
                        const ScriptStruct *type, uint8_t *into, const Path *path) {
    uint32_t i;
    (void)foundry_script_unwrap(state, index);
    if (lua_type(state, index) != LUA_TTABLE) {
        refuse_kind(state, call, path, "a table");
    }
    luaL_checkstack(state, 4, "a described call");
    /* A key the struct lacks is a misspelling, and would otherwise be a default nobody asked for. */
    lua_pushnil(state);
    while (lua_next(state, index) != 0) {
        size_t length = 0;
        const char *name;
        if (lua_type(state, -2) != LUA_TSTRING) {
            refuse(state, call, path, "has a key that is not a name");
        }
        name = lua_tolstring(state, -2, &length);
        if (!is_field(type, name, length)) {
            char problem[160];
            (void)snprintf(problem, sizeof(problem), "has no field '%.64s'", name);
            refuse(state, call, path, problem);
        }
        lua_pop(state, 1);
    }
    if (type->sized) {
        memcpy(into, &type->size, sizeof(type->size));
    }
    for (i = 0; i < type->field_count; ++i) {
        const ScriptField *field = &type->fields[i];
        Path at = {path, field->name, 0};
        lua_pushstring(state, field->name);
        if (lua_rawget(state, index) == LUA_TNIL) {
            if (!type->sized) {
                refuse(state, call, &at, "is missing");
            }
        } else {
            read_field(state, script, call, lua_gettop(state), field, into, &at);
        }
        lua_pop(state, 1);
    }
}

/* -- Out ------------------------------------------------------------------------------- */

static uint64_t load_integer(const uint8_t *from, uint32_t width) {
    if (width == 1u) {
        return *from;
    }
    if (width == 4u) {
        uint32_t narrow;
        memcpy(&narrow, from, sizeof(narrow));
        return narrow;
    }
    {
        uint64_t value;
        memcpy(&value, from, sizeof(value));
        return value;
    }
}

static void push_struct(lua_State *state, FoundryScript *script, const ScriptCall *call,
                        const ScriptStruct *type, const uint8_t *from);

static void push_out(lua_State *state, FoundryScript *script, const ScriptCall *call,
                     const ScriptType *type, const uint8_t *from) {
    uint32_t i;
    switch (type->kind) {
        case SCRIPT_KIND_INTEGER: {
            uint64_t value = load_integer(from, type->width);
            if (!type->is_signed) {
                foundry_script_push_u64(state, value);
            } else if (type->width == 4u) {
                int32_t narrow;
                memcpy(&narrow, from, sizeof(narrow));
                lua_pushinteger(state, (lua_Integer)narrow);
            } else {
                int64_t wide;
                memcpy(&wide, from, sizeof(wide));
                lua_pushinteger(state, (lua_Integer)wide);
            }
            break;
        }
        case SCRIPT_KIND_FLOAT:
            if (type->width == 4u) {
                float narrow;
                memcpy(&narrow, from, sizeof(narrow));
                lua_pushnumber(state, (lua_Number)narrow);
            } else {
                double wide;
                memcpy(&wide, from, sizeof(wide));
                lua_pushnumber(state, (lua_Number)wide);
            }
            break;
        case SCRIPT_KIND_FLAG:
            lua_pushboolean(state, *from != 0);
            break;
        case SCRIPT_KIND_TEXT: {
            FoundryStr text;
            memcpy(&text, from, sizeof(text));
            foundry_script_push_text(state, script, text, call->name);
            break;
        }
        case SCRIPT_KIND_ID:
            foundry_script_push_value(state, TAG_ID, load_integer(from, 8u), 0);
            break;
        case SCRIPT_KIND_SCHEMA:
            foundry_script_push_value(state, TAG_SCHEMA, load_integer(from, 8u), 0);
            break;
        case SCRIPT_KIND_HANDLE:
            foundry_script_push_value(state, type->tag, load_integer(from, 8u), type->scoped);
            break;
        case SCRIPT_KIND_NAME: {
            uint64_t value = load_integer(from, type->width);
            for (i = 0; i < type->names->count; ++i) {
                if (type->names->items[i].value == value) {
                    lua_pushstring(state, type->names->items[i].text);
                    return;
                }
            }
            /* A later host may answer a number this build has no name for. */
            lua_pushliteral(state, "unknown");
            break;
        }
        case SCRIPT_KIND_NAME_BITS:
        case SCRIPT_KIND_NAME_SET:
            lua_createtable(state, 0, 0);
            for (i = 0; i < type->names->count; ++i) {
                uint64_t bit = type->names->items[i].value;
                uint64_t word = 0;
                if (bit >= (uint64_t)type->width * 8u) {
                    continue;
                }
                word = type->kind == SCRIPT_KIND_NAME_BITS ? load_integer(from, type->width)
                                                          : load_integer(from + bit / 64u * 8u, 8u);
                if ((word >> (bit % 64u)) & 1u) {
                    lua_pushboolean(state, 1);
                    lua_setfield(state, -2, type->names->items[i].text);
                }
            }
            break;
        case SCRIPT_KIND_STRUCT:
            push_struct(state, script, call, type->fields, from);
            break;
        case SCRIPT_KIND_WIDGET:
            /* `calls.zig` builds no row that answers one: a name does not come back from it. */
            lua_pushnil(state);
            break;
    }
}

static void push_struct(lua_State *state, FoundryScript *script, const ScriptCall *call,
                        const ScriptStruct *type, const uint8_t *from) {
    uint32_t i, item;
    luaL_checkstack(state, 4, "a described call");
    lua_createtable(state, 0, (int)type->field_count);
    for (i = 0; i < type->field_count; ++i) {
        const ScriptField *field = &type->fields[i];
        const uint8_t *at = from + field->offset;
        if (field->count == 0) {
            push_out(state, script, call, &field->type, at);
        } else {
            lua_createtable(state, field->keys == NULL ? (int)field->count : 0,
                            field->keys == NULL ? 0 : (int)field->count);
            for (item = 0; item < field->count; ++item) {
                push_out(state, script, call, &field->type, at + item * field->stride);
                if (field->keys != NULL) {
                    lua_setfield(state, -2, field->keys->items[item].text);
                } else {
                    lua_rawseti(state, -2, (lua_Integer)item + 1);
                }
            }
        }
        lua_setfield(state, -2, field->name);
    }
}

/* -- The call -------------------------------------------------------------------------- */

static void check_time(lua_State *state, const FoundryScript *script, const ScriptCall *call) {
    if ((call->when >> script->phase) & 1u) {
        return;
    }
    {
        /* In the order a script meets them; `update` and `frame` are what an author knows them by. */
        static const char *const places[] = {"while it loads", "update", "frame"};
        char where[64];
        size_t used = 0;
        uint32_t i;
        where[0] = '\0';
        for (i = 0; i < 3u; ++i) {
            if ((call->when >> i) & 1u) {
                used += (size_t)snprintf(where + used, sizeof(where) - used, "%s%s",
                                         used == 0 ? "" : " or ", places[i]);
            }
        }
        luaL_error(state, "contract: %s: may be called only in %s", call->name, where);
    }
}

/* `nil, name` for what a correct script meets; raises for a mistake or a failure. */
static int answer_failure(lua_State *state, FoundryScript *script, const ScriptCall *call,
                          FoundryResult result) {
    switch (result) {
        case FOUNDRY_END:
        case FOUNDRY_ERR_NOT_FOUND:
        case FOUNDRY_ERR_UNAVAILABLE:
        case FOUNDRY_ERR_UNSUPPORTED:
        case FOUNDRY_ERR_LIMIT:
        case FOUNDRY_ERR_REFUSED:
            lua_pushnil(state);
            lua_pushstring(state, foundry_script_result_label(result));
            return 2;
        default:
            return foundry_script_raise_result(state, script, call->name, result);
    }
}

static int described_call(lua_State *state) {
    const ScriptCall *call = (const ScriptCall *)lua_touserdata(state, lua_upvalueindex(1));
    FoundryScript *script = foundry_script_enter(state, call->name);
    union {
        uint8_t bytes[FOUNDRY_SCRIPT_CALL_STORAGE];
        uint64_t word;
        double number;
        void *pointer;
    } storage;
    FoundryResult result;
    uint32_t i;
    int given = lua_gettop(state), taken = 0, pushed = 0;

    check_time(state, script, call);
    memset(&storage, 0, sizeof(storage));
    for (i = 0; i < call->param_count; ++i) {
        const ScriptParam *param = &call->params[i];
        uint8_t *into = storage.bytes + param->offset;
        if (param->role == SCRIPT_ROLE_SELF) {
            memcpy(into, &script->self, sizeof(script->self));
        } else if (param->role == SCRIPT_ROLE_WIDGET) {
            /* The text that follows names the widget too, so it is read here and not used up. */
            Path path = {NULL, NULL, 0};
            path.index = (uint32_t)taken + 1u;
            if (taken >= given) {
                refuse_kind(state, call, &path, param->type.what);
            }
            read_value(state, script, call, taken + 1, &param->type, into, &path);
        } else if (param->role == SCRIPT_ROLE_IN) {
            Path path = {NULL, NULL, 0};
            taken += 1;
            path.index = (uint32_t)taken;
            if (taken > given) {
                refuse_kind(state, call, &path, param->type.what);
            }
            read_value(state, script, call, taken, &param->type, into, &path);
        } else if (param->type.kind == SCRIPT_KIND_STRUCT && param->type.fields->sized) {
            memcpy(into, &param->type.fields->size, sizeof(param->type.fields->size));
        }
    }
    if (given > taken) {
        return luaL_error(state, "invalid_argument: %s: takes %d argument%s, not %d", call->name,
                          taken, taken == 1 ? "" : "s", given);
    }

    foundry_script_charge(state, script, call->name);
    result = call->thunk(script->api10, storage.bytes);
    if (result != FOUNDRY_OK) {
        return answer_failure(state, script, call, result);
    }
    luaL_checkstack(state, (int)call->param_count + 1, "a described call");
    for (i = 0; i < call->param_count; ++i) {
        const ScriptParam *param = &call->params[i];
        if (param->role == SCRIPT_ROLE_OUT) {
            push_out(state, script, call, &param->type, storage.bytes + param->offset);
            pushed += 1;
        }
    }
    if (pushed == 0) {
        lua_pushboolean(state, 1);
        return 1;
    }
    return pushed;
}

void foundry_script_install_calls(lua_State *state, const ScriptCall *calls, uint32_t count) {
    uint32_t i;
    for (i = 0; i < count; ++i) {
        /* An upvalue, which nothing in the environment can name. */
        lua_pushlightuserdata(state, (void *)(uintptr_t)&calls[i]);
        lua_pushcclosure(state, described_call, 1);
        lua_setfield(state, -2, calls[i].name + sizeof(FOUNDRY_SCRIPT_NAME_PREFIX) - 1u);
    }
}
