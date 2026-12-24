/* The heap of a job's VM (docs/design/lua-3d.md §10): one block of memory, given once, that `malloc`
 * and the host never hear of.
 *
 * Free pieces are kept in lists by size, sixteen to each doubling, so finding one and giving one back
 * take the same few steps however broken up the block is: a script can make it as bad as it likes, and
 * a job cannot be stopped. Neighbours that are both free are always joined. Which piece is chosen
 * follows from the sizes asked for and from no address. */

#include "bridge_private.h"

#include <limits.h>
#include <string.h>

/* Everything is counted in units of this, and starts on one. */
#define UNIT 16u
#define NONE UINT32_MAX

/* The heap of the job this thread is running, if it is running one: no other code sees it. */
static __thread const FoundryScriptJobHeap *running = NULL;

const FoundryScriptJobHeap *foundry_script_job_heap_run(const FoundryScriptJobHeap *heap) {
    const FoundryScriptJobHeap *before = running;
    running = heap;
    return before;
}

/* What Lua hashes a pointer by (`lua_pointers.h`). In a job it is how far into the heap, and nothing for
 * what is not in it: some other number would be the system's choice. */
unsigned int foundry_script_pointer_number(const void *pointer) {
    size_t at;
    if (running == NULL) {
        return (unsigned int)((uintptr_t)pointer & UINT_MAX);
    }
    at = (size_t)((uintptr_t)pointer - (uintptr_t)running->memory);
    return at < (size_t)running->units * UNIT ? (unsigned int)at : 0u;
}

/* What stands before each piece. The next one is `size` units on. */
typedef struct Piece {
    /* In units, this head included; its low bit says that the piece is free. */
    uint32_t size_and_free;
    /* The size of the piece before it, or 0 for the first. */
    uint32_t before;
    /* Only in a free one: its list, as units from the start. */
    uint32_t next;
    uint32_t previous;
} Piece;

/* The part of a head that a piece in use keeps. */
#define HEAD 8u

/* A piece begins 8 bytes short of a unit, so that what it holds begins on one. */
static Piece *piece_at(const FoundryScriptJobHeap *heap, uint32_t at) {
    return (Piece *)(void *)(heap->memory + (size_t)at * UNIT + HEAD);
}

static uint32_t size_of(const Piece *piece) {
    return piece->size_and_free >> 1;
}

static int is_free(const Piece *piece) {
    return (piece->size_and_free & 1u) != 0;
}

static void set_size(FoundryScriptJobHeap *heap, uint32_t at, uint32_t size, int unused) {
    piece_at(heap, at)->size_and_free = size << 1 | (unused ? 1u : 0u);
    piece_at(heap, at + size)->before = size;
}

/* Which list a free piece of this many units is in: one for each size below 16, and then sixteen to
 * each doubling. */
static uint32_t list_of(uint32_t size) {
    uint32_t log = 0, rest = size;
    if (size < 16u) {
        return size;
    }
    while (rest > 1u) {
        rest >>= 1;
        log += 1u;
    }
    return (log - 3u) * 16u + ((size >> (log - 4u)) & 15u);
}

/* The first list whose every piece is at least this long. */
static uint32_t list_for(uint32_t size) {
    uint32_t list = list_of(size), step = 0, rest = size;
    if (size < 16u) {
        return list;
    }
    while (rest >= 32u) {
        rest >>= 1;
        step += 1u;
    }
    return (size & ((1u << step) - 1u)) == 0 ? list : list + 1u;
}

static void put_in(FoundryScriptJobHeap *heap, uint32_t at) {
    Piece *piece = piece_at(heap, at);
    uint32_t list = list_of(size_of(piece));
    piece->next = heap->lists[list];
    piece->previous = NONE;
    if (piece->next != NONE) {
        piece_at(heap, piece->next)->previous = at;
    }
    heap->lists[list] = at;
    heap->filled[list / 32u] |= 1u << (list % 32u);
}

static void take_out(FoundryScriptJobHeap *heap, uint32_t at) {
    Piece *piece = piece_at(heap, at);
    uint32_t list = list_of(size_of(piece));
    if (piece->next != NONE) {
        piece_at(heap, piece->next)->previous = piece->previous;
    }
    if (piece->previous != NONE) {
        piece_at(heap, piece->previous)->next = piece->next;
    } else {
        heap->lists[list] = piece->next;
        if (piece->next == NONE) {
            heap->filled[list / 32u] &= ~(1u << (list % 32u));
        }
    }
}

int foundry_script_job_heap_init(FoundryScriptJobHeap *heap, void *memory, size_t size) {
    size_t units = size / UNIT;
    uint32_t i;
    memset(heap->filled, 0, sizeof(heap->filled));
    for (i = 0; i < FOUNDRY_SCRIPT_JOB_HEAP_LISTS; ++i) {
        heap->lists[i] = NONE;
    }
    heap->memory = (uint8_t *)memory;
    /* The last unit is a piece of no size, which is in use for good, and what the first one's odd
     * start leaves over. */
    if (units < 3u || units > FOUNDRY_SCRIPT_JOB_HEAP_MOST / UNIT) {
        heap->units = 0;
        return 0;
    }
    heap->units = (uint32_t)units - 1u;
    set_size(heap, 0, heap->units, 1);
    piece_at(heap, 0)->before = 0;
    piece_at(heap, heap->units)->size_and_free = 0;
    put_in(heap, 0);
    return 1;
}

/* The units a piece needs to hold this many bytes. */
static uint32_t units_for(size_t bytes) {
    return (uint32_t)((bytes + HEAD + UNIT - 1u) / UNIT);
}

/* Cuts a piece that is in no list to `size`, and gives the rest back. */
static void cut(FoundryScriptJobHeap *heap, uint32_t at, uint32_t size) {
    uint32_t whole = size_of(piece_at(heap, at)), rest = whole - size, after = at + whole;
    set_size(heap, at, size, 0);
    if (rest == 0) {
        return;
    }
    if (is_free(piece_at(heap, after))) {
        take_out(heap, after);
        rest += size_of(piece_at(heap, after));
    }
    set_size(heap, at + size, rest, 1);
    put_in(heap, at + size);
}

static void *take(FoundryScriptJobHeap *heap, size_t bytes) {
    uint32_t size, list, word, at;
    if (heap->units == 0 || bytes > (size_t)heap->units * UNIT) {
        return NULL;
    }
    size = units_for(bytes);
    /* The first of its own list may be long enough, and may be all there is. */
    at = heap->lists[list_of(size)];
    if (at != NONE && size_of(piece_at(heap, at)) >= size) {
        take_out(heap, at);
        cut(heap, at, size);
        return heap->memory + ((size_t)at + 1u) * UNIT;
    }
    list = list_for(size);
    for (word = list / 32u; word < FOUNDRY_SCRIPT_JOB_HEAP_LISTS / 32u; ++word) {
        uint32_t some = heap->filled[word];
        if (word == list / 32u) {
            some &= ~(uint32_t)0 << (list % 32u);
        }
        if (some == 0) {
            continue;
        }
        list = word * 32u;
        while ((some & 1u) == 0) {
            some >>= 1;
            list += 1u;
        }
        at = heap->lists[list];
        take_out(heap, at);
        cut(heap, at, size);
        return heap->memory + ((size_t)at + 1u) * UNIT;
    }
    return NULL;
}

static uint32_t piece_of(const FoundryScriptJobHeap *heap, const void *pointer) {
    return (uint32_t)((size_t)((const uint8_t *)pointer - heap->memory) / UNIT) - 1u;
}

static void give_back(FoundryScriptJobHeap *heap, void *pointer) {
    uint32_t at = piece_of(heap, pointer);
    uint32_t size = size_of(piece_at(heap, at)), before = piece_at(heap, at)->before;
    if (before != 0 && is_free(piece_at(heap, at - before))) {
        at -= before;
        take_out(heap, at);
        size += before;
    }
    if (is_free(piece_at(heap, at + size))) {
        uint32_t after = at + size;
        take_out(heap, after);
        size += size_of(piece_at(heap, after));
    }
    set_size(heap, at, size, 1);
    put_in(heap, at);
}

void *foundry_script_job_heap_resize(void *userdata, void *pointer, size_t old_size, size_t new_size) {
    FoundryScriptJobHeap *heap = (FoundryScriptJobHeap *)userdata;
    uint32_t at, have, want, after;
    void *moved;
    if (new_size == 0) {
        if (pointer != NULL) {
            give_back(heap, pointer);
        }
        return NULL;
    }
    if (pointer == NULL) {
        return take(heap, new_size);
    }
    if (new_size > (size_t)heap->units * UNIT) {
        return NULL;
    }
    at = piece_of(heap, pointer);
    have = size_of(piece_at(heap, at));
    want = units_for(new_size);
    after = at + have;
    if (want > have && is_free(piece_at(heap, after)) &&
        size_of(piece_at(heap, after)) >= want - have) {
        take_out(heap, after);
        have += size_of(piece_at(heap, after));
        set_size(heap, at, have, 0);
    }
    if (want <= have) {
        cut(heap, at, want);
        return pointer;
    }
    moved = take(heap, new_size);
    if (moved != NULL) {
        memcpy(moved, pointer, old_size < new_size ? old_size : new_size);
        give_back(heap, pointer);
    }
    return moved;
}
