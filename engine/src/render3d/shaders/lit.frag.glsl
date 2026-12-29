#version 450
#extension GL_ARB_enhanced_layouts : require
layout(location=0) in vec2 uv;
layout(location=1) in vec4 color;
layout(location=2) in vec3 world_position;
layout(location=3) in vec3 world_normal;
layout(location=4) in vec4 world_tangent;
layout(location=0) out vec4 out_color;
struct PackedLight { vec4 position_kind; vec4 direction_range; vec4 color_intensity; vec4 cone_shadow; };
layout(set=0,binding=0,std140) uniform Frame {
    layout(offset=0) mat4 view_projection;
    layout(offset=64) vec4 camera_exposure;
    layout(offset=80) vec4 ambient;
    layout(offset=96) uvec4 counts;
    layout(offset=112) vec4 camera_forward;
    layout(offset=128) vec4 shadow_splits;
    layout(offset=144) vec4 shadow_parameters;
    layout(offset=160) vec4 shadow_tiles[32];
    layout(offset=672) vec4 shadow_tile_parameters[32];
    layout(offset=1184) mat4 shadow_matrices[32];
    layout(offset=3232) PackedLight lights[16];
    layout(offset=4256) vec4 environment_sh[9];
    layout(offset=4400) vec4 environment;
} frame;
layout(set=0,binding=1) uniform texture2D shadow_image;
layout(set=0,binding=2) uniform samplerShadow shadow_sampler;
layout(set=0,binding=3) uniform texture2D tint_image;
layout(set=0,binding=4) uniform sampler tint_sampler;
// The environment's specular cube and its trilinear sampler (environment.md §8).
layout(set=0,binding=5) uniform textureCube environment_image;
layout(set=0,binding=6) uniform sampler environment_sampler;
layout(set=2,binding=0,std140) uniform Material {
    layout(offset=0) vec4 base_color;
    layout(offset=16) float alpha_cutoff;
layout(offset=32) vec4 surface;
    layout(offset=48) vec4 emissive_strength;
} material;
layout(set=2,binding=1) uniform texture2D base_image;
layout(set=2,binding=2) uniform sampler base_sampler;
layout(set=2,binding=3) uniform texture2D mr_image;
layout(set=2,binding=4) uniform sampler mr_sampler;
layout(set=2,binding=5) uniform texture2D normal_image;
layout(set=2,binding=6) uniform sampler normal_sampler;
layout(set=2,binding=7) uniform texture2D ao_image;
layout(set=2,binding=8) uniform sampler ao_sampler;
layout(set=2,binding=9) uniform texture2D emissive_image;
layout(set=2,binding=10) uniform sampler emissive_sampler;
const float PI = 3.141592653589793;
vec3 safe_normalize(vec3 value, vec3 fallback) {
    float scale = max(abs(value.x), max(abs(value.y), abs(value.z)));
    if (scale == 0) return fallback;
    return normalize(value / scale);
}
// glTF 2.0 Appendix B: dielectric diffuse retains its own .04 Fresnel,
// rather than using the mixed metallic F0 to attenuate diffuse a second time.
vec3 brdf(vec3 base, float metal, float rough, vec3 n, vec3 v, vec3 l) {
    float nv = max(dot(n,v),0), nl = max(dot(n,l),0);
    if (nv <= 0 || nl <= 0) return vec3(0);
    vec3 h = safe_normalize(v+l,n);
    float nh=max(dot(n,h),0), vh=max(dot(v,h),0);
    float a=rough*rough, a2=a*a;
    float d=(nh*nh*(a2-1)+1);
    float distribution=a2/(PI*d*d);
    float visibility=.5/max(nl*sqrt(nv*nv*(1-a2)+a2)+nv*sqrt(nl*nl*(1-a2)+a2),1e-7);
    float f=pow(1-vh,5);
    vec3 f0=mix(vec3(.04),base,metal);
    vec3 fresnel=f0+(1-f0)*f;
    return ((1-(.04+.96*f))*base*(1-metal)/PI + distribution*visibility*fresnel)*nl;
}
// Analytic split-sum DFG fit, Karis (2014), Physically Based Shading on Mobile.
// Permission: THIRD_PARTY_LICENSES/epic-ambient-dfg.md.
vec2 ambient_dfg(float rough, float nv) {
    vec4 r=rough*vec4(-1,-.0275,-.572,.022)+vec4(1,.0425,1.04,-.04);
    float a=min(r.x*r.x,exp2(-9.28*nv))*r.x+r.y;
    return vec2(-1.04,1.04)*a+r.zw;
}
// Nine pre-convolved coefficients, rgb, already times the intensity: asset.environment.evaluate.
vec3 environmentHarmonics(vec3 n) {
    vec3 r=frame.environment_sh[0].rgb*0.282095;
    r+=frame.environment_sh[1].rgb*(0.488603*n.y);
    r+=frame.environment_sh[2].rgb*(0.488603*n.z);
    r+=frame.environment_sh[3].rgb*(0.488603*n.x);
    r+=frame.environment_sh[4].rgb*(1.092548*n.x*n.y);
    r+=frame.environment_sh[5].rgb*(1.092548*n.y*n.z);
    r+=frame.environment_sh[6].rgb*(0.315392*(3*n.z*n.z-1));
    r+=frame.environment_sh[7].rgb*(1.092548*n.x*n.z);
    r+=frame.environment_sh[8].rgb*(0.546274*(n.x*n.x-n.y*n.y));
    return r;
}
const vec3 TINTS[4]=vec3[4](vec3(1,.25,.25),vec3(.25,1,.25),vec3(.25,.25,1),vec3(1,1,.25));
// One tile's 3x3 comparison filter (shadows-cascaded.md §5, shadows-local.md §6), each tap
// clamped two texels inside its tile so none reads a neighbour's depth; w is -1 when the point
// leaves the tile. A perspective tile divides by w, and its normal offset grows with `axial`,
// the receiver's depth along the light's axis; a cascade's is in metres, `axial` 1.
// rgb is the light's transmittance (shadows-local.md §9): each tap whose receiver lies beyond
// the translucent depth by more than the tile's relative bias takes the atlas's colour, any
// other white, and only in a frame that drew translucent casters (counts.w).
// A sized light's tile has a penumbra scale, p.z (shadows-local.md §10): sixteen point reads
// on DISC find the blockers within the light's size projected through the receiver, their
// mean depth gives the penumbra's half width, from 1.5 texels to ambient.w, and sixteen
// comparison taps on DISC at that width filter it. With no blocker the point is lit. A zero
// scale is M39's 3x3 filter exactly. lighting.penumbra_disc holds the same points.
const vec2 DISC[16]=vec2[16](
    vec2(0.176777,0.000000),vec2(-0.225772,0.206826),vec2(0.034558,-0.393771),vec2(0.284571,0.371173),
    vec2(-0.522223,-0.092374),vec2(0.494695,-0.314685),vec2(-0.165466,0.615525),vec2(-0.315561,-0.607594),
    vec2(0.684642,0.250030),vec2(-0.712256,0.294009),vec2(0.343354,-0.733729),vec2(0.253730,0.808932),
    vec2(-0.764746,-0.443186),vec2(0.897134,-0.197232),vec2(-0.547507,0.778772),vec2(-0.126487,-0.976090));
vec4 tileShadow(uint t, vec3 normal, float axial) {
    vec4 p=frame.shadow_tile_parameters[t];
    vec4 h=frame.shadow_matrices[t]*vec4(world_position+normal*p.x*axial,1);
    if (p.y != 0) { if (h.w <= 0) return vec4(1,1,1,-1); h.xyz/=h.w; }
    vec3 q=h.xyz;
    vec4 tile=frame.shadow_tiles[t];
    if (any(lessThan(q.xy,tile.xy)) || any(greaterThan(q.xy,tile.zw)) || q.z < 0 || q.z > 1) return vec4(1,1,1,-1);
    vec2 lo=tile.xy+frame.shadow_parameters.zw, hi=tile.zw-frame.shadow_parameters.zw;
    bool tinted=(frame.counts.w & 1u) != 0;
    float visibility=0;
    vec3 transmit=vec3(0);
    if (p.z != 0) {
        float limit=frame.ambient.w;
        float search=clamp((1-q.z)*p.z,1.5,limit);
        float sum=0;
        int found=0;
        for (int i=0;i<16;i++) {
            float d=texture(sampler2D(shadow_image,tint_sampler),clamp(q.xy+DISC[i]*search*frame.shadow_parameters.xy,lo,hi)).r;
            if (d > q.z) { sum+=d; found++; }
        }
        if (found == 0 && !tinted) return vec4(1);
        float width=found > 0 ? clamp((sum/float(found)-q.z)*p.z,1.5,limit) : 1.5;
        for (int i=0;i<16;i++) {
            vec2 c=clamp(q.xy+DISC[i]*width*frame.shadow_parameters.xy,lo,hi);
            visibility+=found > 0 ? texture(sampler2DShadow(shadow_image,shadow_sampler),vec3(c,q.z)) : 1.0;
            if (tinted) {
                vec4 f=texture(sampler2D(tint_image,tint_sampler),c);
                transmit+=q.z < f.a*(1-p.w) ? f.rgb : vec3(1);
            }
        }
        return vec4(tinted ? transmit/16 : vec3(1),visibility/16);
    }
    for (int y=-1;y<=1;y++) for (int x=-1;x<=1;x++) {
        vec2 c=clamp(q.xy+vec2(x,y)*frame.shadow_parameters.xy,lo,hi);
        visibility+=texture(sampler2DShadow(shadow_image,shadow_sampler),vec3(c,q.z));
        if (tinted) {
            vec4 f=texture(sampler2D(tint_image,tint_sampler),c);
            transmit+=q.z < f.a*(1-p.w) ? f.rgb : vec3(1);
        }
    }
    return vec4(tinted ? transmit/9 : vec3(1),visibility/9);
}
void main() {
    vec4 base=texture(sampler2D(base_image,base_sampler),uv)*material.base_color*color;
#ifdef MASK
    if (base.a < material.alpha_cutoff) discard;
#endif
    vec4 mr=texture(sampler2D(mr_image,mr_sampler),uv);
    float metal=clamp(material.surface.x*mr.b,0,1);
    float rough=clamp(material.surface.y*mr.g,.045,1);
    vec3 n=safe_normalize(world_normal,vec3(0,0,1));
    vec3 geometric_normal=gl_FrontFacing ? n : -n;
#ifdef NORMAL_MAP
    vec3 t=safe_normalize(world_tangent.xyz-n*dot(n,world_tangent.xyz),vec3(1,0,0));
    vec3 b=cross(n,t)*world_tangent.w;
    vec3 sampled=texture(sampler2D(normal_image,normal_sampler),uv).xyz*2-1;
    sampled.xy*=material.surface.z;
    n=safe_normalize(t*sampled.x+b*sampled.y+n*sampled.z,n);
#endif
    if (!gl_FrontFacing) n=-n;
    vec3 v=safe_normalize(frame.camera_exposure.xyz-world_position,n);
    vec3 result=vec3(0);
    // The cascade by view depth, and the weight of the next across the band at its end
    // (lighting.chooseCascade); counts.y past the last split, unshadowed.
    uint cascade=frame.counts.y;
    float next_weight=0;
    float view_depth=dot(world_position-frame.camera_exposure.xyz,frame.camera_forward.xyz);
    float start=0;
    for (uint c=0;c<frame.counts.y;c++) {
        float end=frame.shadow_splits[c];
        if (view_depth <= end) {
            float band=frame.camera_forward.w*(end-start);
            cascade=c;
            next_weight=band > 0 ? clamp((view_depth-(end-band))/band,0,1) : 0;
            break;
        }
        start=end;
    }
    for (uint i=0;i<frame.counts.x;i++) {
        PackedLight light=frame.lights[i];
        vec3 l=-light.direction_range.xyz;
        float falloff=1;
        if (light.position_kind.w != 0) {
            vec3 delta=light.position_kind.xyz-world_position;
            float distance=length(delta);
            l=safe_normalize(delta,n);
            float range=light.direction_range.w;
            float ratio=range>0 ? distance/range : 0;
            falloff=max(1-pow(ratio,4),0)/max(distance*distance,1e-6);
            if (light.position_kind.w == 2) {
                float cone=clamp((dot(-l,light.direction_range.xyz)-light.cone_shadow.y)/(light.cone_shadow.x-light.cone_shadow.y),0,1);
                falloff*=cone*cone;
            }
        }
        // A light out of range, outside its cone or behind the surface adds exactly nothing (brdf's
        // own test), so its shadow, which costs more than the rest of it, is not read.
        if (falloff <= 0 || dot(n,l) <= 0 || dot(n,v) <= 0) continue;
        // A light's tiles start at cone_shadow.z - 1, cone_shadow.w of them (shadows-local.md §8).
        uint first=uint(light.cone_shadow.z)-1;
        vec3 tint=vec3(1);
        if (light.cone_shadow.z != 0 && light.position_kind.w == 0 && cascade < frame.counts.y) {
            vec4 shadow=tileShadow(first+cascade,geometric_normal,1);
            if (shadow.w < 0) shadow=vec4(1);
            if (next_weight > 0) {
                vec4 next=cascade+1 < frame.counts.y ? tileShadow(first+cascade+1,geometric_normal,1) : vec4(1);
                if (next.w >= 0) shadow=mix(shadow,next,next_weight);
            }
            falloff*=shadow.w;
            tint=shadow.rgb;
        } else if (light.cone_shadow.z != 0 && light.position_kind.w != 0) {
            // One tile for a spot to pi/3, its offset scaled by depth along its axis; six faces
            // otherwise, the face the offset light-to-receiver vector's largest component names,
            // ties in face order, as lighting.chooseFace (shadows-local.md §7).
            vec3 from=world_position-light.position_kind.xyz;
            uint t=first;
            float axial;
            if (light.cone_shadow.w == 1) axial=max(dot(from,light.direction_range.xyz),0);
            else {
                vec3 a=abs(from);
                axial=max(a.x,max(a.y,a.z));
                vec3 o=from+geometric_normal*frame.shadow_tile_parameters[first].x*axial;
                vec3 b=abs(o);
                t+=(b.x>=b.y && b.x>=b.z) ? (o.x>=0 ? 0u : 1u) : (b.y>=b.z) ? (o.y>=0 ? 2u : 3u) : (o.z>=0 ? 4u : 5u);
            }
            vec4 shadow=tileShadow(t,geometric_normal,axial);
            if (shadow.w >= 0) { falloff*=shadow.w; tint=shadow.rgb; }
        }
        result+=brdf(base.rgb,metal,rough,n,v,l)*light.color_intensity.rgb*light.color_intensity.w*falloff*tint;
    }
    float ao=1+material.surface.w*(texture(sampler2D(ao_image,ao_sampler),uv).r-1);
    vec2 ab=ambient_dfg(rough,max(dot(n,v),0));
    vec3 f0=mix(vec3(.04),base.rgb,metal);
    vec3 spec=max(f0*ab.x+ab.y,vec3(0));
    float dielectric=.04*ab.x+ab.y;
    result+=frame.ambient.rgb*((1-dielectric)*base.rgb*(1-metal)+spec)*ao;
    // The environment (environment.md §8), as lit.metal reads it.
    if ((frame.counts.w & 2u) != 0) {
        float c=frame.environment.z, s=frame.environment.w;
        vec3 r=2*dot(n,v)*n-v;
        vec3 irradiance=environmentHarmonics(vec3(c*n.x-s*n.z,n.y,s*n.x+c*n.z));
        vec3 radiance=textureLod(samplerCube(environment_image,environment_sampler),vec3(c*r.x-s*r.z,r.y,s*r.x+c*r.z),rough*frame.environment.x).rgb*frame.environment.y;
        result+=(irradiance*(1-dielectric)*base.rgb*(1-metal)+radiance*spec)*ao;
    }
    result+=material.emissive_strength.rgb*texture(sampler2D(emissive_image,emissive_sampler),uv).rgb*material.emissive_strength.w;
    if (frame.counts.z != 0 && cascade < frame.counts.y)
        result*=mix(TINTS[cascade],cascade+1 < frame.counts.y ? TINTS[cascade+1] : vec3(1),next_weight);
    out_color=vec4(result*frame.camera_exposure.w*base.a,base.a);
}
