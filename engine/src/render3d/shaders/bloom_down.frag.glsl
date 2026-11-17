#version 450
// bloom.metal's bloomDown, line for line (tone.md §6).
layout(location = 0) in vec2 in_uv;
layout(location = 0) out vec4 out_color;
layout(set = 0, binding = 0) uniform texture2D source;
layout(set = 0, binding = 1) uniform sampler source_sampler;
// renderer.zig's BloomConstants.
layout(push_constant, std430) uniform BloomConstants {
    layout(offset = 0) vec4 parameters;
} k;
float luma(vec3 c) { return dot(c, vec3(0.2126729, 0.7151522, 0.0721750)); }
vec3 group(vec3 a, vec3 b, vec3 c, vec3 d, bool karis) {
    vec4 w = karis ? 1.0 / (1.0 + vec4(luma(a), luma(b), luma(c), luma(d))) : vec4(1.0);
    return (a * w.x + b * w.y + c * w.z + d * w.w) / (w.x + w.y + w.z + w.w);
}
vec3 tap(vec2 uv) { return texture(sampler2D(source, source_sampler), uv).rgb; }
void main() {
    vec2 t = 1.0 / vec2(textureSize(sampler2D(source, source_sampler), 0));
    vec2 uv = in_uv;
    vec3 a = tap(uv + t * vec2(-2, -2));
    vec3 b = tap(uv + t * vec2(0, -2));
    vec3 c = tap(uv + t * vec2(2, -2));
    vec3 d = tap(uv + t * vec2(-1, -1));
    vec3 e = tap(uv + t * vec2(1, -1));
    vec3 f = tap(uv + t * vec2(-2, 0));
    vec3 g = tap(uv);
    vec3 h = tap(uv + t * vec2(2, 0));
    vec3 i = tap(uv + t * vec2(-1, 1));
    vec3 j = tap(uv + t * vec2(1, 1));
    vec3 l = tap(uv + t * vec2(-2, 2));
    vec3 m = tap(uv + t * vec2(0, 2));
    vec3 n = tap(uv + t * vec2(2, 2));
    bool karis = k.parameters.y != 0.0;
    vec3 color = 0.5 * group(d, e, i, j, karis)
        + 0.125 * (group(a, b, f, g, karis) + group(b, c, g, h, karis) + group(f, g, l, m, karis) + group(g, h, m, n, karis));
    out_color = vec4(color, 1.0);
}
