/* How Lua counts a pointer, for the two of its files that hash one (docs/design/lua-3d.md §10).
 *
 * Lua hashes a key that is a table or a function by its address. That never shows in an order, since
 * `pairs` has its own, but it decides when a table that things come and go in is made again and how
 * long, and so how much memory the table needs. Where the system put a script's memory would then decide
 * whether a script near its limit runs or stops, which a tick would see (I9).
 *
 * So `lua_ltable.c` and `lua_lstring.c` compile Lua's own files, unchanged, after this. */

#ifndef FOUNDRY_LUA_POINTERS_H
#define FOUNDRY_LUA_POINTERS_H

#include "lprefix.h"
#include "llimits.h"

unsigned int foundry_script_pointer_number(const void *pointer);

#undef point2uint
#define point2uint(p) foundry_script_pointer_number((const void *)(p))

#endif
