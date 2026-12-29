// The HDR -> surface pass: M22's Khronos PBR Neutral (light.md §7.4), and M42's bloom mix, AgX,
// grade and display table (tone.md §3, §4, §6, §7), each held to render3d/tone.zig by readbacks.
// With every constant zero it is M22's pass exactly.
#include <metal_stdlib>
using namespace metal;
struct ToneOut { float4 position [[position]]; float2 uv; };
// renderer.zig's ToneConstants.
// bloom: x the strength, y one over the chain's level count.
struct ToneConstants { float4 white_balance[3]; float4 slope; float4 offset; float4 power; uint4 mode; float4 bloom; };
static_assert(sizeof(ToneConstants) == 128, "ToneConstants matches renderer.zig");
vertex ToneOut toneVertex(uint id [[vertex_id]]) {
    float2 xy = float2(float((id << 1) & 2), float(id & 2));
    ToneOut out;
    out.position = float4(xy * 2.0 - 1.0, 0, 1);
    out.uv = float2(xy.x, 1.0 - xy.y);
    return out;
}
static float3 neutral(float3 color) {
    float minimum = min(color.r, min(color.g, color.b));
    color -= minimum < 0.08 ? minimum - 6.25 * minimum * minimum : 0.04;
    float peak = max(color.r, max(color.g, color.b));
    if (peak < 0.76) return color;
    float compressed = 1.0 - 0.24 * 0.24 / (peak - 0.52);
    float blend = 1.0 - 1.0 / (0.15 * (peak - compressed) + 1.0);
    return mix(color * (compressed / peak), float3(compressed), blend);
}
static float positivePow(float x, float e) { return x <= 0.0 ? 0.0 : exp2(e * log2(x)); }
// tone.zig's agxSigmoid: the hyperbolic form either side of the pivot, scaled to (0,0) and (1,1).
constant float agx_pivot_x = 10.0 / 16.5;
constant float agx_pivot_y = 0.498;
constant float agx_slope = 2.0;
static float agxSigmoid(float x) {
    x = clamp(x, 0.0, 1.0);
    bool above = x >= agx_pivot_x;
    float d = above ? 1.0 - agx_pivot_x : agx_pivot_x;
    float r = above ? 1.0 - agx_pivot_y : agx_pivot_y;
    float p = above ? 3.0 : 2.9;
    float sd = agx_slope * d;
    float a = sd / positivePow(positivePow(sd / r, p) - 1.0, 1.0 / p);
    float t = agx_slope * abs(x - agx_pivot_x) / a;
    float h = t / positivePow(1.0 + positivePow(t, p), 1.0 / p);
    return above ? agx_pivot_y + a * h : agx_pivot_y - a * h;
}
static float3 agx(float3 color) {
    color = max(color, 0.0);
    float3 inset = float3(
        dot(float3(0.842479062253094, 0.0784335999999992, 0.0792237451477643), color),
        dot(float3(0.0423282422610123, 0.878468636469772, 0.0791661274605434), color),
        dot(float3(0.0423756549057051, 0.0784336, 0.879142973793104), color));
    float3 encoded;
    for (int i = 0; i < 3; i++) {
        float stops = inset[i] <= 0.0 ? -12.47393 : log2(inset[i]);
        encoded[i] = agxSigmoid((clamp(stops, -12.47393, 4.026069) + 12.47393) / (4.026069 + 12.47393));
    }
    float3 out = float3(
        dot(float3(1.19687900512017, -0.0980208811401368, -0.0990297440797205), encoded),
        dot(float3(-0.0528968517574562, 1.15190312990417, -0.0989611768448433), encoded),
        dot(float3(-0.0529716355144438, -0.0980434501171241, 1.15107367264116), encoded));
    return float3(positivePow(min(out.r, 1.0), 2.2), positivePow(min(out.g, 1.0), 2.2), positivePow(min(out.b, 1.0), 2.2));
}
// tone.zig's applyGrade.
static float3 grade(float3 c, constant ToneConstants &tone) {
    c = float3(dot(tone.white_balance[0].xyz, c), dot(tone.white_balance[1].xyz, c), dot(tone.white_balance[2].xyz, c));
    float contrast = tone.white_balance[0].w;
    for (int i = 0; i < 3; i++) c[i] = 0.18 * positivePow(max(c[i], 0.0) / 0.18, contrast);
    float y = dot(float3(0.2126729, 0.7151522, 0.0721750), c);
    c = y + (c - y) * tone.white_balance[1].w;
    for (int i = 0; i < 3; i++) c[i] = positivePow(max(c[i] * tone.slope[i] + tone.offset[i], 0.0), tone.power[i]);
    return c;
}
static float srgbEncode(float v) {
    v = clamp(v, 0.0, 1.0);
    return v <= 0.0031308 ? v * 12.92 : 1.055 * positivePow(v, 1.0 / 2.4) - 0.055;
}
static float srgbDecode(float v) {
    v = clamp(v, 0.0, 1.0);
    return v <= 0.04045 ? v / 12.92 : positivePow((v + 0.055) / 1.055, 2.4);
}
// tone.zig's lutStrip: two bilinear reads in the nearest blue slices, at texel centres.
static float3 applyLut(float3 linear, texture2d<float> lut, sampler lut_sampler, uint size) {
    float3 c = float3(srgbEncode(linear.r), srgbEncode(linear.g), srgbEncode(linear.b));
    float n = float(size);
    float top = n - 1.0;
    float b = c.b * top;
    float slice = min(floor(b), top);
    float next = min(slice + 1.0, top);
    float x = c.r * top + 0.5;
    float v = (c.g * top + 0.5) / n;
    float3 lower = lut.sample(lut_sampler, float2((x + slice * n) / (n * n), v)).rgb;
    float3 upper = lut.sample(lut_sampler, float2((x + next * n) / (n * n), v)).rgb;
    float3 looked = mix(lower, upper, b - slice);
    return float3(srgbDecode(looked.r), srgbDecode(looked.g), srgbDecode(looked.b));
}
// A picture's pixel (capture.zig's Plan): the mean of taps by taps linear reads, spread evenly over
// the texels under it.
static float4 averaged(texture2d<float> source, sampler linear_sampler, float2 uv, float2 span, uint taps) {
    float4 sum = 0.0;
    for (uint y = 0; y < taps; y++)
        for (uint x = 0; x < taps; x++)
            sum += source.sample(linear_sampler, uv + ((float2(x, y) + 0.5) / float(taps) - 0.5) * span, level(0.0));
    return sum / float(taps * taps);
}
fragment float4 toneFragment(ToneOut in [[stage_in]],
                             texture2d<float> hdr [[texture(0)]],
                             sampler hdr_sampler [[sampler(0)]],
                             texture2d<float> lut [[texture(1)]],
                             sampler lut_sampler [[sampler(1)]],
                             texture2d<float> bloom [[texture(2)]],
                             sampler bloom_sampler [[sampler(2)]],
                             constant ToneConstants &tone [[buffer(8)]]) {
    uint taps = tone.mode.w;
    float2 span = float2(dfdx(in.uv.x), dfdy(in.uv.y));
    float4 value = taps == 0 ? hdr.sample(hdr_sampler, in.uv) : averaged(hdr, hdr_sampler, in.uv, span, taps);
    float3 color = value.rgb;
    // tone.zig's bloomMix: the chain's level 1, divided by its level count, moved in.
    if (tone.bloom.x > 0.0) {
        float3 glow = taps == 0 ? bloom.sample(bloom_sampler, in.uv).rgb : averaged(bloom, bloom_sampler, in.uv, span, taps).rgb;
        color = mix(color, glow * tone.bloom.y, tone.bloom.x);
    }
    if (tone.mode.y != 0) color = grade(color, tone);
    color = tone.mode.x == 1 ? agx(color) : neutral(color);
    if (tone.mode.z != 0) color = applyLut(color, lut, lut_sampler, tone.mode.z);
    return float4(color, value.a);
}
