/*
 * Saves from outside, in C (saves.md §10, M47 Step 4).
 *
 * A C99 consumer of foundry.h alone, loaded as a native mod and handed FoundryApi_v9. At init it
 * calls every save entry point's refusals, then registers:
 * - t:spin, a component saved by the layout of OrbitSpin, with a converter from version 1;
 * - its storage, t:memory, by the layout of Memory, with a converter from version 1.
 *
 * Its host (engine/tests/abi_saves.zig) loads a save written at version 1 of both, re-saves it,
 * and loads that again. Between them it calls the functions this library exports:
 * - foundry_test_check(turns, launches) reads every t:spin through world_component_get_* and
 *   the raw bytes, and the storage, and answers FOUNDRY_OK when they hold what the converters
 *   (and later the setters) made;
 * - foundry_test_bump() writes through world_component_set_* and the storage bytes;
 * - foundry_test_report(missing, changed) reads the last load's package report.
 * Anything but FOUNDRY_OK names the first failed check in the host's log.
 */
#include <stddef.h>
#include <stdint.h>
#include <string.h>

#include "foundry.h"

static const FoundryApi_v9 *api;
static FoundryMod owner;
static FoundryComponentType spin_type;
static FoundryComponentType plain_kept;

/* Version 2 of t:spin, as the mod's own struct. */
typedef struct OrbitSpin {
    float speed;
    uint32_t turns;
    uint8_t lucky;
    uint8_t pad[7];
    uint64_t home;
} OrbitSpin;

/* Version 2 of t:memory. */
typedef struct Memory {
    uint64_t seed;
    uint32_t launches;
    uint32_t pad;
} Memory;

static FoundryStr text(const char *s)
{
    FoundryStr out;
    out.ptr = (const uint8_t *)s;
    out.len = (uint64_t)strlen(s);
    return out;
}

static FoundryContentId id(const char *s) { return foundry_content_id(s, strlen(s)); }
static FoundrySchemaId schema(const char *s) { return foundry_schema_id(s, strlen(s)); }

static int same(FoundryStr a, const char *b)
{
    return a.len == strlen(b) && (a.len == 0 || memcmp(a.ptr, b, (size_t)a.len) == 0);
}

static FoundryFieldLayout entry(const char *name, uint32_t offset)
{
    FoundryFieldLayout out;
    out.name = text(name);
    out.offset = offset;
    out.reserved = 0;
    return out;
}

#define CHECK(cond)                                                                       \
    do {                                                                                  \
        if (!(cond)) {                                                                    \
            (void)api->log_write(owner, FOUNDRY_LOG_WARN,                                 \
                                 text("saves_client: check failed: " #cond));             \
            return FOUNDRY_ERR_INTERNAL;                                                  \
        }                                                                                 \
    } while (0)

/* Version 1's rate, doubled, and the rest from nothing: a unit change no shape shows. */
static FoundryResult spin_from_v1(void *ctx, FoundryRecord old, uint32_t old_version, void *out)
{
    OrbitSpin *spin = (OrbitSpin *)out;
    float rate = 0.0f;
    double wide = 0.0;
    uint32_t count = 0;
    (void)ctx;
    if (old_version != 1u) return FOUNDRY_ERR_UNSUPPORTED;
    if (api->record_field_count(old, &count) != FOUNDRY_OK || count != 1u) return FOUNDRY_ERR_INVALID_ARGUMENT;
    if (api->record_get_f32(old, 0, &rate) != FOUNDRY_OK) return FOUNDRY_ERR_INVALID_ARGUMENT;
    /* The same field at full width, as a script's migration reads it. */
    if (api->record_get_f64(old, 0, &wide) != FOUNDRY_OK || (float)wide != rate) return FOUNDRY_ERR_INVALID_ARGUMENT;
    if (api->record_get_f64(old, 1, &wide) != FOUNDRY_ERR_INVALID_ARGUMENT) return FOUNDRY_ERR_INVALID_ARGUMENT;
    spin->speed = rate * 2.0f;
    spin->turns = 7u;
    spin->lucky = 1u;
    spin->home = id("t:home").hash;
    return FOUNDRY_OK;
}

static FoundryResult memory_from_v1(void *ctx, FoundryRecord old, uint32_t old_version, void *out)
{
    Memory *memory = (Memory *)out;
    int64_t count = 0;
    (void)ctx;
    if (old_version != 1u) return FOUNDRY_ERR_UNSUPPORTED;
    if (api->record_get_i64(old, 0, &count) != FOUNDRY_OK) return FOUNDRY_ERR_INVALID_ARGUMENT;
    memory->launches = (uint32_t)count;
    memory->seed = 1234u;
    return FOUNDRY_OK;
}

static FoundryResult refusals(void)
{
    FoundryFieldLayout good[4];
    FoundryFieldLayout bad[4];
    FoundryFieldLayout memory[2];
    FoundryConverter converters[2];
    FoundryComponentDesc desc;
    FoundryComponentType t;
    FoundryPackageReport report;
    FoundryPackageEntry package;
    void *bytes = NULL;
    uint32_t size = 0;

    good[0] = entry("speed", offsetof(OrbitSpin, speed));
    good[1] = entry("turns", offsetof(OrbitSpin, turns));
    good[2] = entry("lucky", offsetof(OrbitSpin, lucky));
    good[3] = entry("home", offsetof(OrbitSpin, home));
    memset(&desc, 0, sizeof desc);
    desc.schema = schema("t:spin");
    desc.name = text("t:spin");
    desc.size = (uint32_t)sizeof(OrbitSpin);
    desc.alignment = 8u;
    memset(converters, 0, sizeof converters);
    converters[0].from_version = 1u;
    converters[0].convert = spin_from_v1;

    /* Pointers and handles. */
    CHECK(api->world_register_saved_component(owner, &desc, good, 4, NULL, 0, NULL) == FOUNDRY_ERR_INVALID_ARGUMENT);
    CHECK(api->world_register_saved_component(owner, NULL, good, 4, NULL, 0, &t) == FOUNDRY_ERR_INVALID_ARGUMENT);
    CHECK(api->world_register_saved_component(owner, &desc, NULL, 4, NULL, 0, &t) == FOUNDRY_ERR_INVALID_ARGUMENT);
    CHECK(api->world_register_saved_component(owner, &desc, good, 4, NULL, 1, &t) == FOUNDRY_ERR_INVALID_ARGUMENT);

    /* A layout that lies, each way. */
    memcpy(bad, good, sizeof bad);
    CHECK(api->world_register_saved_component(owner, &desc, bad, 3, NULL, 0, &t) == FOUNDRY_ERR_INVALID_ARGUMENT);
    bad[3] = entry("away", offsetof(OrbitSpin, home));
    CHECK(api->world_register_saved_component(owner, &desc, bad, 4, NULL, 0, &t) == FOUNDRY_ERR_INVALID_ARGUMENT);
    bad[3] = entry("speed", offsetof(OrbitSpin, home));
    CHECK(api->world_register_saved_component(owner, &desc, bad, 4, NULL, 0, &t) == FOUNDRY_ERR_INVALID_ARGUMENT);
    bad[3] = entry("home", (uint32_t)sizeof(OrbitSpin));
    CHECK(api->world_register_saved_component(owner, &desc, bad, 4, NULL, 0, &t) == FOUNDRY_ERR_INVALID_ARGUMENT);
    bad[3] = entry("home", 12u);
    CHECK(api->world_register_saved_component(owner, &desc, bad, 4, NULL, 0, &t) == FOUNDRY_ERR_INVALID_ARGUMENT);
    bad[3] = entry("home", 0u);
    CHECK(api->world_register_saved_component(owner, &desc, bad, 4, NULL, 0, &t) == FOUNDRY_ERR_INVALID_ARGUMENT);

    /* A schema with a string has no layout. */
    {
        FoundryComponentDesc named = desc;
        FoundryFieldLayout name_entry = entry("label", 0u);
        named.schema = schema("t:named");
        named.name = text("t:named");
        CHECK(api->world_register_saved_component(owner, &named, &name_entry, 1, NULL, 0, &t) == FOUNDRY_ERR_INVALID_ARGUMENT);
    }

    /* Converters: from zero, from the current version, twice, without a function. */
    converters[0].from_version = 0u;
    CHECK(api->world_register_saved_component(owner, &desc, good, 4, converters, 1, &t) == FOUNDRY_ERR_INVALID_ARGUMENT);
    converters[0].from_version = 2u;
    CHECK(api->world_register_saved_component(owner, &desc, good, 4, converters, 1, &t) == FOUNDRY_ERR_INVALID_ARGUMENT);
    converters[0].from_version = 1u;
    converters[1] = converters[0];
    CHECK(api->world_register_saved_component(owner, &desc, good, 4, converters, 2, &t) == FOUNDRY_ERR_INVALID_ARGUMENT);
    converters[0].convert = NULL;
    CHECK(api->world_register_saved_component(owner, &desc, good, 4, converters, 1, &t) == FOUNDRY_ERR_INVALID_ARGUMENT);
    converters[0].convert = spin_from_v1;
    CHECK(api->world_register_saved_component(owner, &desc, good, 4, converters, 17, &t) == FOUNDRY_ERR_INVALID_ARGUMENT);

    /* An unknown schema. */
    {
        FoundryComponentDesc unknown = desc;
        unknown.schema = schema("t:nowhere");
        CHECK(api->world_register_saved_component(owner, &unknown, good, 4, NULL, 0, &t) == FOUNDRY_ERR_NOT_FOUND);
    }

    /* Storage before it exists, and its refusals. */
    memory[0] = entry("launches", offsetof(Memory, launches));
    memory[1] = entry("seed", offsetof(Memory, seed));
    CHECK(api->mod_storage_bytes(owner, &bytes, &size) == FOUNDRY_ERR_NOT_FOUND);
    CHECK(api->mod_storage_bytes(owner, NULL, &size) == FOUNDRY_ERR_INVALID_ARGUMENT);
    CHECK(api->mod_storage_register(owner, schema("t:memory"), memory, 2, 70000u, NULL, 0) == FOUNDRY_ERR_LIMIT);
    CHECK(api->mod_storage_register(owner, schema("t:memory"), memory, 1, (uint32_t)sizeof(Memory), NULL, 0) == FOUNDRY_ERR_INVALID_ARGUMENT);
    CHECK(api->mod_storage_register(owner, schema("t:nowhere"), memory, 2, (uint32_t)sizeof(Memory), NULL, 0) == FOUNDRY_ERR_NOT_FOUND);

    /* No load has happened, so there is no report. */
    CHECK(api->save_package_report(NULL) == FOUNDRY_ERR_INVALID_ARGUMENT);
    CHECK(api->save_package_report(&report) == FOUNDRY_ERR_UNAVAILABLE);
    CHECK(api->save_package_report_entry(FOUNDRY_PACKAGES_MISSING, 0, &package) == FOUNDRY_ERR_UNAVAILABLE);
    return FOUNDRY_OK;
}

static FoundryResult registrations(void)
{
    FoundryFieldLayout layout[4];
    FoundryFieldLayout memory[2];
    FoundryConverter spin_converter;
    FoundryConverter memory_converter;
    FoundryComponentDesc desc;
    FoundryComponentDesc plain;
    FoundryComponentType plain_type;
    FoundryBool savable = 0;
    void *bytes = NULL;
    uint32_t size = 0;

    layout[0] = entry("home", offsetof(OrbitSpin, home));
    layout[1] = entry("speed", offsetof(OrbitSpin, speed));
    layout[2] = entry("lucky", offsetof(OrbitSpin, lucky));
    layout[3] = entry("turns", offsetof(OrbitSpin, turns));
    memset(&desc, 0, sizeof desc);
    desc.schema = schema("t:spin");
    desc.name = text("t:spin");
    desc.size = (uint32_t)sizeof(OrbitSpin);
    desc.alignment = 8u;
    memset(&spin_converter, 0, sizeof spin_converter);
    spin_converter.from_version = 1u;
    spin_converter.convert = spin_from_v1;
    CHECK(api->world_register_saved_component(owner, &desc, layout, 4, &spin_converter, 1, &spin_type) == FOUNDRY_OK);
    CHECK(api->world_register_saved_component(owner, &desc, layout, 4, NULL, 0, &plain_type) == FOUNDRY_ERR_ALREADY_EXISTS);
    CHECK(api->world_component_type_savable(spin_type, &savable) == FOUNDRY_OK && savable == 1u);

    /* A type registered without a layout cannot be written field by field. */
    memset(&plain, 0, sizeof plain);
    plain.schema = schema("t:plain");
    plain.name = text("t:plain");
    plain.size = 4u;
    plain.alignment = 4u;
    CHECK(api->world_register_component(owner, &plain, &plain_type) == FOUNDRY_OK);
    plain_kept = plain_type;

    /* Field offsets: the layout as registered, in schema order (speed, turns, lucky, home). */
    {
        uint32_t at = 0;
        CHECK(api->world_component_type_field_offset(spin_type, 0, &at) == FOUNDRY_OK && at == offsetof(OrbitSpin, speed));
        CHECK(api->world_component_type_field_offset(spin_type, 3, &at) == FOUNDRY_OK && at == offsetof(OrbitSpin, home));
        CHECK(api->world_component_type_field_offset(spin_type, 4, &at) == FOUNDRY_ERR_INVALID_ARGUMENT);
        CHECK(api->world_component_type_field_offset(spin_type, 0, NULL) == FOUNDRY_ERR_INVALID_ARGUMENT);
        CHECK(api->world_component_type_field_offset(plain_type, 0, &at) == FOUNDRY_ERR_UNSUPPORTED);
    }
    /* Converters for a type afterwards are only for a type the caller's package declares in
     * content; t:spin is registered by code, so they are refused. */
    CHECK(api->world_component_converters(owner, spin_type, &spin_converter, 1) == FOUNDRY_ERR_REFUSED);
    CHECK(api->world_component_converters(owner, spin_type, NULL, 0) == FOUNDRY_ERR_INVALID_ARGUMENT);

    memory[0] = entry("launches", offsetof(Memory, launches));
    memory[1] = entry("seed", offsetof(Memory, seed));
    memset(&memory_converter, 0, sizeof memory_converter);
    memory_converter.from_version = 1u;
    memory_converter.convert = memory_from_v1;
    CHECK(api->mod_storage_register(owner, schema("t:memory"), memory, 2, (uint32_t)sizeof(Memory), &memory_converter, 1) == FOUNDRY_OK);
    CHECK(api->mod_storage_register(owner, schema("t:memory"), memory, 2, (uint32_t)sizeof(Memory), NULL, 0) == FOUNDRY_ERR_ALREADY_EXISTS);
    CHECK(api->mod_storage_bytes(owner, &bytes, &size) == FOUNDRY_OK);
    CHECK(bytes != NULL && size == (uint32_t)sizeof(Memory));
    CHECK(((uintptr_t)bytes % 8u) == 0u);
    return FOUNDRY_OK;
}

FOUNDRY_EXPORT FoundryResult foundry_test_check(uint32_t turns, uint32_t launches)
{
    FoundryCursor cursor = FOUNDRY_CURSOR_BEGIN;
    FoundryEntity e;
    FoundryResult r;
    uint32_t seen = 0;
    void *bytes = NULL;
    uint32_t size = 0;
    const Memory *memory;

    CHECK(api->world_query_begin(&spin_type, 1, &cursor) == FOUNDRY_OK);
    while ((r = api->world_query_next(&cursor, &e)) == FOUNDRY_OK) {
        double speed = 0.0;
        uint64_t count = 0;
        FoundryBool lucky = 0;
        FoundryContentId home;
        int64_t wrong = 0;
        OrbitSpin *raw = NULL;
        void *raw_ptr = NULL;
        uint32_t raw_size = 0;

        /* Fields by index, in the schema's order: speed, turns, lucky, home. */
        CHECK(api->world_component_get_f64(e, spin_type, 0, &speed) == FOUNDRY_OK);
        CHECK(speed == 3.0 || speed == 0.5);
        CHECK(api->world_component_get_u64(e, spin_type, 1, &count) == FOUNDRY_OK && count == turns);
        CHECK(api->world_component_get_bool(e, spin_type, 2, &lucky) == FOUNDRY_OK && lucky == 1u);
        CHECK(api->world_component_get_id(e, spin_type, 3, &home) == FOUNDRY_OK && home.hash == id("t:home").hash);
        CHECK(api->world_component_get_i64(e, spin_type, 1, &wrong) == FOUNDRY_ERR_INVALID_ARGUMENT);
        CHECK(api->world_component_get_u64(e, spin_type, 9, &count) == FOUNDRY_ERR_INVALID_ARGUMENT);
        CHECK(api->world_component_get_u64(e, spin_type, 1, NULL) == FOUNDRY_ERR_INVALID_ARGUMENT);
        CHECK(api->world_component_bytes(owner, e, spin_type, &raw_ptr, &raw_size) == FOUNDRY_OK);
        raw = (OrbitSpin *)raw_ptr;
        CHECK(raw_size == (uint32_t)sizeof(OrbitSpin) && raw->turns == turns && raw->lucky == 1u);
        seen += 1u;
    }
    CHECK(r == FOUNDRY_END);
    CHECK(seen == 2u);

    CHECK(api->mod_storage_bytes(owner, &bytes, &size) == FOUNDRY_OK);
    memory = (const Memory *)bytes;
    CHECK(memory->launches == launches && memory->seed == 1234u);
    return FOUNDRY_OK;
}

FOUNDRY_EXPORT FoundryResult foundry_test_bump(void)
{
    FoundryCursor cursor = FOUNDRY_CURSOR_BEGIN;
    FoundryEntity e;
    FoundryResult r;
    void *bytes = NULL;
    uint32_t size = 0;
    volatile double zero = 0.0;

    CHECK(api->world_query_begin(&spin_type, 1, &cursor) == FOUNDRY_OK);
    while ((r = api->world_query_next(&cursor, &e)) == FOUNDRY_OK) {
        CHECK(api->world_component_set_u64(owner, e, spin_type, 1, 8u) == FOUNDRY_OK);
        CHECK(api->world_component_set_u64(owner, e, spin_type, 1, UINT64_C(1) << 40) == FOUNDRY_ERR_INVALID_ARGUMENT);
        CHECK(api->world_component_set_f64(owner, e, spin_type, 0, 1.0 / zero) == FOUNDRY_ERR_INVALID_ARGUMENT);
        CHECK(api->world_component_set_f64(owner, e, spin_type, 0, 1e300) == FOUNDRY_ERR_INVALID_ARGUMENT);
        CHECK(api->world_component_set_i64(owner, e, spin_type, 1, 8) == FOUNDRY_ERR_INVALID_ARGUMENT);
        CHECK(api->world_component_set_bool(owner, e, spin_type, 2, 5u) == FOUNDRY_OK);
        CHECK(api->world_component_set_id(owner, e, spin_type, 3, id("t:home")) == FOUNDRY_OK);
    }
    CHECK(r == FOUNDRY_END);
    /* A type registered without a layout cannot be written field by field. */
    CHECK(api->world_create_entity(&e) == FOUNDRY_OK);
    CHECK(api->world_add_component(e, plain_kept, NULL, 0) == FOUNDRY_OK);
    CHECK(api->world_component_set_u64(owner, e, plain_kept, 0, 1u) == FOUNDRY_ERR_REFUSED);
    CHECK(api->world_destroy_entity(e) == FOUNDRY_OK);
    CHECK(api->mod_storage_bytes(owner, &bytes, &size) == FOUNDRY_OK);
    ((Memory *)bytes)->launches += 1u;
    return FOUNDRY_OK;
}

FOUNDRY_EXPORT FoundryResult foundry_test_report(uint32_t missing, uint32_t changed)
{
    FoundryPackageReport report;
    FoundryPackageEntry package;
    CHECK(api->save_package_report(&report) == FOUNDRY_OK);
    CHECK(report.known == 1u && report.missing == missing && report.changed == changed);
    CHECK(report.added == 0u && report.carried == 0u && report.reordered == 0u);
    if (missing == 1u) {
        CHECK(api->save_package_report_entry(FOUNDRY_PACKAGES_MISSING, 0, &package) == FOUNDRY_OK);
        CHECK(same(package.name, "gone:content") && package.id.hash == id("gone:content").hash);
        CHECK(package.types == 1u && package.components == 1u);
    }
    if (changed == 1u) {
        CHECK(api->save_package_report_entry(FOUNDRY_PACKAGES_CHANGED, 0, &package) == FOUNDRY_OK);
        CHECK(same(package.name, "t:saves_client") && package.version == 2u && package.saved_version == 1u);
    }
    CHECK(api->save_package_report_entry(FOUNDRY_PACKAGES_ADDED, 0, &package) == FOUNDRY_ERR_INVALID_ARGUMENT);
    CHECK(api->save_package_report_entry(9u, 0, &package) == FOUNDRY_ERR_INVALID_ARGUMENT);
    return FOUNDRY_OK;
}

FOUNDRY_EXPORT FoundryResult foundry_mod_init(FoundryGetApi get_api, FoundryMod self)
{
    FoundryResult r;
    api = (const FoundryApi_v9 *)get_api(FOUNDRY_API_VERSION_9);
    if (api == NULL) return FOUNDRY_ERR_UNSUPPORTED;
    owner = self;
    if (api->version != 9u || api->size != sizeof(FoundryApi_v9)) return FOUNDRY_ERR_UNSUPPORTED;
    r = refusals();
    if (r != FOUNDRY_OK) return r;
    return registrations();
}
