/* The other end of `string.pack` (docs/design/lua-3d.md §9): a C program's own struct, copied out of
 * the bytes a script made, and into bytes a script will read. */

#include <stdint.h>
#include <string.h>

typedef struct Vertex {
    float position[3];
    uint16_t u, v;
    int8_t normal[3];
    uint8_t flags;
    int32_t bone;
    double when;
    int64_t id;
} Vertex;

typedef char vertex_has_no_hidden_padding[sizeof(Vertex) == 40 ? 1 : -1];

/* The first check that fails, or 0. A name of one counted byte follows the vertex. */
int foundry_test_read_vertex(const uint8_t *bytes, size_t length) {
    Vertex vertex;
    if (length != sizeof(vertex) + 1 + 5) return 1;
    memcpy(&vertex, bytes, sizeof(vertex));
    if (vertex.position[0] != 1.5f || vertex.position[1] != -2.25f || vertex.position[2] != 0.1f) return 2;
    if (vertex.u != 65535 || vertex.v != 258) return 3;
    if (vertex.normal[0] != -128 || vertex.normal[1] != 0 || vertex.normal[2] != 127) return 4;
    if (vertex.flags != 200) return 5;
    if (vertex.bone != -70000) return 6;
    if (vertex.when != 0.1) return 7;
    if (vertex.id != INT64_MIN) return 8;
    if (bytes[sizeof(vertex)] != 5 || memcmp(bytes + sizeof(vertex) + 1, "tulip", 5) != 0) return 9;
    return 0;
}

size_t foundry_test_write_vertex(uint8_t *bytes) {
    const Vertex vertex = {{3.5f, 0.0f, -0.2f}, 7, 40000, {1, -1, -128}, 255, INT32_MIN, 1e300, -2};
    memcpy(bytes, &vertex, sizeof(vertex));
    return sizeof(vertex);
}
