#version 450

// The glyph_sdf pipeline's fragment stage (`docs/design/game-ui.md` §11.2, ADR-0098). Its vertex
// stage is the sprite's. A texel is a distance, 128/255 on the edge, turned into coverage over
// one screen pixel (see glyph_sdf.metal).

layout(location = 0) in vec2 in_uv;
layout(location = 1) in vec4 in_color;
layout(location = 0) out vec4 out_color;

layout(set = 0, binding = 0) uniform texture2DArray pages;
layout(set = 0, binding = 1) uniform sampler page_sampler;

void main() {
    float layer = floor(in_uv.x);
    vec2 uv = vec2(in_uv.x - layer, in_uv.y);
    float distance = texture(sampler2DArray(pages, page_sampler), vec3(uv, layer)).r;
    vec2 texels = fwidth(uv * vec2(textureSize(sampler2DArray(pages, page_sampler), 0).xy));
    float half_width = max(0.25 * (texels.x + texels.y) * (16.0 / 255.0), 1.0 / 1024.0);
    const float edge = 128.0 / 255.0;
    float coverage = smoothstep(edge - half_width, edge + half_width, distance);
    out_color = in_color * coverage;
}
