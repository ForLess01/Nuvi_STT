/// The ferrofluid shader, embedded as source and compiled at runtime.
///
/// It only draws: all motion comes from `FerrofluidCrown`. The pool, its peaks and
/// the drops are one distance field in 3D, blended the way surface tension joins
/// them and lit as glossy oil.
let FerrofluidShaderSource = """
#include <metal_stdlib>
using namespace metal;

struct VOut {
    float4 position [[position]];
    float2 uv;
};

vertex VOut nuvi_vertex(uint vid [[vertex_id]]) {
    float2 p[6] = { float2(-1,-1), float2(1,-1), float2(-1,1),
                    float2(-1, 1), float2(1,-1), float2( 1,1) };
    VOut o;
    o.position = float4(p[vid], 0.0, 1.0);
    o.uv = p[vid];
    return o;
}

// Scalars only (not float3) keep the Swift and Metal layouts identical.
struct Uniforms {
    float2 resolution;
    float poolRadius;
    float peakCount;
    float dropCount;
    float sharpness;
    float blend;
    float tipRadius;
    float tilt;
    float fluidR;
    float fluidG;
    float fluidB;
    float bgR;
    float bgG;
    float bgB;
};

// base: xyz on the pool, w its radius. tip: xyz, w unused.
struct Peak { float4 base; float4 tip; };

// A smooth union of every body: exp(-distance / blend) adds up without creases, so
// the oil has no facets, and the order of the bodies does not matter.
static inline float liquidDistance(float3 p, constant Uniforms& u,
                                   constant Peak* peaks, constant float4* drops) {
    float3 squash = float3(1.0, 1.0, 1.0 / 0.62);
    float3 q = p * squash;
    float scaled = length(q);
    float pool = scaled * (scaled - u.poolRadius) / max(length(q * squash), 0.001);
    // Far away the sum underflows; everything is well inside the unit chamber.
    float inverse = 1.0 / u.blend;
    float sum = exp(-clamp(pool * inverse, -60.0, 60.0));

    int count = int(u.peakCount);
    for (int i = 0; i < count; i++) {
        float3 a = peaks[i].base.xyz;
        float3 axis = peaks[i].tip.xyz - a;
        float t = clamp(dot(p - a, axis) / max(dot(axis, axis), 1e-5), 0.0, 1.0);
        // Surface tension keeps the flanks hollow and the very tip round.
        float width = peaks[i].base.w * pow(1.0 - t, u.sharpness) + u.tipRadius;
        sum += exp(-clamp((length(p - a - axis * t) - width) * inverse, -60.0, 60.0));
    }
    int dropCount = int(u.dropCount);
    for (int i = 0; i < dropCount; i++) {
        sum += exp(-clamp((length(p - drops[i].xyz) - drops[i].w) * inverse, -60.0, 60.0));
    }
    return -u.blend * log(sum);
}

// The room the oil reflects: a softbox above, a side strip and the bright chamber.
// Most of it is dark, which is what makes the oil look black and wet.
static inline float3 room(float3 r, float3 background) {
    float above = dot(r, normalize(float3(-0.35, 0.62, 0.70)));
    float box = smoothstep(0.85, 0.96, above) + 0.10 * smoothstep(0.10, 0.80, above);
    float strip = smoothstep(0.90, 0.98, dot(r, normalize(float3(0.86, 0.05, 0.45))));
    float back = smoothstep(0.92, 0.99, dot(r, normalize(float3(0.25, -0.85, 0.35))));
    float3 floor = background * smoothstep(0.10, -0.55, r.z) * 0.45;
    return float3(0.96, 0.97, 1.0) * (box * 1.35 + strip * 0.60 + back * 0.35) + floor;
}

static inline float4 sampleColor(float2 uv, float pixel, constant Uniforms& u,
                                 constant Peak* peaks, constant float4* drops) {
    float3 background = float3(u.bgR, u.bgG, u.bgB);
    float3 liquid = float3(u.fluidR, u.fluidG, u.fluidB);
    float fromCenter = length(uv);

    float3 chamber = background * (1.0 - 0.13 * smoothstep(0.55, 1.0, fromCenter));

    float c = cos(u.tilt), s = sin(u.tilt);
    // The camera leans back; rays are parallel.
    float3 forward = float3(0.0, s, -c);
    float3 up = float3(0.0, c, s);
    float3 origin = float3(uv.x, 0.0, 0.0) + up * uv.y - forward * 1.3;

    float travel = 0.0;
    float nearest = 1.0;
    bool hit = false;
    float3 p = origin;
    for (int i = 0; i < 48; i++) {
        p = origin + forward * travel;
        float d = liquidDistance(p, u, peaks, drops);
        nearest = min(nearest, d);
        if (d < 0.0015) { hit = true; break; }
        travel += d * 0.82;
        if (travel > 2.6) { break; }
    }

    if (!hit) {
        // The liquid darkens the chamber right around it.
        float shade = exp(-max(nearest, 0.0) * 16.0) * 0.34;
        float3 color = chamber * (1.0 - shade);
        float edge = 1.0 - smoothstep(0.0, pixel, nearest);
        return float4(mix(color, liquid, edge), 1.0);
    }

    float2 e = float2(1.0, -1.0) * 0.003;
    float3 normal = normalize(
        e.xyy * liquidDistance(p + e.xyy, u, peaks, drops) + e.yyx * liquidDistance(p + e.yyx, u, peaks, drops) +
        e.yxy * liquidDistance(p + e.yxy, u, peaks, drops) + e.xxx * liquidDistance(p + e.xxx, u, peaks, drops));
    float open = clamp(0.35 + liquidDistance(p + normal * 0.07, u, peaks, drops) / 0.07 * 0.65, 0.0, 1.0);

    // Light directions are fixed to the viewer.
    float3 n = float3(normal.x, dot(normal, up), -dot(normal, forward));
    float3 reflected = reflect(float3(0.0, 0.0, -1.0), n);
    float fresnel = 0.07 + 0.93 * pow(1.0 - max(n.z, 0.0), 5.0);
    float diffuse = max(dot(n, normalize(float3(-0.35, 0.62, 0.70))), 0.0);
    float3 oil = liquid * (0.45 + 0.75 * diffuse) * open;
    float3 tint = mix(float3(1.0), liquid / max(max(liquid.r, liquid.g), max(liquid.b, 0.001)), 0.25);
    oil += room(reflected, background) * (0.42 + fresnel) * open * tint;
    return float4(oil, 1.0);
}

fragment float4 nuvi_fragment(VOut in [[stage_in]],
                           constant Uniforms& u [[buffer(0)]],
                           constant Peak* peaks [[buffer(1)]],
                           constant float4* drops [[buffer(2)]]) {
    float pixel = 2.0 / max(min(u.resolution.x, u.resolution.y), 1.0);
    float disk = smoothstep(1.0, 1.0 - 1.5 * pixel, length(in.uv));
    if (disk <= 0.001) { return float4(0.0); }
    // The pill is tiny, so thin peaks need more than one sample per pixel.
    int side = u.resolution.x < 220.0 ? 3 : 2;
    float3 sum = float3(0.0);
    for (int y = 0; y < side; y++) {
        for (int x = 0; x < side; x++) {
            float2 offset = (float2(x, y) + 0.5) / float(side) - 0.5;
            sum += sampleColor(in.uv + offset * pixel, pixel / float(side), u, peaks, drops).rgb;
        }
    }
    return float4(clamp(sum / float(side * side), 0.0, 1.0), disk);
}
"""
