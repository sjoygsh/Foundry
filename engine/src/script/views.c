/*
 * What binding 3 adds to the language itself (ADR-0111; lua-3d.md §5): tables a script may read and
 * not write, and the one way its frame side speaks to its simulation side.
 *
 * A view is a userdata over a table, which it keeps in its user value. `pairs`, `ipairs`, `#` and
 * `type` treat it as that table. Nothing in the environment can take it off again.
 */

#include "bridge_private.h"

#include "lauxlib.h"

#include <math.h>

#define VIEW_METATABLE "foundry.view"

typedef struct ScriptView {
    uint32_t kind;
} ScriptView;

/* Registry keys. Their addresses are the keys. */
static const char view_cache_key = 0;
static const char message_queue_key = 0;
static const char own_registry_key = 0;
static const char view_registry_key = 0;

int foundry_script_is_view(lua_State *state, int index) {
    return luaL_testudata(state, index, VIEW_METATABLE) != NULL;
}

int foundry_script_unwrap(lua_State *state, int index) {
    if (!foundry_script_is_view(state, index)) {
        return 0;
    }
    (void)lua_getiuservalue(state, index, 1);
    lua_replace(state, index);
    return 1;
}

/* The same table answers the same view for as long as either is held, so `state.a == state.a`, and
 * a frame that reads the same state each time makes nothing new. */
void foundry_script_push_view(lua_State *state, ScriptViewKind kind) {
    int table = lua_gettop(state);
    ScriptView *view;
    luaL_checkstack(state, 6, "a view");
    lua_rawgetp(state, LUA_REGISTRYINDEX, &view_cache_key);
    lua_pushvalue(state, table);
    if (lua_rawget(state, table + 1) == LUA_TNIL) {
        lua_pop(state, 1);
        view = (ScriptView *)lua_newuserdatauv(state, sizeof(ScriptView), 1);
        view->kind = (uint32_t)kind;
        lua_pushvalue(state, table);
        lua_setiuservalue(state, -2, 1);
        luaL_setmetatable(state, VIEW_METATABLE);
        lua_pushvalue(state, table);
        lua_pushvalue(state, -2);
        lua_rawset(state, table + 1);
    }
    lua_replace(state, table);
    lua_settop(state, table);
}

static const char *kind_name(const ScriptView *view) {
    switch ((ScriptViewKind)view->kind) {
        case SCRIPT_VIEW_STATE:
            return "state";
        case SCRIPT_VIEW_OWN:
            return "own";
        default:
            return "a library";
    }
}

static int view_index(lua_State *state) {
    const ScriptView *view = (const ScriptView *)luaL_checkudata(state, 1, VIEW_METATABLE);
    const ScriptValue *value;
    (void)lua_getiuservalue(state, 1, 1);
    lua_pushvalue(state, 2);
    switch (lua_rawget(state, -2)) {
        case LUA_TTABLE:
            foundry_script_push_view(state, (ScriptViewKind)view->kind);
            break;
        case LUA_TUSERDATA:
            /* A generator is the one value that changes in place. A frame that drew from the
             * simulation's would change what the next tick draws. */
            value = foundry_script_test_value(state, -1);
            if (value != NULL && value->tag == TAG_RNG) {
                foundry_script_push_copy(state, value);
            }
            break;
        case LUA_TFUNCTION:
            if (view->kind != SCRIPT_VIEW_LIBRARY) {
                /* It would run in the frame with the simulation's own locals. */
                return luaL_error(state, "contract: %s holds a function, which a frame may not have",
                                  kind_name(view));
            }
            break;
        default:
            break;
    }
    return 1;
}

static int view_newindex(lua_State *state) {
    const ScriptView *view = (const ScriptView *)luaL_checkudata(state, 1, VIEW_METATABLE);
    const char *why = view->kind == SCRIPT_VIEW_LIBRARY
        ? "is read-only" : "is read-only in a frame; use foundry.send, and change it in update";
    if (lua_type(state, 2) == LUA_TSTRING) {
        return luaL_error(state, "contract: '%s': %s %s", lua_tostring(state, 2), kind_name(view), why);
    }
    if (lua_isinteger(state, 2)) {
        return luaL_error(state, "contract: [%I]: %s %s", (LUAI_UACINT)lua_tointeger(state, 2),
                          kind_name(view), why);
    }
    return luaL_error(state, "contract: %s %s", kind_name(view), why);
}

static int view_len(lua_State *state) {
    (void)luaL_checkudata(state, 1, VIEW_METATABLE);
    (void)lua_getiuservalue(state, 1, 1);
    lua_pushinteger(state, (lua_Integer)lua_rawlen(state, -1));
    return 1;
}

/* -- Messages -------------------------------------------------------------------------- */

typedef struct CopyWalk {
    size_t bytes;
    size_t limit;
} CopyWalk;

/* Pushes a plain copy of the value at `index`, an absolute one. Zero, having pushed nothing, when
 * it does not fit. A value that no message may carry raises. */
static int copy_plain(lua_State *state, int index, uint32_t depth, CopyWalk *walk) {
    size_t length = 0;
    luaL_checkstack(state, 6, "foundry.send");
    switch (lua_type(state, index)) {
        case LUA_TNIL:
        case LUA_TBOOLEAN:
            walk->bytes += 8u;
            break;
        case LUA_TNUMBER:
            if (!lua_isinteger(state, index) && !isfinite((double)lua_tonumber(state, index))) {
                return luaL_error(state, "invalid_argument: foundry.send: a message holds a number that is not finite");
            }
            walk->bytes += 8u;
            break;
        case LUA_TSTRING:
            (void)lua_tolstring(state, index, &length);
            walk->bytes += 8u + length;
            break;
        case LUA_TTABLE: {
            int copy;
            if (depth > FOUNDRY_SCRIPT_MAX_STATE_DEPTH) {
                return luaL_error(state, "invalid_argument: foundry.send: a message nests deeper than %d tables",
                                  (int)FOUNDRY_SCRIPT_MAX_STATE_DEPTH);
            }
            walk->bytes += 16u;
            if (walk->bytes > walk->limit) {
                return 0;
            }
            lua_newtable(state);
            copy = lua_gettop(state);
            lua_pushnil(state);
            while (lua_next(state, index) != 0) {
                int value = lua_gettop(state);
                if (lua_type(state, -2) != LUA_TSTRING && !lua_isinteger(state, -2)) {
                    return luaL_error(state, "invalid_argument: foundry.send: a message is keyed by a %s; only integers and strings are carried",
                                      luaL_typename(state, -2));
                }
                if (!copy_plain(state, value - 1, depth + 1u, walk) ||
                    !copy_plain(state, value, depth + 1u, walk)) {
                    lua_settop(state, copy - 1);
                    return 0;
                }
                lua_rawset(state, copy);
                lua_settop(state, value - 1);
            }
            return 1;
        }
        case LUA_TUSERDATA: {
            const ScriptValue *value;
            if (foundry_script_is_view(state, index)) {
                int fits;
                lua_pushvalue(state, index);
                (void)foundry_script_unwrap(state, lua_gettop(state));
                fits = copy_plain(state, lua_gettop(state), depth, walk);
                lua_remove(state, fits ? -2 : -1);
                return fits;
            }
            value = foundry_script_test_value(state, index);
            if (value == NULL || value->serial != 0) {
                return luaL_error(state, "invalid_argument: foundry.send: a message holds a value that dies with this frame");
            }
            walk->bytes += 32u;
            if (walk->bytes > walk->limit) {
                return 0;
            }
            foundry_script_push_copy(state, value);
            return 1;
        }
        default:
            return luaL_error(state, "invalid_argument: foundry.send: a message cannot carry a %s",
                              luaL_typename(state, index));
    }
    if (walk->bytes > walk->limit) {
        return 0;
    }
    lua_pushvalue(state, index);
    return 1;
}

static int f_send(lua_State *state) {
    const char *fn = "foundry.send";
    FoundryScript *script = foundry_script_enter(state, fn);
    CopyWalk walk;
    size_t length = 0;
    if (script->phase != FOUNDRY_SCRIPT_PHASE_FRAME) {
        return luaL_error(state, "contract: %s: may be called only in frame; update changes the state itself", fn);
    }
    if (lua_gettop(state) > 2) {
        return luaL_error(state, "invalid_argument: %s: takes a name and one value", fn);
    }
    if (lua_type(state, 1) != LUA_TSTRING) {
        return luaL_error(state, "invalid_argument: %s: argument 1 must be a string", fn);
    }
    (void)lua_tolstring(state, 1, &length);
    if (length == 0 || length > FOUNDRY_SCRIPT_MAX_MESSAGE_NAME) {
        return luaL_error(state, "invalid_argument: %s: a name has 1 to %d bytes", fn,
                          (int)FOUNDRY_SCRIPT_MAX_MESSAGE_NAME);
    }
    lua_settop(state, 2);
    walk.bytes = 8u + length;
    walk.limit = FOUNDRY_SCRIPT_MAX_MESSAGE_BYTES - script->message_bytes;
    if (script->message_count >= FOUNDRY_SCRIPT_MAX_MESSAGES || !copy_plain(state, 2, 1u, &walk)) {
        lua_pushnil(state);
        lua_pushliteral(state, "limit");
        return 2;
    }
    lua_createtable(state, 0, 2);
    lua_pushvalue(state, 1);
    lua_setfield(state, -2, "name");
    lua_insert(state, -2);
    lua_setfield(state, -2, "value");
    lua_rawgetp(state, LUA_REGISTRYINDEX, &message_queue_key);
    lua_insert(state, -2);
    lua_rawseti(state, -2, (lua_Integer)script->message_count + 1);
    /* Counted once it is in: a refused allocation leaves the queue as it was. */
    script->message_count += 1u;
    script->message_bytes += walk.bytes;
    lua_pushboolean(state, 1);
    return 1;
}

void foundry_script_take_messages(lua_State *state, FoundryScript *script) {
    lua_newtable(state);
    lua_rawgetp(state, LUA_REGISTRYINDEX, &message_queue_key);
    lua_insert(state, -2);
    lua_rawsetp(state, LUA_REGISTRYINDEX, &message_queue_key);
    script->message_count = 0;
    script->message_bytes = 0;
}

/* -- The two sides' tables ------------------------------------------------------------- */

void foundry_script_reset_sides(lua_State *state, FoundryScript *script) {
    lua_newtable(state);
    lua_rawsetp(state, LUA_REGISTRYINDEX, &own_registry_key);
    lua_newtable(state);
    lua_rawsetp(state, LUA_REGISTRYINDEX, &view_registry_key);
    foundry_script_take_messages(state, script);
    lua_pop(state, 1);
}

void foundry_script_push_own(lua_State *state) {
    lua_rawgetp(state, LUA_REGISTRYINDEX, &own_registry_key);
}

void foundry_script_push_frame_view(lua_State *state) {
    lua_rawgetp(state, LUA_REGISTRYINDEX, &view_registry_key);
}

void foundry_script_install_send(lua_State *state) {
    lua_pushcfunction(state, f_send);
    lua_setfield(state, -2, "send");
}

void foundry_script_open_views(lua_State *state) {
    luaL_newmetatable(state, VIEW_METATABLE);
    lua_pushcfunction(state, view_index);
    lua_setfield(state, -2, "__index");
    lua_pushcfunction(state, view_newindex);
    lua_setfield(state, -2, "__newindex");
    lua_pushcfunction(state, view_len);
    lua_setfield(state, -2, "__len");
    lua_pushboolean(state, 0);
    lua_setfield(state, -2, "__metatable");
    lua_pop(state, 1);

    /* Weak in its keys: a view goes when nothing holds the table or the view. */
    lua_newtable(state);
    lua_createtable(state, 0, 1);
    lua_pushliteral(state, "k");
    lua_setfield(state, -2, "__mode");
    lua_setmetatable(state, -2);
    lua_rawsetp(state, LUA_REGISTRYINDEX, &view_cache_key);

    foundry_script_reset_sides(state, foundry_script_from_state(state));
}
