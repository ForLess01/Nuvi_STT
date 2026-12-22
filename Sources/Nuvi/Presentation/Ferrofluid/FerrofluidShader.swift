/// The ferrofluid shader, embedded as source and compiled at runtime.
///
/// It only draws: all motion comes from `FerrofluidSimulation`. The particles are
/// blended into one smooth height field, its contour is the liquid's surface and
/// its slope gives the normal of a glossy black oil under a soft light.
/// The spikes style also stretches that surface along the magnetic field lines.
let FerrofluidShaderSource = """
#include <metal_stdlib>
using namespace metal;

// Scalars only (not float3) keep the Swift and Metal layouts identical.
struct Uniforms {
    float2 resolution;
    float time;
    float kernelRadius;
    float particleCount;
    float spikeHeight; // 0 in the organic style
    float spikeCount;
    float spikiness;
    float viscosity;
    float fluidR;
    float fluidG;
    float fluidB;
    float bgR;
    float bgG;
    float bgB;
};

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

constant float surfaceLevel = 0.80;

// Rosensweig spikes stand along the field lines, so they pull the surface outward.
static inline float2 alongFieldLines(float2 p, constant Uniforms& u) {
    if (u.spikeHeight <= 0.001) { return p; }
    float angle = atan2(p.y, p.x) + 0.10 * sin(u.time * 0.6);
    float wave = 0.5 + 0.5 * cos(angle * round(max(3.0, u.spikeCount)));
    float cone = pow(wave, max(1.0, u.spikiness * 1.6));
    // Only the rim breaks up; the core under the magnet stays smooth.
    float rim = smoothstep(0.7, 2.1, length(p) / u.kernelRadius);
    return p / (1.0 + 0.55 * u.spikeHeight * rim * (cone - 0.12));
}

static inline float liquidField(float2 uv, constant Uniforms& u, constant float2* particles) {
    float2 p = alongFieldLines(uv, u);
    float inverse = 1.0 / (u.kernelRadius * u.kernelRadius);
    float sum = 0.0;
    int count = int(u.particleCount);
    for (int i = 0; i < count; i++) {
        float2 d = p - particles[i];
        float w = max(0.0, 1.0 - dot(d, d) * inverse);
        sum += w * w;
    }
    return sum;
}

// A studio seen in the oil: a large soft light above, a faint strip below.
static inline float studio(float3 r) {
    float key = smoothstep(0.62, 0.93, dot(r, normalize(float3(-0.48, 0.62, 0.62))));
    float strip = smoothstep(0.80, 0.97, dot(r, normalize(float3(0.60, -0.62, 0.50)))) * 0.35;
    return key + strip;
}

fragment float4 nuvi_fragment(VOut in [[stage_in]],
                              constant Uniforms& u [[buffer(0)]],
                              constant float2* particles [[buffer(1)]]) {
    float2 uv = in.uv;
    float fromCenter = length(uv);
    float pixel = 2.0 / max(min(u.resolution.x, u.resolution.y), 1.0);
    float disk = smoothstep(1.0, 1.0 - 1.5 * pixel, fromCenter);
    if (disk <= 0.001) { return float4(0.0); }

    float2 e = float2(max(0.006, pixel * 0.5), 0.0);
    float value = liquidField(uv, u, particles);
    float2 slope = float2(
        liquidField(uv + e.xy, u, particles) - liquidField(uv - e.xy, u, particles),
        liquidField(uv + e.yx, u, particles) - liquidField(uv - e.yx, u, particles)
    ) / (2.0 * e.x);

    // Distance to the surface in chamber units keeps the edge crisp at any size.
    float depth = (value - surfaceLevel) / max(length(slope), 0.5);
    float softness = pixel * (0.75 + u.viscosity * 6.0);
    float ink = smoothstep(-softness, softness, depth) * smoothstep(0.97, 0.90, fromCenter);

    // Drops bulge: steep at the edge, almost flat on top.
    float body = max(value - surfaceLevel, 0.0) / 3.2;
    float curve = 0.5 / (sqrt(body + 0.02) * (1.0 + body) * (1.0 + body)) / 3.2;
    float3 normal = normalize(float3(-slope * curve * 0.17, 1.0));

    float3 background = float3(u.bgR, u.bgG, u.bgB);
    float3 liquid = float3(u.fluidR, u.fluidG, u.fluidB);
    float backgroundLight = dot(background, float3(0.299, 0.587, 0.114));

    float shadow = smoothstep(0.0, 2.4, liquidField(uv + float2(-0.025, 0.05), u, particles));
    float3 chamber = background * (1.0 - 0.16 * shadow);
    chamber *= 1.0 - 0.10 * smoothstep(0.62, 1.0, fromCenter);

    float3 reflected = reflect(float3(0.0, 0.0, -1.0), normal);
    float facing = max(normal.z, 0.0);
    float fresnel = 0.06 + 0.94 * pow(1.0 - facing, 5.0);
    float diffuse = max(dot(normal, normalize(float3(-0.45, 0.60, 0.80))), 0.0);
    float3 oil = liquid * (0.72 + 0.42 * diffuse);
    oil += studio(reflected) * (0.55 + fresnel) * mix(float3(0.96, 0.97, 1.0), liquid, 0.20);
    // Near the edge the oil mirrors the chamber around it.
    oil += background * fresnel * (0.10 + 0.22 * backgroundLight);

    float3 color = mix(chamber, oil, ink);
    return float4(clamp(color, 0.0, 1.0), disk);
}
"""
