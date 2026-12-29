#version 450
// tone.metal's fragment, line for line (tone.md §3, §4, §6, §7).
layout(location = 0) in vec2 in_uv;
layout(location = 0) out vec4 out_color;
layout(set = 0, binding = 0) uniform texture2D hdr;
layout(set = 0, binding = 1) uniform sampler hdr_sampler;
layout(set = 1, binding = 0) uniform texture2D lut;
layout(set = 1, binding = 1) uniform sampler lut_sampler;
layout(set = 2, binding = 0) uniform texture2D bloom;
layout(set = 2, binding = 1) uniform sampler bloom_sampler;
// renderer.zig's ToneConstants.
layout(push_constant, std430) uniform ToneConstants {
    layout(offset = 0) vec4 white_balance[3];
    layout(offset = 48) vec4 slope;
    layout(offset = 64) vec4 offset_;
    layout(offset = 80) vec4 power;
    layout(offset = 96) uvec4 mode;
    layout(offset = 112) vec4 bloom;
} tone;
vec3 neutral(vec3 color) {
    float minimum = min(color.r, min(color.g, color.b));
    color -= minimum < 0.08 ? minimum - 6.25 * minimum * minimum : 0.04;
    float peak = max(color.r, max(color.g, color.b));
    if (peak < 0.76) return color;
    float compressed = 1.0 - 0.24 * 0.24 / (peak - 0.52);
    float blend = 1.0 - 1.0 / (0.15 * (peak - compressed) + 1.0);
    return mix(color * (compressed / peak), vec3(compressed), blend);
}
float positivePow(float x, float e) { return x <= 0.0 ? 0.0 : exp2(e * log2(x)); }
const float agx_pivot_x = 10.0 / 16.5;
const float agx_pivot_y = 0.498;
const float agx_slope = 2.0;
float agxSigmoid(float x) {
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
vec3 agx(vec3 color) {
    color = max(color, 0.0);
    vec3 inset = vec3(
        dot(vec3(0.842479062253094, 0.0784335999999992, 0.0792237451477643), color),
        dot(vec3(0.0423282422610123, 0.878468636469772, 0.0791661274605434), color),
        dot(vec3(0.0423756549057051, 0.0784336, 0.879142973793104), color));
    vec3 encoded;
    for (int i = 0; i < 3; i++) {
        float stops = inset[i] <= 0.0 ? -12.47393 : log2(inset[i]);
        encoded[i] = agxSigmoid((clamp(stops, -12.47393, 4.026069) + 12.47393) / (4.026069 + 12.47393));
    }
    vec3 o = vec3(
        dot(vec3(1.19687900512017, -0.0980208811401368, -0.0990297440797205), encoded),
        dot(vec3(-0.0528968517574562, 1.15190312990417, -0.0989611768448433), encoded),
        dot(vec3(-0.0529716355144438, -0.0980434501171241, 1.15107367264116), encoded));
    return vec3(positivePow(min(o.r, 1.0), 2.2), positivePow(min(o.g, 1.0), 2.2), positivePow(min(o.b, 1.0), 2.2));
}
vec3 grade(vec3 c) {
    c = vec3(dot(tone.white_balance[0].xyz, c), dot(tone.white_balance[1].xyz, c), dot(tone.white_balance[2].xyz, c));
    float contrast = tone.white_balance[0].w;
    for (int i = 0; i < 3; i++) c[i] = 0.18 * positivePow(max(c[i], 0.0) / 0.18, contrast);
    float y = dot(vec3(0.2126729, 0.7151522, 0.0721750), c);
    c = y + (c - y) * tone.white_balance[1].w;
    for (int i = 0; i < 3; i++) c[i] = positivePow(max(c[i] * tone.slope[i] + tone.offset_[i], 0.0), tone.power[i]);
    return c;
}
float srgbEncode(float v) {
    v = clamp(v, 0.0, 1.0);
    return v <= 0.0031308 ? v * 12.92 : 1.055 * positivePow(v, 1.0 / 2.4) - 0.055;
}
float srgbDecode(float v) {
    v = clamp(v, 0.0, 1.0);
    return v <= 0.04045 ? v / 12.92 : positivePow((v + 0.055) / 1.055, 2.4);
}
vec3 applyLut(vec3 linear, uint size) {
    vec3 c = vec3(srgbEncode(linear.r), srgbEncode(linear.g), srgbEncode(linear.b));
    float n = float(size);
    float top = n - 1.0;
    float b = c.b * top;
    float slice = min(floor(b), top);
    float next = min(slice + 1.0, top);
    float x = c.r * top + 0.5;
    float v = (c.g * top + 0.5) / n;
    vec3 lower = texture(sampler2D(lut, lut_sampler), vec2((x + slice * n) / (n * n), v)).rgb;
    vec3 upper = texture(sampler2D(lut, lut_sampler), vec2((x + next * n) / (n * n), v)).rgb;
    vec3 looked = mix(lower, upper, b - slice);
    return vec3(srgbDecode(looked.r), srgbDecode(looked.g), srgbDecode(looked.b));
}
vec4 averaged(texture2D source, sampler linear_sampler, vec2 uv, vec2 span, uint taps) {
    vec4 sum = vec4(0.0);
    for (uint y = 0u; y < taps; y++)
        for (uint x = 0u; x < taps; x++)
            sum += textureLod(sampler2D(source, linear_sampler), uv + ((vec2(x, y) + 0.5) / float(taps) - 0.5) * span, 0.0);
    return sum / float(taps * taps);
}
void main() {
    uint taps = tone.mode.w;
    vec2 span = vec2(dFdx(in_uv.x), dFdy(in_uv.y));
    vec4 value = taps == 0u ? texture(sampler2D(hdr, hdr_sampler), in_uv) : averaged(hdr, hdr_sampler, in_uv, span, taps);
    vec3 color = value.rgb;
    if (tone.bloom.x > 0.0) {
        vec3 glow = taps == 0u ? texture(sampler2D(bloom, bloom_sampler), in_uv).rgb : averaged(bloom, bloom_sampler, in_uv, span, taps).rgb;
        color = mix(color, glow * tone.bloom.y, tone.bloom.x);
    }
    if (tone.mode.y != 0u) color = grade(color);
    color = tone.mode.x == 1u ? agx(color) : neutral(color);
    if (tone.mode.z != 0u) color = applyLut(color, tone.mode.z);
    out_color = vec4(color, value.a);
}
