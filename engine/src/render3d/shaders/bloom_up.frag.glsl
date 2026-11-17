#version 450
// bloom.metal's bloomUp, line for line (tone.md §6).
layout(location = 0) in vec2 in_uv;
layout(location = 0) out vec4 out_color;
layout(set = 0, binding = 0) uniform texture2D level;
layout(set = 0, binding = 1) uniform sampler level_sampler;
layout(set = 0, binding = 2) uniform texture2D smaller;
// renderer.zig's BloomConstants.
layout(push_constant, std430) uniform BloomConstants {
    layout(offset = 0) vec4 parameters;
} k;
void main() {
    vec2 t = k.parameters.x / vec2(textureSize(sampler2D(smaller, level_sampler), 0));
    vec3 color = texture(sampler2D(level, level_sampler), in_uv).rgb;
    for (int y = -1; y <= 1; y++) {
        for (int x = -1; x <= 1; x++) {
            float w = (x == 0 ? 2.0 : 1.0) * (y == 0 ? 2.0 : 1.0) / 16.0;
            color += w * texture(sampler2D(smaller, level_sampler), in_uv + t * vec2(x, y)).rgb;
        }
    }
    out_color = vec4(color, 1.0);
}
