/* A package's other files: `foundry.import` (ADR-0113, docs/design/lua-3d.md §8).
 *
 * A module is a `foundry:script` asset like the entry, found by its content ID, so a mod may
 * override one. It runs here, in its importer's VM and on its importer's budgets, once for each side
 * of the package. `script->files` remembers each file that was asked for, found or not: the manager
 * watches them, and a change to any one rebuilds the package. */

#include "bridge_private.h"

#include "lauxlib.h"

#include <stdio.h>
#include <string.h>

/* What each side's modules returned, by name: a table each, whose addresses are the keys. */
static const char modules_keys[2] = {0, 0};

void foundry_script_reset_modules(lua_State *state, FoundryScript *script) {
    uint32_t side;
    for (side = 0; side < 2u; ++side) {
        lua_newtable(state);
        lua_rawsetp(state, LUA_REGISTRYINDEX, &modules_keys[side]);
    }
    script->files.count = 0;
    script->files.bytes = 0;
    script->import_depth = 0;
}

/* `<namespace>:`, colon and all, of a content ID; or 0. */
static size_t namespace_length(const char *name, size_t length) {
    const char *colon = (const char *)memchr(name, ':', length);
    return colon == NULL ? 0u : (size_t)(colon - name) + 1u;
}

static int may_import(const FoundryScript *script, const char *name, size_t length) {
    size_t wanted = namespace_length(name, length);
    uint32_t i;
    for (i = 0; i < script->package_count; ++i) {
        const FoundryStr *package = &script->packages[i];
        if (wanted != 0 && namespace_length((const char *)package->ptr, (size_t)package->len) == wanted &&
            memcmp(package->ptr, name, wanted) == 0) {
            return 1;
        }
    }
    return 0;
}

/* The file already in the list, or a new last one for it. */
static FoundryScriptFile *file_for(lua_State *state, FoundryScript *script, FoundryContentId id,
                                   const char *name, size_t length) {
    FoundryScriptFiles *files = &script->files;
    FoundryScriptFile *file;
    uint32_t i;
    for (i = 0; i < files->count; ++i) {
        if (files->files[i].id.hash == id.hash) {
            return &files->files[i];
        }
    }
    if (files->count == FOUNDRY_SCRIPT_MAX_MODULES) {
        luaL_error(state, "limit: foundry.import: a package may import at most %d modules",
                   (int)FOUNDRY_SCRIPT_MAX_MODULES);
        return NULL;
    }
    file = &files->files[files->count];
    memset(file, 0, sizeof(*file));
    file->id = id;
    memcpy(file->name, name, length);
    files->count += 1u;
    return file;
}

static const char *result_text(const FoundryScript *script, FoundryResult result, char *buffer,
                               size_t capacity) {
    FoundryStr text = {NULL, 0};
    if (script->api->result_name != NULL) {
        text = script->api->result_name(result);
    }
    (void)snprintf(buffer, capacity, "%.*s", text.ptr == NULL ? 7 : (int)text.len,
                   text.ptr == NULL ? "unknown" : (const char *)text.ptr);
    return buffer;
}

/* Pushes the file's text, in memory the VM owns and will collect. */
static const char *read_file(lua_State *state, FoundryScript *script, FoundryScriptFile *file,
                             size_t *length) {
    const FoundryApi_v2 *api = script->api;
    char why[48];
    uint64_t needed = 0, revision = 0;
    FoundryRecord record;
    FoundryResult result;
    char *text;
    if (api->asset_acquire == NULL || api->script_source_copy == NULL || api->content_find == NULL) {
        luaL_error(state, "unavailable: foundry.import: this host publishes no script source");
    }
    if (file->asset.bits == 0) {
        /* Asked of content first: the asset registry reports a name it does not know. */
        if (api->content_find(file->id, &record) != FOUNDRY_OK) {
            luaL_error(state, "source_rejected: foundry.import: there is no '%s' in the loaded content",
                       file->name);
        }
        result = api->asset_acquire(file->id, &file->asset);
        if (result != FOUNDRY_OK) {
            file->asset.bits = 0;
            luaL_error(state, "source_rejected: foundry.import: '%s' could not be loaded: %s", file->name,
                       result_text(script, result, why, sizeof(why)));
        }
    }
    /* The sizing answer is `limit`, as it is for the entry (`manager.zig`). */
    result = api->script_source_copy(file->asset, NULL, 0, &needed, &revision);
    if (result != FOUNDRY_OK && result != FOUNDRY_ERR_LIMIT) {
        luaL_error(state, "source_rejected: foundry.import: '%s' is not a script: %s", file->name,
                   result_text(script, result, why, sizeof(why)));
    }
    file->revision = revision;
    if (needed == 0 || needed > FOUNDRY_SCRIPT_MAX_SOURCE) {
        luaL_error(state, "source_rejected: foundry.import: '%s' must have between 1 byte and %d KiB",
                   file->name, (int)(FOUNDRY_SCRIPT_MAX_SOURCE / 1024u));
    }
    if (file->bytes == 0) {
        if (needed > FOUNDRY_SCRIPT_MAX_PACKAGE_SOURCE - script->source_len - script->files.bytes) {
            luaL_error(state, "limit: foundry.import: with '%s' the package's scripts would pass %d KiB",
                       file->name, (int)(FOUNDRY_SCRIPT_MAX_PACKAGE_SOURCE / 1024u));
        }
        file->bytes = (uint32_t)needed;
        script->files.bytes += (uint32_t)needed;
    }
    text = (char *)lua_newuserdatauv(state, (size_t)needed, 0);
    result = api->script_source_copy(file->asset, (uint8_t *)text, needed, &needed, &revision);
    if (result != FOUNDRY_OK) {
        luaL_error(state, "source_rejected: foundry.import: '%s' could not be copied: %s", file->name,
                   result_text(script, result, why, sizeof(why)));
    }
    if (memchr(text, '\0', (size_t)needed) != NULL || text[0] == LUA_SIGNATURE[0]) {
        luaL_error(state, "source_rejected: foundry.import: '%s' is not text", file->name);
    }
    *length = (size_t)needed;
    return text;
}

/* `a imports b imports a`, from the first file that is on the way round. */
static void refuse_cycle(lua_State *state, const FoundryScript *script, uint32_t first,
                         const char *name) {
    luaL_Buffer text;
    uint32_t i;
    luaL_buffinit(state, &text);
    for (i = first; i < script->import_depth; ++i) {
        luaL_addstring(&text, script->import_chain[i]);
        luaL_addstring(&text, " imports ");
    }
    luaL_addstring(&text, name);
    luaL_pushresult(&text);
    luaL_error(state, "contract: foundry.import: %s", lua_tostring(state, -1));
}

static int call_import(lua_State *state) {
    static const char fn[] = "foundry.import";
    FoundryScript *script = foundry_script_enter(state, fn);
    FoundryScriptFile *file;
    FoundryContentId id = {0};
    FoundryStr given;
    const char *name, *text;
    size_t length = 0, source_length = 0;
    uint32_t i;
    char chunk[FOUNDRY_SCRIPT_MAX_CHUNK_NAME + 2];

    if (script->loading == 0) {
        return luaL_error(state, "contract: %s: may be called only while a file loads, not from a function that runs later", fn);
    }
    if (lua_gettop(state) != 1 || lua_type(state, 1) != LUA_TSTRING) {
        return luaL_error(state, "invalid_argument: %s: takes one content id, written as a string", fn);
    }
    name = lua_tolstring(state, 1, &length);
    given.ptr = (const uint8_t *)name;
    given.len = length;
    if (length > FOUNDRY_SCRIPT_MAX_CHUNK_NAME || script->api->id_from_string == NULL ||
        script->api->id_from_string(given, &id) != FOUNDRY_OK) {
        return luaL_error(state, "invalid_argument: %s: '%s' is not a content id", fn, name);
    }
    if (!may_import(script, name, length)) {
        return luaL_error(state, "contract: %s: '%s' belongs to a package this one's manifest does not require", fn, name);
    }

    lua_rawgetp(state, LUA_REGISTRYINDEX, &modules_keys[script->frame_side]);
    lua_pushvalue(state, 1);
    if (lua_rawget(state, 2) != LUA_TNIL) {
        return 1;
    }
    lua_settop(state, 2);

    for (i = 0; i < script->import_depth; ++i) {
        if (strcmp(script->import_chain[i], name) == 0) {
            refuse_cycle(state, script, i, name);
        }
    }
    /* The entry is the first link and not one of the eight. */
    if (script->import_depth > FOUNDRY_SCRIPT_MAX_IMPORT_DEPTH) {
        return luaL_error(state, "limit: %s: imports go at most %d deep", fn, (int)FOUNDRY_SCRIPT_MAX_IMPORT_DEPTH);
    }

    file = file_for(state, script, id, name, length);
    text = read_file(state, script, file, &source_length);
    chunk[0] = '=';
    memcpy(chunk + 1, file->name, length + 1u);
    if (luaL_loadbufferx(state, text, source_length, chunk, "t") != LUA_OK) {
        if (script->failure == SCRIPT_FAILURE_NONE && lua_type(state, -1) == LUA_TSTRING) {
            script->failure = SCRIPT_FAILURE_COMPILE;
        }
        return lua_error(state);
    }
    foundry_script_use_side(state, script);
    script->import_chain[script->import_depth] = file->name;
    script->import_depth += 1u;
    lua_call(state, 0, 1);
    script->import_depth -= 1u;
    if (lua_type(state, -1) == LUA_TNIL) {
        return luaL_error(state, "contract: %s: '%s' returned nothing", fn, file->name);
    }
    lua_pushvalue(state, 1);
    lua_pushvalue(state, -2);
    lua_rawset(state, 2);
    return 1;
}

void foundry_script_install_import(lua_State *state) {
    lua_pushcfunction(state, call_import);
    lua_setfield(state, -2, "import");
}
