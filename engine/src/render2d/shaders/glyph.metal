// Foundry's glyph shader — scalable text from the glyph pages (`docs/design/text.md` §7,
// ADR-0095). Engine-owned and embedded, like `sprite.metal`, for the same reasons.
//
// The vertex is the sprite vertex, unchanged: the batcher, the vertex buffers and the jobs
// that write them are shared with sprites. The page a glyph lives on travels in that vertex
// as the whole-number part of `u`, which a page's own coordinates never reach (a cell is
// inset by its padding from every edge, so `u` stays strictly inside its page).
//
//   attribute 0,1,2  -> render2d.sprite.Vertex, as sprite.metal
//   buffer(8)        -> inline constants, both stages
//   texture(0)       -> bind group 0, binding 0: the pages, a d2_array of r8_unorm coverage
//   sampler(0)       -> bind group 0, binding 1

#include <metal_stdlib>
using namespace metal;

struct VertexIn {
    float2 position [[attribute(0)]];
    float2 uv       [[attribute(1)]];
    float4 color    [[attribute(2)]];
};

struct VertexOut {
    float4 position [[position]];
    float2 uv;
    float4 color;
};

struct Constants {
    float4x4 view_projection;
};

vertex VertexOut vertexMain(VertexIn in [[stage_in]],
                              constant Constants &constants [[buffer(8)]])
{
    VertexOut out;
    out.position = constants.view_projection * float4(in.position, 0.0, 1.0);
    out.uv = in.uv;
    out.color = in.color;
    return out;
}

fragment float4 fragmentMain(VertexOut in [[stage_in]],
                               texture2d_array<float> pages [[texture(0)]],
                               sampler page_sampler [[sampler(0)]])
{
    float layer = floor(in.uv.x);
    float2 uv = float2(in.uv.x - layer, in.uv.y);
    // Coverage is linear and is the glyph's alpha; the tint is premultiplied on the CPU, so
    // scaling all four channels by coverage is a premultiplied alpha glyph.
    float coverage = pages.sample(page_sampler, uv, uint(layer)).r;
    return in.color * coverage;
}
