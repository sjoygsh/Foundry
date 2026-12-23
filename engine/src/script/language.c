/* What binding 3 adds to the language (docs/design/lua-3d.md §9): trigonometry that is the same on
 * every machine, bytes in and out of strings, and one way to join many strings.
 *
 * Lua's own libraries are not linked in, so each of these is written here and spelled as Lua spells
 * it. Work done in C is charged to the instruction budget, or one call could cost a whole tick. */

#include "bridge_private.h"

#include "lauxlib.h"

#include <float.h>
#include <math.h>
#include <stdio.h>
#include <string.h>

static int too_much(lua_State *state, const char *message) {
    foundry_script_from_state(state)->failure = SCRIPT_FAILURE_NATIVE_WORK;
    return luaL_error(state, "%s", message);
}

void foundry_script_charge_work(lua_State *state, uint64_t units) {
    FoundryScript *script = foundry_script_from_state(state);
    if (units > script->active_instruction_limit ||
        script->instructions > script->active_instruction_limit - units) {
        script->failure = SCRIPT_FAILURE_INSTRUCTION;
        script->terminal = 1;
        luaL_error(state, "instruction_limit: this invocation exceeded its instruction budget");
    }
    script->instructions += units;
}

/* -- math ------------------------------------------------------------------------------- */

static double number_at(lua_State *state, int index, const char *fn) {
    if (lua_type(state, index) != LUA_TNUMBER) {
        luaL_error(state, "invalid_argument: %s: argument %d must be a number", fn, index);
    }
    return lua_tonumber(state, index);
}

static const FoundryScriptMath *math_of(lua_State *state) {
    return foundry_script_from_state(state)->math;
}

static int math_sin(lua_State *state) {
    double both[2];
    math_of(state)->sin_cos(number_at(state, 1, "math.sin"), both);
    lua_pushnumber(state, both[0]);
    return 1;
}

static int math_cos(lua_State *state) {
    double both[2];
    math_of(state)->sin_cos(number_at(state, 1, "math.cos"), both);
    lua_pushnumber(state, both[1]);
    return 1;
}

static int math_tan(lua_State *state) {
    double both[2];
    math_of(state)->sin_cos(number_at(state, 1, "math.tan"), both);
    lua_pushnumber(state, both[0] / both[1]);
    return 1;
}

static int math_atan(lua_State *state) {
    double y = number_at(state, 1, "math.atan");
    double x = lua_isnoneornil(state, 2) ? 1.0 : number_at(state, 2, "math.atan");
    lua_pushnumber(state, math_of(state)->atan2(y, x));
    return 1;
}

static int math_asin(lua_State *state) {
    double x = number_at(state, 1, "math.asin");
    lua_pushnumber(state, math_of(state)->atan2(x, sqrt((1.0 - x) * (1.0 + x))));
    return 1;
}

static int math_acos(lua_State *state) {
    double x = number_at(state, 1, "math.acos");
    lua_pushnumber(state, math_of(state)->atan2(sqrt((1.0 - x) * (1.0 + x)), x));
    return 1;
}

static const luaL_Reg math_more[] = {
    {"sin", math_sin},   {"cos", math_cos},   {"tan", math_tan}, {"atan", math_atan},
    {"asin", math_asin}, {"acos", math_acos}, {NULL, NULL},
};

/* -- string: bytes ------------------------------------------------------------------------ */

typedef enum PackKind {
    PACK_END,
    PACK_SIGNED,
    PACK_UNSIGNED,
    PACK_FLOAT,
    PACK_DOUBLE,
    /* A count of `size` bytes, and then that many. */
    PACK_COUNTED,
    /* `size` bytes, filled out with zeros. */
    PACK_FIXED,
    PACK_PADDING,
} PackKind;

typedef struct PackItem {
    PackKind kind;
    uint32_t size;
} PackItem;

/* A width written after its letter, or `fallback`. */
static uint32_t width(lua_State *state, const char **at, uint32_t fallback, uint32_t limit,
                      const char *fn, char letter) {
    uint32_t value = 0;
    if (**at < '0' || **at > '9') {
        if (fallback == 0) {
            luaL_error(state, "invalid_argument: %s: '%c' needs a width after it", fn, letter);
        }
        return fallback;
    }
    while (**at >= '0' && **at <= '9') {
        value = value * 10u + (uint32_t)(**at - '0');
        if (value > limit) {
            break;
        }
        *at += 1;
    }
    if (value == 0 || value > limit) {
        luaL_error(state, "invalid_argument: %s: the width after '%c' must be from 1 to %d", fn, letter,
                   (int)limit);
    }
    return value;
}

static PackItem next_item(lua_State *state, const char **at, const char *fn) {
    PackItem item = {PACK_END, 0};
    for (;;) {
        char letter = **at;
        if (letter == '\0') {
            return item;
        }
        *at += 1;
        switch (letter) {
            case ' ':
            case '<': /* Little end first, which everything here is. */
                continue;
            case 'b':
            case 'B':
                item.size = 1u;
                item.kind = letter == 'b' ? PACK_SIGNED : PACK_UNSIGNED;
                return item;
            case 'h':
            case 'H':
                item.size = 2u;
                item.kind = letter == 'h' ? PACK_SIGNED : PACK_UNSIGNED;
                return item;
            case 'i':
            case 'I':
                item.size = width(state, at, 4u, 8u, fn, letter);
                item.kind = letter == 'i' ? PACK_SIGNED : PACK_UNSIGNED;
                return item;
            case 'j':
            case 'J':
                item.size = 8u;
                item.kind = letter == 'j' ? PACK_SIGNED : PACK_UNSIGNED;
                return item;
            case 'f':
                item.size = 4u;
                item.kind = PACK_FLOAT;
                return item;
            case 'd':
                item.size = 8u;
                item.kind = PACK_DOUBLE;
                return item;
            case 's':
                item.size = width(state, at, 8u, 8u, fn, letter);
                item.kind = PACK_COUNTED;
                return item;
            case 'c':
                item.size = width(state, at, 0, FOUNDRY_SCRIPT_MAX_PACKED, fn, letter);
                item.kind = PACK_FIXED;
                return item;
            case 'x':
                item.size = 1u;
                item.kind = PACK_PADDING;
                return item;
            default:
                luaL_error(state, "invalid_argument: %s: '%c' is not in the format; it has b B h H i I j J f d s c x, always little-endian", fn, letter);
        }
    }
}

static const char *format_at(lua_State *state, const char *fn) {
    size_t length = 0;
    const char *format;
    if (lua_type(state, 1) != LUA_TSTRING) {
        luaL_error(state, "invalid_argument: %s: argument 1 must be a string", fn);
    }
    format = lua_tolstring(state, 1, &length);
    if (strlen(format) != length) {
        luaL_error(state, "invalid_argument: %s: the format has a zero byte in it", fn);
    }
    foundry_script_charge_work(state, 1u + length);
    return format;
}

static void add(lua_State *state, luaL_Buffer *out, const void *bytes, size_t length) {
    if (length > FOUNDRY_SCRIPT_MAX_PACKED - luaL_bufflen(out)) {
        too_much(state, "native_work_limit: string.pack: the result is longer than 1 MiB");
    }
    luaL_addlstring(out, (const char *)bytes, length);
}

static void add_integer(lua_State *state, luaL_Buffer *out, uint64_t value, uint32_t size) {
    uint8_t bytes[8];
    uint32_t i;
    for (i = 0; i < size; ++i) {
        bytes[i] = (uint8_t)(value >> (8u * i));
    }
    add(state, out, bytes, size);
}

/* Whether `value` is one that `size` bytes hold and give back. */
static int fits(lua_Integer value, uint32_t size, int is_signed) {
    if (size == 8u) {
        return 1;
    }
    if (is_signed) {
        lua_Integer limit = (lua_Integer)1 << (size * 8u - 1u);
        return value >= -limit && value < limit;
    }
    return value >= 0 && value < (lua_Integer)1 << (size * 8u);
}

static int string_pack(lua_State *state) {
    static const char fn[] = "string.pack";
    const char *at = format_at(state, fn);
    int given = lua_gettop(state), taken = 1;
    luaL_Buffer out;
    luaL_buffinit(state, &out);
    for (;;) {
        PackItem item = next_item(state, &at, fn);
        const char *text;
        size_t length = 0;
        if (item.kind == PACK_END) {
            break;
        }
        if (item.kind == PACK_PADDING) {
            add_integer(state, &out, 0, 1u);
            continue;
        }
        taken += 1;
        if (taken > given) {
            return luaL_error(state, "invalid_argument: %s: the format needs more values than the %d it was given", fn, given - 1);
        }
        switch (item.kind) {
            case PACK_SIGNED:
            case PACK_UNSIGNED: {
                int exact = 0;
                lua_Integer value = lua_type(state, taken) == LUA_TNUMBER
                    ? lua_tointegerx(state, taken, &exact) : 0;
                if (!exact) {
                    return luaL_error(state, "invalid_argument: %s: argument %d must be an integer", fn, taken);
                }
                if (!fits(value, item.size, item.kind == PACK_SIGNED)) {
                    return luaL_error(state, "invalid_argument: %s: argument %d does not fit %d byte%s", fn,
                                      taken, (int)item.size, item.size == 1u ? "" : "s");
                }
                add_integer(state, &out, (uint64_t)value, item.size);
                break;
            }
            case PACK_FLOAT: {
                double wide = number_at(state, taken, fn);
                float narrow;
                uint32_t bits;
                if (isfinite(wide) && fabs(wide) > (double)FLT_MAX) {
                    return luaL_error(state, "invalid_argument: %s: argument %d does not fit a 32-bit float", fn, taken);
                }
                narrow = (float)wide;
                memcpy(&bits, &narrow, sizeof(bits));
                add_integer(state, &out, bits, 4u);
                break;
            }
            case PACK_DOUBLE: {
                double value = number_at(state, taken, fn);
                uint64_t bits;
                memcpy(&bits, &value, sizeof(bits));
                add_integer(state, &out, bits, 8u);
                break;
            }
            default:
                if (lua_type(state, taken) != LUA_TSTRING) {
                    return luaL_error(state, "invalid_argument: %s: argument %d must be a string", fn, taken);
                }
                text = lua_tolstring(state, taken, &length);
                foundry_script_charge_work(state, length / FOUNDRY_SCRIPT_BYTES_PER_INSTRUCTION);
                if (item.kind == PACK_COUNTED) {
                    if (!fits((lua_Integer)length, item.size, 0)) {
                        return luaL_error(state, "invalid_argument: %s: argument %d is too long for a count of %d byte%s", fn,
                                          taken, (int)item.size, item.size == 1u ? "" : "s");
                    }
                    add_integer(state, &out, length, item.size);
                } else if (length > item.size) {
                    return luaL_error(state, "invalid_argument: %s: argument %d is longer than %d bytes", fn,
                                      taken, (int)item.size);
                }
                add(state, &out, text, length);
                if (item.kind == PACK_FIXED) {
                    foundry_script_charge_work(state, (item.size - length) / FOUNDRY_SCRIPT_BYTES_PER_INSTRUCTION);
                    while (length < item.size) {
                        static const uint8_t zeros[64] = {0};
                        size_t some = item.size - length < sizeof(zeros) ? item.size - length : sizeof(zeros);
                        add(state, &out, zeros, some);
                        length += some;
                    }
                }
                break;
        }
    }
    if (taken != given) {
        return luaL_error(state, "invalid_argument: %s: the format takes %d value%s, not %d", fn, taken - 1,
                          taken == 2 ? "" : "s", given - 1);
    }
    luaL_pushresult(&out);
    return 1;
}

static uint64_t read_integer(const uint8_t *from, uint32_t size) {
    uint64_t value = 0;
    uint32_t i;
    for (i = 0; i < size; ++i) {
        value |= (uint64_t)from[i] << (8u * i);
    }
    return value;
}

/* Bytes that end too soon answer `nil, "short"` where Lua would raise: they are often someone
 * else's, and a script has no way to go on after an error. */
static int string_unpack(lua_State *state) {
    static const char fn[] = "string.unpack";
    const char *at = format_at(state, fn);
    const uint8_t *bytes;
    size_t length = 0, used;
    lua_Integer from = 1;
    int pushed = 0, base;
    if (lua_type(state, 2) != LUA_TSTRING) {
        return luaL_error(state, "invalid_argument: %s: argument 2 must be a string", fn);
    }
    bytes = (const uint8_t *)lua_tolstring(state, 2, &length);
    if (!lua_isnoneornil(state, 3)) {
        if (!lua_isinteger(state, 3)) {
            return luaL_error(state, "invalid_argument: %s: argument 3 must be an integer", fn);
        }
        from = lua_tointeger(state, 3);
        if (from < 1) {
            return luaL_error(state, "invalid_argument: %s: argument 3 is a place from 1 on", fn);
        }
    }
    base = lua_gettop(state);
    if ((lua_Unsigned)from - 1u > length) {
        lua_pushnil(state);
        lua_pushliteral(state, "short");
        return 2;
    }
    used = (size_t)from - 1u;
    for (;;) {
        PackItem item = next_item(state, &at, fn);
        uint64_t bits;
        size_t size = item.size;
        if (item.kind == PACK_END) {
            break;
        }
        if (size > length - used) {
            goto ends_early;
        }
        if (item.kind == PACK_COUNTED) {
            bits = read_integer(bytes + used, item.size);
            if (bits > length - used - size) {
                goto ends_early;
            }
            used += size;
            size = (size_t)bits;
        }
        if (item.kind != PACK_PADDING) {
            if (pushed == FOUNDRY_SCRIPT_MAX_UNPACKED) {
                return too_much(state, "native_work_limit: string.unpack: more than 256 values");
            }
            luaL_checkstack(state, 2, fn);
            pushed += 1;
        }
        switch (item.kind) {
            case PACK_SIGNED:
                bits = read_integer(bytes + used, item.size);
                if (item.size < 8u && ((bits >> (item.size * 8u - 1u)) & 1u) != 0) {
                    bits |= ~(uint64_t)0 << (item.size * 8u);
                }
                lua_pushinteger(state, (lua_Integer)bits);
                break;
            case PACK_UNSIGNED:
                lua_pushinteger(state, (lua_Integer)read_integer(bytes + used, item.size));
                break;
            case PACK_FLOAT: {
                uint32_t narrow_bits = (uint32_t)read_integer(bytes + used, 4u);
                float narrow;
                memcpy(&narrow, &narrow_bits, sizeof(narrow));
                lua_pushnumber(state, (lua_Number)narrow);
                break;
            }
            case PACK_DOUBLE: {
                double value;
                bits = read_integer(bytes + used, 8u);
                memcpy(&value, &bits, sizeof(value));
                lua_pushnumber(state, value);
                break;
            }
            case PACK_PADDING:
                break;
            default:
                foundry_script_charge_work(state, size / FOUNDRY_SCRIPT_BYTES_PER_INSTRUCTION);
                lua_pushlstring(state, (const char *)bytes + used, size);
                break;
        }
        used += size;
    }
    lua_pushinteger(state, (lua_Integer)used + 1);
    return pushed + 1;

ends_early:
    lua_settop(state, base);
    lua_pushnil(state);
    lua_pushliteral(state, "short");
    return 2;
}

static int string_packsize(lua_State *state) {
    static const char fn[] = "string.packsize";
    const char *at = format_at(state, fn);
    lua_Integer total = 0;
    for (;;) {
        PackItem item = next_item(state, &at, fn);
        if (item.kind == PACK_END) {
            break;
        }
        if (item.kind == PACK_COUNTED) {
            return luaL_error(state, "invalid_argument: %s: 's' has no size of its own", fn);
        }
        total += item.size;
    }
    lua_pushinteger(state, total);
    return 1;
}

static const luaL_Reg string_more[] = {
    {"pack", string_pack},
    {"unpack", string_unpack},
    {"packsize", string_packsize},
    {NULL, NULL},
};

/* -- table -------------------------------------------------------------------------------- */

static int table_concat(lua_State *state) {
    static const char fn[] = "table.concat";
    const char *between = "";
    size_t between_length = 0;
    lua_Integer first = 1, last, i;
    luaL_Buffer out;
    if (lua_type(state, 1) == LUA_TUSERDATA) {
        (void)foundry_script_unwrap(state, 1);
    }
    if (lua_type(state, 1) != LUA_TTABLE) {
        return luaL_error(state, "invalid_argument: %s: argument 1 must be a table", fn);
    }
    if (!lua_isnoneornil(state, 2)) {
        if (lua_type(state, 2) != LUA_TSTRING) {
            return luaL_error(state, "invalid_argument: %s: argument 2 must be a string", fn);
        }
        between = lua_tolstring(state, 2, &between_length);
    }
    last = (lua_Integer)lua_rawlen(state, 1);
    for (i = 3; i <= 4; ++i) {
        if (!lua_isnoneornil(state, (int)i)) {
            if (!lua_isinteger(state, (int)i)) {
                return luaL_error(state, "invalid_argument: %s: argument %d must be an integer", fn, (int)i);
            }
            *(i == 3 ? &first : &last) = lua_tointeger(state, (int)i);
        }
    }
    luaL_buffinit(state, &out);
    if (first <= last) {
        if ((lua_Unsigned)last - (lua_Unsigned)first >= FOUNDRY_SCRIPT_MAX_JOINED) {
            return too_much(state, "native_work_limit: table.concat: more than 65,536 values");
        }
        foundry_script_charge_work(state, (uint64_t)(last - first) + 1u);
    }
    for (i = first; i <= last; ++i) {
        const char *text;
        char number[64];
        size_t length = 0, held = luaL_bufflen(&out);
        /* Read above the buffer's own place on the stack, and gone from it before it grows. A
         * string stays where it is, since the table still holds it. */
        lua_rawgeti(state, 1, i);
        if (lua_type(state, -1) == LUA_TSTRING) {
            text = lua_tolstring(state, -1, &length);
        } else if (lua_type(state, -1) == LUA_TNUMBER) {
            if (lua_isinteger(state, -1)) {
                (void)snprintf(number, sizeof(number), "%lld", (long long)lua_tointeger(state, -1));
            } else {
                (void)snprintf(number, sizeof(number), "%.17g", lua_tonumber(state, -1));
            }
            text = number;
            length = strlen(number);
        } else {
            return luaL_error(state, "invalid_argument: %s: value %d is a %s, not a string or a number", fn,
                              (int)i, luaL_typename(state, -1));
        }
        lua_pop(state, 1);
        /* Nothing follows the last. */
        if (i == last) {
            between_length = 0;
        }
        if (length > FOUNDRY_SCRIPT_MAX_PACKED - held ||
            between_length > FOUNDRY_SCRIPT_MAX_PACKED - held - length) {
            return too_much(state, "native_work_limit: table.concat: the result is longer than 1 MiB");
        }
        foundry_script_charge_work(state, (length + between_length) / FOUNDRY_SCRIPT_BYTES_PER_INSTRUCTION);
        luaL_addlstring(&out, text, length);
        if (i < last) {
            luaL_addlstring(&out, between, between_length);
        } else {
            break; /* `last` may be the largest there is. */
        }
    }
    luaL_pushresult(&out);
    return 1;
}

static const luaL_Reg table_library[] = {
    {"concat", table_concat},
    {NULL, NULL},
};

void foundry_script_more_math(lua_State *state) {
    luaL_setfuncs(state, math_more, 0);
    lua_pushnumber(state, 3.14159265358979323846);
    lua_setfield(state, -2, "pi");
}

void foundry_script_more_string(lua_State *state) {
    luaL_setfuncs(state, string_more, 0);
}

void foundry_script_table_library(lua_State *state) {
    lua_createtable(state, 0, 1);
    luaL_setfuncs(state, table_library, 0);
}
