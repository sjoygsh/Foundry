// Foundry's distance-glyph shader — scalable text magnified from signed distance fields
// (`docs/design/game-ui.md` §11.2, ADR-0098). Engine-owned and embedded, like `glyph.metal`.
//
// The vertex is the sprite vertex, as for `glyph.metal`, and the page travels in `u`'s
// whole-number part. A page texel holds the distance from its centre to the outline, 128/255 on
// the edge and a spread of 8 pixels at the field's base size either side. Coverage is the
// distance passed through a smoothstep one screen pixel wide, the width taken from how many
// texels a screen pixel spans, so it stays one pixel at every magnification and needs no
// uniform beyond the sprite path's.
//
//   attribute 0,1,2  -> render2d.sprite.Vertex, as sprite.metal
//   buffer(8)        -> inline constants, both stages
//   texture(0)       -> bind group 0, binding 0: the pages, a d2_array of r8_unorm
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
    float distance = pages.sample(page_sampler, uv, uint(layer)).r;
    // Half a screen pixel of distance either side of the edge: the field falls 16/255 a texel
    // (128/255 over the spread of 8), times the texels one screen pixel spans. Taken from the
    // geometry, not from the filtered samples, which a GPU may round to eight bits.
    float2 texels = fwidth(uv * float2(pages.get_width(), pages.get_height()));
    float half_width = max(0.25 * (texels.x + texels.y) * (16.0 / 255.0), 1.0 / 1024.0);
    const float edge = 128.0 / 255.0;
    float coverage = smoothstep(edge - half_width, edge + half_width, distance);
    // The tint is premultiplied on the CPU, as for coverage glyphs.
    return in.color * coverage;
}
