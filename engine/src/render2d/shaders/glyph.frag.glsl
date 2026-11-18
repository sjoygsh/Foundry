#version 450

// The glyph pipeline's fragment stage (`docs/design/text.md` §7). Its vertex stage is the
// sprite's, unchanged. The page travels as the whole-number part of `u` (see glyph.metal).

layout(location = 0) in vec2 in_uv;
layout(location = 1) in vec4 in_color;
layout(location = 0) out vec4 out_color;

layout(set = 0, binding = 0) uniform texture2DArray pages;
layout(set = 0, binding = 1) uniform sampler page_sampler;

void main() {
    float layer = floor(in_uv.x);
    vec2 uv = vec2(in_uv.x - layer, in_uv.y);
    float coverage = texture(sampler2DArray(pages, page_sampler), vec3(uv, layer)).r;
    out_color = in_color * coverage;
}
