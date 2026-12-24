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

#include <math.h>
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
        case 2: { uint16_t narrow = (uint16_t)value; memcpy(into, &narrow, 2); break; }
        case 4: { uint32_t narrow = (uint32_t)value; memcpy(into, &narrow, 4); break; }
        default: memcpy(into, &value, 8); break;
    }
}

static uint64_t load_integer(const uint8_t *from, uint32_t width) {
    if (width == 1u) {
        return *from;
    }
    if (width == 2u) {
        uint16_t half;
        memcpy(&half, from, sizeof(half));
        return half;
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
        lua_Integer most = (lua_Integer)(UINT64_MAX >> (65u - type->width * 8u));
        if (given > most || given < -most - 1) {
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

/* A column-major T * R * S, as the engine composes one (ADR-0048). */
static int compose(const FoundryTransform *from, FoundryMat4 *out) {
    double x = from->rotation.x, y = from->rotation.y, z = from->rotation.z, w = from->rotation.w;
    double length = sqrt(x * x + y * y + z * z + w * w);
    double scale[3];
    if (length < 1e-6) {
        return 0;
    }
    x /= length;
    y /= length;
    z /= length;
    w /= length;
    scale[0] = from->scale.x;
    scale[1] = from->scale.y;
    scale[2] = from->scale.z;
    out->elements[0] = (float)((1.0 - 2.0 * (y * y + z * z)) * scale[0]);
    out->elements[1] = (float)(2.0 * (x * y + w * z) * scale[0]);
    out->elements[2] = (float)(2.0 * (x * z - w * y) * scale[0]);
    out->elements[3] = 0.0f;
    out->elements[4] = (float)(2.0 * (x * y - w * z) * scale[1]);
    out->elements[5] = (float)((1.0 - 2.0 * (x * x + z * z)) * scale[1]);
    out->elements[6] = (float)(2.0 * (y * z + w * x) * scale[1]);
    out->elements[7] = 0.0f;
    out->elements[8] = (float)(2.0 * (x * z + w * y) * scale[2]);
    out->elements[9] = (float)(2.0 * (y * z - w * x) * scale[2]);
    out->elements[10] = (float)((1.0 - 2.0 * (x * x + y * y)) * scale[2]);
    out->elements[11] = 0.0f;
    out->elements[12] = from->translation.x;
    out->elements[13] = from->translation.y;
    out->elements[14] = from->translation.z;
    out->elements[15] = 1.0f;
    return 1;
}

static void read_matrix(lua_State *state, FoundryScript *script, const ScriptCall *call, int index,
                        const ScriptType *type, uint8_t *into, const Path *path) {
    FoundryMat4 matrix;
    FoundryTransform transform;
    uint32_t i;
    (void)foundry_script_unwrap(state, index);
    if (lua_type(state, index) != LUA_TTABLE) {
        refuse_kind(state, call, path, type->what);
    }
    if (lua_rawlen(state, index) == 0) {
        read_struct(state, script, call, index, type->fields, (uint8_t *)&transform, path);
        if (!compose(&transform, &matrix)) {
            refuse(state, call, path, "has a rotation of no length");
        }
    } else {
        ScriptType number = {0};
        if (lua_rawlen(state, index) != 16u) {
            refuse_kind(state, call, path, type->what);
        }
        number.kind = SCRIPT_KIND_FLOAT;
        number.width = 4u;
        number.what = "a number";
        for (i = 0; i < 16u; ++i) {
            Path item = {path, NULL, i + 1u};
            lua_rawgeti(state, index, (lua_Integer)i + 1);
            read_float(state, call, lua_gettop(state), &number, (uint8_t *)&matrix.elements[i], &item);
            lua_pop(state, 1);
        }
    }
    memcpy(into, &matrix, sizeof(matrix));
}

/* A set of names, each `true`, or `false` for what leaving it out says too. */
static void read_bits(lua_State *state, const ScriptCall *call, int index, const ScriptType *type,
                      uint8_t *into, const Path *path) {
    uint64_t bits = 0;
    uint32_t i;
    (void)foundry_script_unwrap(state, index);
    if (lua_type(state, index) != LUA_TTABLE) {
        refuse_kind(state, call, path, type->what);
    }
    lua_pushnil(state);
    while (lua_next(state, index) != 0) {
        const char *name = lua_type(state, -2) == LUA_TSTRING ? lua_tostring(state, -2) : "";
        Path at = {path, name, 0};
        for (i = 0; i < type->names->count && strcmp(type->names->items[i].text, name) != 0; ++i) {
        }
        if (i == type->names->count) {
            refuse(state, call, path, "has a name this call does not know");
        }
        if (lua_type(state, -1) != LUA_TBOOLEAN) {
            refuse_kind(state, call, &at, "a boolean");
        }
        if (lua_toboolean(state, -1)) {
            bits |= (uint64_t)1 << type->names->items[i].value;
        }
        lua_pop(state, 1);
    }
    write_integer(into, bits, type->width);
}

/* Memory for the call, which lives until it has answered. What fits is in the script's own record, since
 * most calls want a few bytes and collecting them would cost more than the call. The rest is Lua's: each
 * block keeps the one before it, and the last is in a stack slot of its own, so taking one leaves the
 * stack as it was. */
static uint8_t *scratch(lua_State *state, FoundryScript *script, uint32_t count, uint32_t stride) {
    size_t size = (size_t)count * stride;
    uint8_t *memory;
    if (size <= sizeof(script->small) - script->small_used) {
        memory = (uint8_t *)script->small + script->small_used;
        memset(memory, 0, size);
        script->small_used += ((uint32_t)size + 7u) & ~7u;
        return memory;
    }
    luaL_checkstack(state, 2, "a described call");
    memory = (uint8_t *)lua_newuserdatauv(state, size, 1);
    memset(memory, 0, size);
    lua_pushvalue(state, script->scratch);
    (void)lua_setiuservalue(state, -2, 1);
    lua_replace(state, script->scratch);
    return memory;
}

/* Many numbers, `stride` bytes of them to a value. A string's bytes are read where they are, since
 * the argument that holds it stays until the call returns; every machine Foundry runs on keeps its
 * numbers little end first, as the string has them. */
static uint32_t read_flat(lua_State *state, FoundryScript *script, const ScriptCall *call, int index,
                          const ScriptType *number, uint32_t stride, const uint8_t **out,
                          const Path *path) {
    uint32_t each = stride / number->width;
    char problem[96];
    size_t given, i;
    uint8_t *memory;
    if (lua_type(state, index) == LUA_TSTRING) {
        const char *bytes = lua_tolstring(state, index, &given);
        if (given == 0) {
            refuse(state, call, path, "is empty");
        }
        if (given % stride != 0) {
            (void)snprintf(problem, sizeof(problem), "must have %u bytes for each value",
                           (unsigned)stride);
            refuse(state, call, path, problem);
        }
        foundry_script_charge_work(state, given / FOUNDRY_SCRIPT_BYTES_PER_INSTRUCTION);
        *out = (const uint8_t *)bytes;
        if ((uintptr_t)bytes % number->width != 0) {
            memory = scratch(state, script, (uint32_t)(given / stride), stride);
            memcpy(memory, bytes, given);
            *out = memory;
        }
        return (uint32_t)(given / stride);
    }
    (void)foundry_script_unwrap(state, index);
    if (lua_type(state, index) != LUA_TTABLE) {
        refuse_kind(state, call, path, "a table of numbers or a string of their bytes");
    }
    given = (size_t)lua_rawlen(state, index);
    if (given == 0) {
        refuse(state, call, path, "is empty");
    }
    if (given % each != 0) {
        (void)snprintf(problem, sizeof(problem), "must have %u numbers for each value", (unsigned)each);
        refuse(state, call, path, problem);
    }
    /* Before the memory, so that a table that claims a great length costs nothing. */
    foundry_script_charge_work(state, given);
    memory = scratch(state, script, (uint32_t)given, number->width);
    for (i = 0; i < given; ++i) {
        Path item = {path, NULL, (uint32_t)i + 1u};
        uint8_t *into = memory + i * number->width;
        lua_rawgeti(state, index, (lua_Integer)i + 1);
        if (number->kind == SCRIPT_KIND_FLOAT) {
            read_float(state, call, lua_gettop(state), number, into, &item);
        } else {
            read_integer(state, call, lua_gettop(state), number, into, &item);
        }
        lua_pop(state, 1);
    }
    *out = memory;
    return (uint32_t)(given / each);
}

/* Up to `limit` values, each read by `type`. */
static uint32_t read_many(lua_State *state, FoundryScript *script, const ScriptCall *call, int index,
                          const ScriptType *type, uint32_t stride, uint32_t limit,
                          const uint8_t **out, const Path *path);

/* A struct that is one of its fields: the first whose kind this value has. */
static void read_either(lua_State *state, FoundryScript *script, const ScriptCall *call, int index,
                        const ScriptType *type, uint8_t *into, const Path *path);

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

/* What a `maybe` that is not there is: how its struct begins, or zero, as the storage is. */
static void read_absent(const ScriptType *type, uint8_t *into) {
    if (type->rest) {
        write_integer(into, type->none, type->width);
    }
    if (type->kind == SCRIPT_KIND_STRUCT && type->fields->initial != NULL) {
        memcpy(into, type->fields->initial, type->fields->size);
    }
}

/* `index` is absolute. What a FoundryStr points at is kept alive by the arguments, which stay on
 * the stack until the call has returned. */
static void read_value(lua_State *state, FoundryScript *script, const ScriptCall *call, int index,
                       const ScriptType *type, uint8_t *into, const Path *path) {
    if (type->maybe && lua_type(state, index) == LUA_TNIL) {
        read_absent(type, into);
        return;
    }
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
            write_integer(into, lua_toboolean(state, index) ? 1u : 0u, type->width);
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
            if (type->fields->either) {
                read_either(state, script, call, index, type, into, path);
            } else {
                read_struct(state, script, call, index, type->fields, into, path);
            }
            break;
        case SCRIPT_KIND_MATRIX:
            read_matrix(state, script, call, index, type, into, path);
            break;
        case SCRIPT_KIND_NAME_BITS:
            read_bits(state, call, index, type, into, path);
            break;
        case SCRIPT_KIND_NAME_SET:
        case SCRIPT_KIND_FLAT:
        case SCRIPT_KIND_ITEMS:
        case SCRIPT_KIND_RESULT:
            /* `calls.zig` builds no row that reads one: the last two are `read_field`'s. */
            refuse(state, call, path, "cannot be given");
            break;
    }
}

static void read_either(lua_State *state, FoundryScript *script, const ScriptCall *call, int index,
                        const ScriptType *type, uint8_t *into, const Path *path) {
    const ScriptValue *value = foundry_script_test_value(state, index);
    uint32_t i;
    for (i = 0; i < type->fields->field_count; ++i) {
        const ScriptField *field = &type->fields->fields[i];
        int fits = field->type.kind == SCRIPT_KIND_ID
            ? lua_type(state, index) == LUA_TSTRING || (value != NULL && value->tag == TAG_ID)
            : value != NULL && value->tag == field->type.tag;
        if (fits) {
            read_value(state, script, call, index, &field->type, into + field->offset, path);
            return;
        }
    }
    refuse_kind(state, call, path, type->what);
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
    if (field->type.kind == SCRIPT_KIND_FLAT || field->type.kind == SCRIPT_KIND_ITEMS) {
        const uint8_t *memory = NULL;
        uint8_t *counted = into + field->count_offset;
        uint64_t before = load_integer(counted, field->count_width);
        uint32_t count = field->type.kind == SCRIPT_KIND_FLAT
            ? read_flat(state, script, call, index, field->type.of, field->type.stride, &memory, path)
            : read_many(state, script, call, index, field->type.of, field->type.stride,
                        field->type.limit, &memory, path);
        /* None are empty, so a zero is a count not written yet. */
        if (count == 0) {
            refuse(state, call, path, "is empty");
        }
        if (before != 0 && before != count) {
            refuse(state, call, path, "must have as many values as the others");
        }
        write_integer(counted, count, field->count_width);
        memcpy(into + field->offset, &memory, sizeof(memory));
        return;
    }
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
    if (type->initial != NULL) {
        memcpy(into, type->initial, type->size);
    }
    if (type->sized) {
        memcpy(into, &type->size, sizeof(type->size));
    }
    for (i = 0; i < type->field_count; ++i) {
        const ScriptField *field = &type->fields[i];
        Path at = {path, field->name, 0};
        lua_pushstring(state, field->name);
        if (lua_rawget(state, index) == LUA_TNIL) {
            if (!type->sized && type->initial == NULL) {
                refuse(state, call, &at, "is missing");
            }
        } else {
            read_field(state, script, call, lua_gettop(state), field, into, &at);
        }
        lua_pop(state, 1);
    }
}

/* -- Out ------------------------------------------------------------------------------- */

static void push_struct(lua_State *state, FoundryScript *script, const ScriptCall *call,
                        const ScriptStruct *type, const uint8_t *from);

static void push_out(lua_State *state, FoundryScript *script, const ScriptCall *call,
                     const ScriptType *type, const uint8_t *from) {
    uint32_t i;
    switch (type->kind) {
        case SCRIPT_KIND_INTEGER: {
            uint64_t value = load_integer(from, type->width);
            if (type->rest && value == type->none) {
                lua_pushnil(state);
            } else if (!type->is_signed) {
                foundry_script_push_u64(state, value);
            } else {
                /* Its sign carried up from its own width, whichever that is. */
                uint64_t sign = (uint64_t)1 << (type->width * 8u - 1u);
                lua_pushinteger(state, (lua_Integer)((value ^ sign) - sign));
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
            lua_pushboolean(state, load_integer(from, type->width) != 0);
            break;
        case SCRIPT_KIND_TEXT: {
            FoundryStr text;
            memcpy(&text, from, sizeof(text));
            foundry_script_push_text(state, script, text, call->name);
            break;
        }
        case SCRIPT_KIND_ID:
            if (type->maybe && load_integer(from, 8u) == 0) {
                lua_pushnil(state);
            } else {
                foundry_script_push_value(state, TAG_ID, load_integer(from, 8u), 0);
            }
            break;
        case SCRIPT_KIND_SCHEMA:
            foundry_script_push_value(state, TAG_SCHEMA, load_integer(from, 8u), 0);
            break;
        case SCRIPT_KIND_HANDLE:
            if (type->maybe && load_integer(from, 8u) == 0) {
                lua_pushnil(state);
            } else {
                foundry_script_push_value(state, type->tag, load_integer(from, 8u), type->scoped);
            }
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
        case SCRIPT_KIND_MATRIX:
            lua_createtable(state, 16, 0);
            for (i = 0; i < 16u; ++i) {
                float element;
                memcpy(&element, from + i * sizeof(element), sizeof(element));
                lua_pushnumber(state, (lua_Number)element);
                lua_rawseti(state, -2, (lua_Integer)i + 1);
            }
            break;
        case SCRIPT_KIND_RESULT: {
            int32_t result;
            memcpy(&result, from, sizeof(result));
            lua_pushstring(state, foundry_script_result_label(result));
            break;
        }
        case SCRIPT_KIND_WIDGET:
        case SCRIPT_KIND_FLAT:
        case SCRIPT_KIND_ITEMS:
            /* `calls.zig` builds no row that answers one. */
            lua_pushnil(state);
            break;
    }
}

/* What a field is in this struct, or NULL when it says nothing here. */
static const ScriptType *type_here(const ScriptField *field, const uint8_t *from) {
    uint64_t value;
    uint32_t i;
    if (field->cases == NULL) {
        return &field->type;
    }
    value = load_integer(from + field->by_offset, field->by_width);
    for (i = 0; i < field->case_count; ++i) {
        if (field->cases[i].value == value) {
            return &field->cases[i].type;
        }
    }
    return NULL;
}

static void push_struct(lua_State *state, FoundryScript *script, const ScriptCall *call,
                        const ScriptStruct *type, const uint8_t *from) {
    uint32_t i, item;
    luaL_checkstack(state, 4, "a described call");
    lua_createtable(state, 0, (int)type->field_count);
    for (i = 0; i < type->field_count; ++i) {
        const ScriptField *field = &type->fields[i];
        const uint8_t *at = from + field->offset;
        const ScriptType *what = type_here(field, from);
        if (what == NULL) {
            continue;
        }
        if (field->count_name != NULL) {
            /* The array is the caller's own, and only how long it was comes back. */
            foundry_script_push_u64(state, load_integer(from + field->count_offset, field->count_width));
            lua_setfield(state, -2, field->count_name);
            continue;
        }
        if (field->count == 0) {
            push_out(state, script, call, what, at);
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
        /* In the order a script meets them, by the names its author knows. */
        static const struct {
            uint32_t phase;
            const char *name;
        } places[] = {{FOUNDRY_SCRIPT_PHASE_PREPARE, "init"},
                      {FOUNDRY_SCRIPT_PHASE_SETUP, "setup"},
                      {FOUNDRY_SCRIPT_PHASE_UPDATE, "update"},
                      {FOUNDRY_SCRIPT_PHASE_FRAME, "frame"}};
        char where[64];
        size_t used = 0;
        uint32_t i, left = 0;
        where[0] = '\0';
        for (i = 0; i < 4u; ++i) {
            left += (call->when >> places[i].phase) & 1u;
        }
        for (i = 0; i < 4u; ++i) {
            if ((call->when >> places[i].phase) & 1u) {
                left -= 1u;
                used += (size_t)snprintf(where + used, sizeof(where) - used, "%s%s", places[i].name,
                                         left == 0 ? "" : left == 1u ? " or " : ", ");
            }
        }
        luaL_error(state, "contract: %s: may be called only in %s", call->name, where);
    }
}

/* Whether a call is about something that ends by itself, which its script can only find out by asking. */
static int is_fleeting(const ScriptCall *call) {
    uint32_t i;
    for (i = 0; i < call->param_count; ++i) {
        if (call->params[i].role == SCRIPT_ROLE_IN && call->params[i].type.fleeting) {
            return 1;
        }
    }
    return 0;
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
        case FOUNDRY_ERR_ALREADY_EXISTS:
            lua_pushnil(state);
            lua_pushstring(state, foundry_script_result_label(result));
            return 2;
        case FOUNDRY_ERR_INVALID_HANDLE:
            if (is_fleeting(call)) {
                lua_pushnil(state);
                lua_pushliteral(state, "stale_handle");
                return 2;
            }
            return foundry_script_raise_result(state, script, call->name, result);
        default:
            return foundry_script_raise_result(state, script, call->name, result);
    }
}

/* -- What a script made (ADR-0112) ----------------------------------------------------- */

static int made_find(const FoundryScriptMade *made, uint32_t kind, uint64_t bits) {
    uint32_t i;
    for (i = made->count; i-- > 0;) {
        if (made->things[i].kind == kind && made->things[i].bits == bits) {
            return (int)i;
        }
    }
    return -1;
}

static void made_forget(FoundryScriptMade *made, uint32_t kind, uint64_t bits) {
    int at = made_find(made, kind, bits);
    if (at < 0) {
        return;
    }
    /* An asset's references after its first; a screen's says it was begun, which goes with it. */
    if (kind == SCRIPT_MADE_ASSET && made->things[at].extra > 0) {
        made->things[at].extra -= 1u;
        return;
    }
    memmove(&made->things[at], &made->things[at + 1],
            (size_t)(made->count - (uint32_t)at - 1u) * sizeof(made->things[0]));
    made->count -= 1u;
}

/* The caller has seen that there is room. */
static void made_add(FoundryScriptMade *made, uint32_t kind, uint64_t bits) {
    FoundryScriptThing *thing;
    int at = made_find(made, kind, bits);
    if (at >= 0) {
        if (kind == SCRIPT_MADE_ASSET) {
            made->things[at].extra += 1u;
        }
        return;
    }
    thing = &made->things[made->count];
    thing->kind = kind;
    thing->extra = 0;
    thing->bits = bits;
    made->count += 1u;
}

/* -- One call -------------------------------------------------------------------------- */

typedef union Storage {
    uint8_t bytes[FOUNDRY_SCRIPT_CALL_STORAGE];
    uint64_t word;
    double number;
    void *pointer;
} Storage;

/* What reading the arguments found, which the answers need. */
typedef struct Reading {
    int given;
    int taken;
    uint32_t items;
    uint32_t arrays;
    uint32_t capacity;
    uint32_t length;
    int resumed;
    /* The last handle read, which a walk over something of its is part of. */
    uint64_t handle;
} Reading;

static uint32_t read_many(lua_State *state, FoundryScript *script, const ScriptCall *call, int index,
                          const ScriptType *type, uint32_t stride, uint32_t limit,
                          const uint8_t **out, const Path *path) {
    uint8_t *memory;
    size_t count, i;
    (void)foundry_script_unwrap(state, index);
    if (lua_type(state, index) != LUA_TTABLE) {
        refuse_kind(state, call, path, "a table");
    }
    count = (size_t)lua_rawlen(state, index);
    if (count > limit) {
        char problem[64];
        (void)snprintf(problem, sizeof(problem), "has more than %u values", (unsigned)limit);
        refuse(state, call, path, problem);
    }
    foundry_script_charge_work(state, count);
    memory = scratch(state, script, (uint32_t)count, stride);
    for (i = 0; i < count; ++i) {
        Path item = {path, NULL, (uint32_t)i + 1u};
        lua_rawgeti(state, index, (lua_Integer)i + 1);
        read_value(state, script, call, lua_gettop(state), type, memory + i * stride, &item);
        lua_pop(state, 1);
    }
    *out = memory;
    return (uint32_t)count;
}

/* Bytes for the network, read where they are, as `read_flat` reads a string. */
static void read_payload(lua_State *state, const ScriptCall *call, const ScriptParam *param,
                         uint8_t *into, Reading *reading, const Path *path) {
    size_t length = 0;
    const char *bytes;
    if (reading->taken > reading->given || lua_type(state, reading->taken) != LUA_TSTRING) {
        refuse_kind(state, call, path, "a string of bytes");
    }
    bytes = lua_tolstring(state, reading->taken, &length);
    if (length > param->limit) {
        char problem[64];
        (void)snprintf(problem, sizeof(problem), "is longer than %u bytes", (unsigned)param->limit);
        refuse(state, call, path, problem);
    }
    foundry_script_charge_work(state, length / FOUNDRY_SCRIPT_BYTES_PER_INSTRUCTION);
    memcpy(into, &bytes, sizeof(bytes));
    reading->items = (uint32_t)length;
}

/* A string to be edited, in memory with room to grow, and how much. */
static void read_edited(lua_State *state, FoundryScript *script, const ScriptCall *call,
                        const ScriptParam *param, uint8_t *into, Reading *reading, const Path *path) {
    FoundryStr text;
    lua_Integer room;
    int whole = 0;
    uint8_t *memory;
    Path next = {NULL, NULL, 0};
    next.index = (uint32_t)reading->taken + 1u;
    if (reading->taken > reading->given || lua_type(state, reading->taken) != LUA_TSTRING) {
        refuse_kind(state, call, path, "a string");
    }
    text = foundry_script_check_text(state, script, reading->taken, call->name);
    reading->taken += 1;
    room = reading->taken > reading->given ? 0 : lua_tointegerx(state, reading->taken, &whole);
    if (!whole || lua_type(state, reading->taken) != LUA_TNUMBER) {
        refuse_kind(state, call, &next, "an integer");
    }
    if (room < 1 || room > (lua_Integer)param->limit) {
        char problem[64];
        (void)snprintf(problem, sizeof(problem), "must be from 1 to %u bytes", (unsigned)param->limit);
        refuse(state, call, &next, problem);
    }
    if (text.len > (uint64_t)room) {
        refuse(state, call, path, "is longer than the bytes it may have");
    }
    foundry_script_charge_work(state, (uint64_t)room / FOUNDRY_SCRIPT_BYTES_PER_INSTRUCTION);
    memory = scratch(state, script, (uint32_t)room, 1u);
    memcpy(memory, text.ptr, (size_t)text.len);
    memcpy(into, &memory, sizeof(memory));
    reading->capacity = (uint32_t)room;
    reading->length = (uint32_t)text.len;
}

/* A message's arguments by name. In what order they are given makes no difference to a message. */
static void read_args(lua_State *state, FoundryScript *script, const ScriptCall *call,
                      const ScriptParam *param, uint8_t *into, Reading *reading, const Path *path) {
    int index = reading->taken;
    FoundryStringArg *args;
    reading->items = 0;
    if (index > reading->given || lua_type(state, index) == LUA_TNIL) {
        return;
    }
    (void)foundry_script_unwrap(state, index);
    if (lua_type(state, index) != LUA_TTABLE) {
        refuse_kind(state, call, path, "a table of names, or nil");
    }
    luaL_checkstack(state, 4, "a described call");
    args = (FoundryStringArg *)(void *)scratch(state, script, param->limit, sizeof(*args));
    lua_pushnil(state);
    while (lua_next(state, index) != 0) {
        FoundryStringArg *arg;
        Path at = {path, NULL, 0};
        if (lua_type(state, -2) != LUA_TSTRING) {
            refuse(state, call, path, "has a key that is not a name");
        }
        if (reading->items == param->limit) {
            refuse(state, call, path, "has more arguments than a message may");
        }
        arg = &args[reading->items];
        arg->name = foundry_script_check_text(state, script, lua_gettop(state) - 1, call->name);
        at.name = lua_tostring(state, -2);
        if (lua_isinteger(state, -1)) {
            arg->kind = FOUNDRY_ARG_INT;
            arg->integer = (int64_t)lua_tointeger(state, -1);
        } else if (lua_type(state, -1) == LUA_TNUMBER) {
            arg->kind = FOUNDRY_ARG_FLOAT;
            arg->number = lua_tonumber(state, -1);
        } else if (lua_type(state, -1) == LUA_TSTRING) {
            arg->kind = FOUNDRY_ARG_STRING;
            arg->text = foundry_script_check_text(state, script, lua_gettop(state), call->name);
        } else {
            refuse_kind(state, call, &at, "a number or a string");
        }
        reading->items += 1u;
        lua_pop(state, 1);
    }
    memcpy(into, &args, sizeof(args));
}

/* An argument that is many values. */
static void read_array(lua_State *state, FoundryScript *script, const ScriptCall *call,
                       const ScriptParam *param, uint8_t *into, Reading *reading, const Path *path) {
    const uint8_t *memory = NULL;
    uint32_t count = param->role == SCRIPT_ROLE_FLAT
        ? read_flat(state, script, call, reading->taken, &param->type, param->stride, &memory, path)
        : read_many(state, script, call, reading->taken, &param->type, param->stride, param->limit,
                    &memory, path);
    if (reading->arrays > 0 && reading->items != count) {
        refuse(state, call, path, "must have as many values as the one before it");
    }
    memcpy(into, &memory, sizeof(memory));
    reading->items = count;
    reading->arrays += 1u;
}

static void read_cursor(lua_State *state, FoundryScript *script, const ScriptCall *call,
                        const ScriptParam *param, uint8_t *into, Reading *reading, const Path *path) {
    FoundryCursor cursor = FOUNDRY_CURSOR_BEGIN;
    if (reading->taken <= reading->given && lua_type(state, reading->taken) != LUA_TNIL) {
        const ScriptValue *value = foundry_script_test_value(state, reading->taken);
        if (value == NULL || value->tag != TAG_CURSOR) {
            refuse_kind(state, call, path, "a cursor from the same walk");
            return;
        }
        if (value->serial != script->invocation) {
            luaL_error(state, "stale_handle: %s: this cursor belongs to an earlier invocation; start the walk again",
                       call->name);
        }
        if (value->kind != param->walk || value->extra != reading->handle) {
            refuse(state, call, path, "is a cursor from a different walk");
        }
        cursor.bits = value->bits;
        reading->resumed = 1;
    } else if (param->limit != 0) {
        refuse_kind(state, call, path, "a cursor from the same walk");
    }
    memcpy(into, &cursor, sizeof(cursor));
}

/* Fills `storage` from the arguments. Whatever is wrong with one raises here, before the call. */
static void read_arguments(lua_State *state, FoundryScript *script, const ScriptCall *call,
                           Storage *storage, Reading *reading) {
    uint32_t i;
    for (i = 0; i < call->param_count; ++i) {
        const ScriptParam *param = &call->params[i];
        uint8_t *into = storage->bytes + param->offset;
        Path path = {NULL, NULL, 0};
        path.index = (uint32_t)reading->taken + 1u;
        switch (param->role) {
            case SCRIPT_ROLE_SELF:
                memcpy(into, &script->self, sizeof(script->self));
                break;
            case SCRIPT_ROLE_WIDGET:
                /* The text that follows names the widget too, so it is read here and not used up. */
                if (reading->taken >= reading->given) {
                    refuse_kind(state, call, &path, param->type.what);
                }
                read_value(state, script, call, reading->taken + 1, &param->type, into, &path);
                break;
            case SCRIPT_ROLE_IN:
            case SCRIPT_ROLE_CHANGED:
                reading->taken += 1;
                if (reading->taken > reading->given) {
                    if (param->type.maybe) {
                        read_absent(&param->type, into);
                        break;
                    }
                    refuse_kind(state, call, &path, param->type.what);
                }
                read_value(state, script, call, reading->taken, &param->type, into, &path);
                if (param->present != 0 && lua_type(state, reading->taken) != LUA_TNIL) {
                    storage->bytes[param->present - 1u] = 1u;
                }
                if (param->type.kind == SCRIPT_KIND_HANDLE) {
                    memcpy(&reading->handle, into, sizeof(reading->handle));
                }
                break;
            case SCRIPT_ROLE_OUT:
                if (param->type.kind == SCRIPT_KIND_STRUCT && param->type.fields->sized) {
                    memcpy(into, &param->type.fields->size, sizeof(param->type.fields->size));
                }
                break;
            case SCRIPT_ROLE_ITEMS:
            case SCRIPT_ROLE_FLAT:
                reading->taken += 1;
                if (reading->taken > reading->given) {
                    refuse_kind(state, call, &path, param->role == SCRIPT_ROLE_FLAT ? "a table of numbers or a string of their bytes" : "a table");
                }
                read_array(state, script, call, param, into, reading, &path);
                break;
            case SCRIPT_ROLE_COUNT:
                write_integer(into, reading->items, param->type.width);
                reading->arrays = 0;
                break;
            case SCRIPT_ROLE_LIST: {
                uint8_t *memory;
                uint32_t item;
                reading->capacity = param->limit;
                if (param->type.made != 0 &&
                    FOUNDRY_SCRIPT_MAX_MADE - script->made->count < reading->capacity) {
                    reading->capacity = FOUNDRY_SCRIPT_MAX_MADE - script->made->count;
                }
                memory = scratch(state, script, reading->capacity, param->stride);
                if (param->type.kind == SCRIPT_KIND_STRUCT && param->type.fields->sized) {
                    for (item = 0; item < reading->capacity; ++item) {
                        memcpy(memory + item * param->stride, &param->type.fields->size,
                               sizeof(param->type.fields->size));
                    }
                }
                memcpy(into, &memory, sizeof(memory));
                break;
            }
            case SCRIPT_ROLE_PAYLOAD:
                reading->taken += 1;
                read_payload(state, call, param, into, reading, &path);
                break;
            case SCRIPT_ROLE_WORDS:
            case SCRIPT_ROLE_BYTES: {
                uint8_t *memory;
                reading->capacity = 512u;
                memory = scratch(state, script, reading->capacity, 1u);
                memcpy(into, &memory, sizeof(memory));
                break;
            }
            case SCRIPT_ROLE_EDITED:
                reading->taken += 1;
                read_edited(state, script, call, param, into, reading, &path);
                break;
            case SCRIPT_ROLE_LENGTH:
                write_integer(into, reading->length, param->type.width);
                break;
            case SCRIPT_ROLE_ARGS:
                reading->taken += 1;
                read_args(state, script, call, param, into, reading, &path);
                break;
            case SCRIPT_ROLE_CAPACITY:
                write_integer(into, reading->capacity, param->type.width);
                break;
            case SCRIPT_ROLE_CURSOR:
                if (param->limit != 2u) {
                    reading->taken += 1;
                    read_cursor(state, script, call, param, into, reading, &path);
                }
                break;
            case SCRIPT_ROLE_FOUND:
            case SCRIPT_ROLE_WHETHER:
            case SCRIPT_ROLE_ZERO:
                break;
        }
    }
    if (reading->given > reading->taken) {
        luaL_error(state, "invalid_argument: %s: takes %d argument%s, not %d", call->name,
                   reading->taken, reading->taken == 1 ? "" : "s", reading->given);
    }
}

/* How many things the call may leave in the ledger. A list asked for no more than there is room for. */
static uint32_t may_make(const ScriptCall *call) {
    uint32_t i, count = call->takes != 0 || call->notes != SCRIPT_NOTE_NONE ? 1u : 0u;
    for (i = 0; i < call->param_count; ++i) {
        const ScriptParam *param = &call->params[i];
        if ((param->role == SCRIPT_ROLE_OUT || param->role == SCRIPT_ROLE_LIST) &&
            param->type.made != 0) {
            count += 1u;
        }
    }
    return count;
}

static uint64_t marked(const ScriptCall *call, const Storage *storage, uint8_t param) {
    const ScriptParam *which = &call->params[param - 1u];
    return load_integer(storage->bytes + which->offset, which->type.width);
}

/* Forgets the sounds that have ended. An occlusion out of range is refused for a voice that plays and
 * changes nothing, and in a tick as in a frame a voice that does not is an invalid handle. */
static void made_sweep(FoundryScript *script) {
    FoundryScriptMade *made = script->made;
    uint32_t i, kept = 0;
    if (script->api10->audio_voice_set_occlusion == NULL) {
        return;
    }
    for (i = 0; i < made->count; ++i) {
        FoundryScriptThing thing = made->things[i];
        if (thing.kind == SCRIPT_MADE_VOICE) {
            FoundryVoice voice;
            voice.bits = thing.bits;
            if (script->api10->audio_voice_set_occlusion(voice, 2.0f) == FOUNDRY_ERR_INVALID_HANDLE) {
                continue;
            }
        }
        made->things[kept] = thing;
        kept += 1u;
    }
    made->count = kept;
}

/* A mesh to look at and one to walk on are one kind of handle and end in different places. A request is
 * one whether or not it has been met. */
static void made_end(FoundryScriptMade *made, uint32_t kind, uint64_t bits) {
    made_forget(made, kind, bits);
    if (kind == SCRIPT_MADE_NAV_MESH) {
        made_forget(made, SCRIPT_MADE_NAV_VIEW, bits);
    }
    if (kind == SCRIPT_MADE_REQUEST) {
        made_forget(made, SCRIPT_MADE_REQUEST_MET, bits);
    }
}

/* A thing that ended by itself is found gone by the first call that names it. With two handles in
 * a call there is no telling which one is stale, and both are kept. */
static void forget_stale(FoundryScript *script, const ScriptCall *call, const Storage *storage) {
    uint32_t i, count = 0, kind = 0;
    uint64_t bits = 0;
    for (i = 0; i < call->param_count; ++i) {
        const ScriptParam *param = &call->params[i];
        if (param->role == SCRIPT_ROLE_IN && param->type.kind == SCRIPT_KIND_HANDLE) {
            kind = param->type.made;
            bits = load_integer(storage->bytes + param->offset, 8u);
            count += 1u;
        }
    }
    if (count == 1u && kind != 0) {
        made_end(script->made, kind, bits);
    }
}

static uint32_t found_after(const ScriptCall *call, const Storage *storage, uint32_t list,
                            uint32_t capacity) {
    uint32_t i;
    for (i = list + 1u; i < call->param_count; ++i) {
        if (call->params[i].role == SCRIPT_ROLE_FOUND) {
            uint64_t found = load_integer(storage->bytes + call->params[i].offset,
                                          call->params[i].type.width);
            return found < capacity ? (uint32_t)found : capacity;
        }
        if (call->params[i].counted != 0) {
            uint64_t found = load_integer(
                storage->bytes + call->params[i].offset + call->params[i].counted - 1u, 4u);
            return found < capacity ? (uint32_t)found : capacity;
        }
    }
    return 0;
}

/* Everything the call made is in the ledger before anything is pushed, since a push may fail. */
static void record_made(FoundryScript *script, const ScriptCall *call, const Storage *storage,
                        const Reading *reading) {
    uint32_t i, item;
    for (i = 0; i < call->param_count; ++i) {
        const ScriptParam *param = &call->params[i];
        const uint8_t *at = storage->bytes + param->offset;
        if (param->type.made == 0) {
            continue;
        }
        if (param->role == SCRIPT_ROLE_OUT) {
            uint32_t kind = param->type.made;
            if (call->looks != 0 && marked(call, storage, call->looks) == 0) {
                kind = SCRIPT_MADE_NAV_VIEW;
            }
            made_add(script->made, kind, load_integer(at, 8u));
        } else if (param->role == SCRIPT_ROLE_LIST) {
            const uint8_t *memory;
            uint32_t found = found_after(call, storage, i, reading->capacity);
            memcpy(&memory, at, sizeof(memory));
            for (item = 0; item < found; ++item) {
                made_add(script->made, param->type.made,
                         load_integer(memory + item * param->stride, 8u));
            }
        }
    }
    if (call->takes != 0) {
        made_add(script->made, call->marks, marked(call, storage, call->takes));
    }
}

/* What stays when the call has returned and no handle says so. `was_on` is of a context, before it. */
static void note_after(FoundryScript *script, const ScriptCall *call, const Storage *storage, int was_on) {
    uint64_t bits;
    if (call->notes == SCRIPT_NOTE_NONE) {
        return;
    }
    if (call->notes == SCRIPT_NOTE_ARRIVED) {
        FoundryAssetStatus status;
        memcpy(&status, storage->bytes + call->params[1].offset, sizeof(status));
        bits = marked(call, storage, 1);
        /* The first answer hands over a reference, and those after it hand over no more. */
        if (status.state == FOUNDRY_WORK_SUCCEEDED &&
            made_find(script->made, SCRIPT_MADE_REQUEST, bits) >= 0) {
            made_forget(script->made, SCRIPT_MADE_REQUEST, bits);
            made_add(script->made, SCRIPT_MADE_REQUEST_MET, bits);
            made_add(script->made, SCRIPT_MADE_ASSET, status.asset.bits);
        }
        return;
    }
    if (call->notes == SCRIPT_NOTE_BEGUN || call->notes == SCRIPT_NOTE_RUN) {
        int32_t at = (int32_t)made_find(script->made, SCRIPT_MADE_SCREEN, marked(call, storage, 1));
        if (at >= 0) {
            script->made->things[at].extra = call->notes == SCRIPT_NOTE_BEGUN;
        }
        return;
    }
    bits = marked(call, storage, 2);
    if (call->notes == SCRIPT_NOTE_RUMBLE) {
        float low, high;
        memcpy(&low, storage->bytes + call->params[2].offset, sizeof(low));
        memcpy(&high, storage->bytes + call->params[3].offset, sizeof(high));
        if (low == 0.0f && high == 0.0f) {
            made_forget(script->made, SCRIPT_MADE_RUMBLE, bits);
        } else {
            made_add(script->made, SCRIPT_MADE_RUMBLE, bits);
        }
    } else {
        int on = marked(call, storage, 3) != 0;
        uint32_t back = on ? SCRIPT_MADE_CONTEXT_OFF : SCRIPT_MADE_CONTEXT_ON;
        if (on == was_on) {
            return;
        }
        if (made_find(script->made, back, bits) >= 0) {
            made_forget(script->made, back, bits);
        } else {
            made_add(script->made, on ? SCRIPT_MADE_CONTEXT_ON : SCRIPT_MADE_CONTEXT_OFF, bits);
        }
    }
}

/* Calls again with more room when the words are longer than there was, and may be. */
static FoundryResult make_call(lua_State *state, FoundryScript *script, const ScriptCall *call,
                               Storage *storage, Reading *reading) {
    FoundryResult result = call->thunk(script->api10, storage->bytes);
    uint32_t i;
    if (result != FOUNDRY_ERR_LIMIT) {
        return result;
    }
    for (i = 0; i < call->param_count; ++i) {
        const ScriptParam *param = &call->params[i];
        uint8_t *memory;
        uint64_t length;
        if (param->role != SCRIPT_ROLE_WORDS && param->role != SCRIPT_ROLE_BYTES) {
            continue;
        }
        length = load_integer(storage->bytes + param[2].offset, 8u);
        if (length <= reading->capacity || length > param->limit) {
            return result;
        }
        foundry_script_charge_work(state, length / FOUNDRY_SCRIPT_BYTES_PER_INSTRUCTION);
        memory = scratch(state, script, (uint32_t)length, 1u);
        reading->capacity = (uint32_t)length;
        memcpy(storage->bytes + param->offset, &memory, sizeof(memory));
        write_integer(storage->bytes + param[1].offset, length, param[1].type.width);
        return call->thunk(script->api10, storage->bytes);
    }
    return result;
}

static int push_answers(lua_State *state, FoundryScript *script, const ScriptCall *call,
                        const Storage *storage, const Reading *reading) {
    uint32_t i, item;
    int pushed = 0;
    luaL_checkstack(state, (int)call->param_count + 2, "a described call");
    for (i = 0; i < call->param_count; ++i) {
        if (call->params[i].role == SCRIPT_ROLE_WHETHER &&
            storage->bytes[call->params[i].offset] == 0) {
            lua_pushnil(state);
            return 1;
        }
    }
    for (i = 0; i < call->param_count; ++i) {
        const ScriptParam *param = &call->params[i];
        const uint8_t *at = storage->bytes + param->offset;
        if (param->role == SCRIPT_ROLE_OUT || param->role == SCRIPT_ROLE_CHANGED) {
            push_out(state, script, call, &param->type, at);
            pushed += 1;
        } else if (param->role == SCRIPT_ROLE_WORDS || param->role == SCRIPT_ROLE_EDITED ||
                   param->role == SCRIPT_ROLE_BYTES) {
            FoundryStr words;
            memcpy(&words.ptr, at, sizeof(words.ptr));
            words.len = load_integer(storage->bytes + param[2].offset, 8u);
            if (words.len > reading->capacity) {
                words.len = reading->capacity;
            }
            if (param->role == SCRIPT_ROLE_BYTES) {
                lua_pushlstring(state, (const char *)words.ptr, (size_t)words.len);
            } else {
                foundry_script_push_text(state, script, words, call->name);
            }
            pushed += 1;
        } else if (param->role == SCRIPT_ROLE_LIST) {
            const uint8_t *memory;
            uint32_t found = found_after(call, storage, i, reading->capacity);
            memcpy(&memory, at, sizeof(memory));
            lua_createtable(state, (int)found, 0);
            for (item = 0; item < found; ++item) {
                push_out(state, script, call, &param->type, memory + item * param->stride);
                lua_rawseti(state, -2, (lua_Integer)item + 1);
            }
            pushed += 1;
        }
    }
    for (i = 0; i < call->param_count; ++i) {
        const ScriptParam *param = &call->params[i];
        if (param->role == SCRIPT_ROLE_CURSOR) {
            ScriptValue *cursor = foundry_script_push_value(
                state, TAG_CURSOR, load_integer(storage->bytes + param->offset, 8u), 1);
            cursor->kind = param->walk;
            cursor->extra = reading->handle;
            pushed += 1;
        }
    }
    if (pushed == 0) {
        lua_pushboolean(state, 1);
        return 1;
    }
    return pushed;
}

static int holds_any(const FoundryScriptMade *made, uint32_t kind) {
    uint32_t i;
    for (i = 0; i < made->count; ++i) {
        if (made->things[i].kind == kind) {
            return 1;
        }
    }
    return 0;
}

/* The ABI keeps no owner for a session, so whose a peer is, its session says. Whatever is not OK is the
 * call's answer: a peer that has gone has no session to ask about. */
static FoundryResult check_peer(lua_State *state, FoundryScript *script, const ScriptCall *call,
                                const Storage *storage) {
    FoundryNetPeer peer;
    FoundryNetPeerInfo info;
    FoundryResult result;
    if (script->api10->net_peer_info == NULL) {
        return FOUNDRY_ERR_UNAVAILABLE;
    }
    memset(&info, 0, sizeof(info));
    peer.bits = marked(call, storage, call->peer);
    result = script->api10->net_peer_info(peer, &info);
    if (result == FOUNDRY_OK &&
        made_find(script->made, SCRIPT_MADE_NET_SESSION, info.session.bits) < 0) {
        luaL_error(state, "contract: %s: a peer of a session this script did not make", call->name);
    }
    return result;
}

/* A popup that is not showing was not opened, and its answer says so. */
static void count_scope(FoundryScript *script, const ScriptCall *call, const Storage *storage) {
    uint32_t i;
    if (call->closes != 0 && script->open[call->closes] != 0) {
        script->open[call->closes] -= 1u;
    }
    for (i = 0; call->opens != 0 && i < call->param_count; ++i) {
        const ScriptParam *param = &call->params[i];
        if (param->role == SCRIPT_ROLE_OUT && load_integer(storage->bytes + param->offset, param->type.width) == 0) {
            return;
        }
    }
    script->open[call->opens] += call->opens != 0;
}

const char *foundry_script_left_open(const FoundryScript *script) {
    static const char *const ends[SCRIPT_SCOPE_COUNT] = {
        NULL, "ui_pop_id", "ui_end_panel", "ui_end_row", "ui_end_scroll", "ui_popup_end", "ui_end_disabled",
    };
    uint32_t i;
    for (i = 1; i < SCRIPT_SCOPE_COUNT; ++i) {
        if (script->open[i] != 0) {
            return ends[i];
        }
    }
    for (i = 0; script->made != NULL && i < script->made->count; ++i) {
        if (script->made->things[i].kind == SCRIPT_MADE_SCREEN && script->made->things[i].extra != 0) {
            return "ui_screen_run";
        }
    }
    return NULL;
}

static int described_call(lua_State *state) {
    const ScriptCall *call = (const ScriptCall *)lua_touserdata(state, lua_upvalueindex(1));
    FoundryScript *script = foundry_script_enter(state, call->name);
    Storage storage;
    Reading reading;
    FoundryResult result;
    int was_on = 0;

    check_time(state, script, call);
    memset(&storage, 0, sizeof(storage));
    memset(&reading, 0, sizeof(reading));
    reading.given = lua_gettop(state);
    lua_pushnil(state);
    script->scratch = lua_gettop(state);
    script->small_used = 0;
    read_arguments(state, script, call, &storage, &reading);

    if (call->owned != 0) {
        FoundryEntity entity;
        entity.bits = marked(call, &storage, call->owned);
        foundry_script_require_owned(state, script, call->name, entity);
    }
    if (call->mine != 0 &&
        made_find(script->made, call->params[call->mine - 1u].type.made,
                  marked(call, &storage, call->mine)) < 0) {
        if (is_fleeting(call)) {
            return answer_failure(state, script, call, FOUNDRY_ERR_INVALID_HANDLE);
        }
        return luaL_error(state, "contract: %s: %s this script did not make, or has ended", call->name,
                          call->params[call->mine - 1u].type.what);
    }
    if (call->peer != 0) {
        result = check_peer(state, script, call, &storage);
        if (result != FOUNDRY_OK) {
            return answer_failure(state, script, call, result);
        }
    }
    if (call->holding != 0 && !holds_any(script->made, call->holding)) {
        return answer_failure(state, script, call, FOUNDRY_END);
    }
    if (call->looks != 0 && marked(call, &storage, call->looks) == 0 &&
        script->phase != FOUNDRY_SCRIPT_PHASE_FRAME) {
        return luaL_error(state, "contract: %s: after_ticks 0 is for a mesh to look at, which only frame may build",
                          call->name);
    }
    if (call->spawns) {
        foundry_script_count_spawn(state, script, call->name);
    }
    if (may_make(call) > FOUNDRY_SCRIPT_MAX_MADE - script->made->count) {
        made_sweep(script);
    }
    if (may_make(call) > FOUNDRY_SCRIPT_MAX_MADE - script->made->count) {
        lua_pushnil(state);
        lua_pushliteral(state, "limit");
        return 2;
    }

    foundry_script_charge(state, script, call->name);
    if (call->notes == SCRIPT_NOTE_CONTEXT && script->api10->input_context_enabled != NULL) {
        FoundryContentId context;
        FoundryBool on = 0;
        context.hash = marked(call, &storage, 2);
        was_on = script->api10->input_context_enabled(context, &on) == FOUNDRY_OK && on != 0;
    }
    result = make_call(state, script, call, &storage, &reading);
    if (call->ends != 0 && (result == FOUNDRY_OK || result == FOUNDRY_ERR_INVALID_HANDLE)) {
        made_end(script->made, call->marks, marked(call, &storage, call->ends));
    }
    if (result != FOUNDRY_OK) {
        if (result == FOUNDRY_ERR_INVALID_HANDLE) {
            forget_stale(script, call, &storage);
        }
        if (reading.resumed && result == FOUNDRY_ERR_INVALID_ARGUMENT) {
            return luaL_error(state, "stale_handle: %s: what this cursor walks changed; start again",
                              call->name);
        }
        if (call->tells != 0 && result == FOUNDRY_ERR_ALREADY_EXISTS) {
            const ScriptParam *told = &call->params[call->tells - 1u];
            (void)answer_failure(state, script, call, result);
            push_out(state, script, call, &told->type, storage.bytes + told->offset);
            return 3;
        }
        return answer_failure(state, script, call, result);
    }
    record_made(script, call, &storage, &reading);
    note_after(script, call, &storage, was_on);
    count_scope(script, call, &storage);
    return push_answers(state, script, call, &storage, &reading);
}

int foundry_script_made_room(FoundryScript *script) {
    if (script->made->count == FOUNDRY_SCRIPT_MAX_MADE) {
        made_sweep(script);
    }
    return script->made->count < FOUNDRY_SCRIPT_MAX_MADE;
}

void foundry_script_made_add(FoundryScript *script, uint32_t kind, uint64_t bits) {
    made_add(script->made, kind, bits);
}

void foundry_script_made_forget(FoundryScript *script, uint32_t kind, uint64_t bits) {
    made_forget(script->made, kind, bits);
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
