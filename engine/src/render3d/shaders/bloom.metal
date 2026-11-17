// The bloom chain's two passes (tone.md §6), each held to render3d/tone.zig's bloomDownTexel and
// bloomUpTexel by readbacks: the 13-tap downsample, Karis's average on the first level, and the
// 3x3 tent of the next smaller up level added to each down level, into a texture of its own.
#include <metal_stdlib>
using namespace metal;
struct BloomOut { float4 position [[position]]; float2 uv; };
// renderer.zig's BloomConstants: x the tent's radius in the source's texels, y 1 for Karis's average.
struct BloomConstants { float4 parameters; };
vertex BloomOut bloomVertex(uint id [[vertex_id]]) {
    float2 xy = float2(float((id << 1) & 2), float(id & 2));
    BloomOut out;
    out.position = float4(xy * 2.0 - 1.0, 0, 1);
    out.uv = float2(xy.x, 1.0 - xy.y);
    return out;
}
static float luma(float3 c) { return dot(c, float3(0.2126729, 0.7151522, 0.0721750)); }
// One group of four reads, each weighted by 1 / (1 + luma) with Karis's average, normalised.
static float3 group(float3 a, float3 b, float3 c, float3 d, bool karis) {
    float4 w = karis ? 1.0 / (1.0 + float4(luma(a), luma(b), luma(c), luma(d))) : float4(1.0);
    return (a * w.x + b * w.y + c * w.z + d * w.w) / (w.x + w.y + w.z + w.w);
}
fragment float4 bloomDown(BloomOut in [[stage_in]],
                          texture2d<float> source [[texture(0)]],
                          sampler source_sampler [[sampler(0)]],
                          constant BloomConstants &k [[buffer(8)]]) {
    float2 t = 1.0 / float2(source.get_width(), source.get_height());
    float2 uv = in.uv;
    float3 a = source.sample(source_sampler, uv + t * float2(-2, -2)).rgb;
    float3 b = source.sample(source_sampler, uv + t * float2(0, -2)).rgb;
    float3 c = source.sample(source_sampler, uv + t * float2(2, -2)).rgb;
    float3 d = source.sample(source_sampler, uv + t * float2(-1, -1)).rgb;
    float3 e = source.sample(source_sampler, uv + t * float2(1, -1)).rgb;
    float3 f = source.sample(source_sampler, uv + t * float2(-2, 0)).rgb;
    float3 g = source.sample(source_sampler, uv).rgb;
    float3 h = source.sample(source_sampler, uv + t * float2(2, 0)).rgb;
    float3 i = source.sample(source_sampler, uv + t * float2(-1, 1)).rgb;
    float3 j = source.sample(source_sampler, uv + t * float2(1, 1)).rgb;
    float3 l = source.sample(source_sampler, uv + t * float2(-2, 2)).rgb;
    float3 m = source.sample(source_sampler, uv + t * float2(0, 2)).rgb;
    float3 n = source.sample(source_sampler, uv + t * float2(2, 2)).rgb;
    bool karis = k.parameters.y != 0.0;
    float3 color = 0.5 * group(d, e, i, j, karis)
        + 0.125 * (group(a, b, f, g, karis) + group(b, c, g, h, karis) + group(f, g, l, m, karis) + group(g, h, m, n, karis));
    return float4(color, 1.0);
}
// Up level k: down level k, read at its own texel centre, plus the 3x3 tent of the next smaller
// up level. Written once, with no blend.
fragment float4 bloomUp(BloomOut in [[stage_in]],
                        texture2d<float> level [[texture(0)]],
                        sampler level_sampler [[sampler(0)]],
                        texture2d<float> smaller [[texture(1)]],
                        constant BloomConstants &k [[buffer(8)]]) {
    float2 t = k.parameters.x / float2(smaller.get_width(), smaller.get_height());
    float3 color = level.sample(level_sampler, in.uv).rgb;
    for (int y = -1; y <= 1; y++) {
        for (int x = -1; x <= 1; x++) {
            float w = (x == 0 ? 2.0 : 1.0) * (y == 0 ? 2.0 : 1.0) / 16.0;
            color += w * smaller.sample(level_sampler, in.uv + t * float2(x, y)).rgb;
        }
    }
    return float4(color, 1.0);
}
