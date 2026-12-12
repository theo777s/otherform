#include <metal_stdlib>
using namespace metal;

struct FrameUniforms {
    float time;
    float scale;
    float baseOpacity;
    float isDark;
    float calm;
    float dropBoost;
    float dt;
    float pad;
};

struct PointerUniforms {
    float2 pos;
    float2 trail;
    float2 vel;
    float influence;
    float pulseAge;     // seconds since the last click or drag entry
};

// Per-grain simulation state. The rest path stays analytical; only the
// displacement the pointer adds is integrated, so idle grains cost nothing extra.
struct GrainState {
    float2 offset;
    float2 vel;
    float lastT;
    float heat;
    float2 pad;
};

struct RestPoint {
    float2 point;
    float t;
    float u;
    float stencil;
};

// Launch outward along each stroke normal of the wordmark, then glide into
// an organic circular field. Continuous cycles, so grains never freeze.
static RestPoint restPoint(float4 edge, float4 noise, constant FrameUniforms &frame) {
    RestPoint r;
    float2 n = edge.zw;
    r.u = edge.x / 112.0 + 0.5;
    float rate = 0.21 + 0.045 * noise.w;
    r.t = fract(frame.time * rate - 0.05 * r.u - noise.y);

    float travel = 332.0 * r.t;
    float2 launch = edge.xy + n * travel;
    float roundness = smoothstep(18.0, 96.0, travel);
    float theta = noise.x
        + 0.035 * sin(6.28318 * noise.w + r.t * 4.2)
        + 0.08 * frame.dropBoost * frame.time;
    float2 radial = float2(cos(theta), sin(theta));
    float radius = mix(length(launch), 44.0 + travel, roundness);
    radius *= mix(1.0, 0.78, frame.dropBoost * roundness);

    float2 launchDir = length(launch) > 0.001 ? normalize(launch) : n;
    float2 direction = normalize(mix(launchDir, radial, roundness));
    r.point = direction * (radius + roundness * (noise.z - 0.5) * 26.0);
    // Grains still inside the letterforms ignore the pointer.
    r.stencil = smoothstep(4.0, 28.0, travel);
    return r;
}

// One integration step per frame, sub-stepped at 120 Hz so the feel does not
// change between 45, 60 and 120 fps.
kernel void contourStep(uint id [[thread_position_in_grid]],
                        const device float4 *seeds [[buffer(0)]],
                        device GrainState *state [[buffer(1)]],
                        constant FrameUniforms &frame [[buffer(2)]],
                        constant PointerUniforms &pointer [[buffer(3)]],
                        constant uint &count [[buffer(4)]]) {
    if (id >= count) return;
    float4 noise = seeds[2 * id + 1];
    RestPoint r = restPoint(seeds[2 * id], noise, frame);
    GrainState s = state[id];

    // A wrapped lifecycle is a new grain: it is born calm.
    if (r.t < s.lastT - 0.5) {
        s.offset = 0.0;
        s.vel = 0.0;
        s.heat = 0.0;
    }
    s.lastT = r.t;

    float mask = r.stencil * pointer.influence;
    float spin = 0.8 + 0.4 * noise.w;                 // per-grain orbit speed
    int steps = clamp(int(ceil(frame.dt * 120.0)), 1, 6);
    float h = frame.dt / float(steps);

    // Ambient waves: while the pointer rests in the window a ring leaves it every 1.25 s.
    float wavePhase = fract(frame.time * 0.8);
    float waveRadius = 18.0 + wavePhase * 230.0;
    float waveFade = 1.0 - wavePhase;
    // Click or drag entry: one strong ring that travels farther and faster.
    float age = pointer.pulseAge;
    float pulseOn = age < 1.3 ? 1.0 - age / 1.3 : 0.0;
    float pulseRadius = 10.0 + age * 360.0;

    for (int i = 0; i < steps; i++) {
        float2 pos = r.point + s.offset;
        float2 d = pos - pointer.pos;
        float d2 = dot(d, d);
        float dist = sqrt(d2);
        float2 radial = d / max(dist, 6.0);
        float2 tangent = float2(-radial.y, radial.x);

        float reach = exp(-d2 / 26000.0) * mask;     // ~160 pt: attraction
        float vortex = exp(-d2 / 9000.0) * mask;     // ~95 pt: swirl
        float core = exp(-d2 / 1500.0) * mask;       // ~40 pt: repulsion

        float2 acc = 0.0;
        // Drawn in from afar, spun around the pointer, pushed off right under it:
        // grains settle into a turning ring instead of a pile.
        acc -= radial * reach * (1.0 - core) * 430.0;
        acc += tangent * vortex * 900.0 * spin;
        acc += radial * core * 2600.0;

        float band = exp(-(dist - waveRadius) * (dist - waveRadius) / 260.0);
        acc += radial * band * waveFade * 1500.0 * mask;
        float pulseBand = exp(-(dist - pulseRadius) * (dist - pulseRadius) / 420.0);
        acc += radial * pulseBand * pulseOn * 4200.0 * r.stencil;

        // Stirring: grains near the lagging trail are dragged along by the pointer.
        float2 wd = pos - pointer.trail;
        float wake = exp(-dot(wd, wd) / 5600.0) * mask;
        acc += (pointer.vel - s.vel) * wake * 6.0;

        // Return home. The spring loosens inside the vortex so grains circle freely
        // there, and relaxes slowly after the pointer leaves.
        float hold = 1.0 - 0.8 * vortex;
        acc -= s.offset * (5.0 * hold) + s.vel * 2.2;

        s.vel += acc * h;
        s.offset += s.vel * h;
    }

    float len = length(s.offset);
    if (len > 170.0) {
        s.offset *= 170.0 / len;
        s.vel *= 0.85;
    }
    float target = saturate(length(s.vel) / 200.0);
    s.heat += (target - s.heat) * (1.0 - exp(-frame.dt * 9.0));
    state[id] = s;
}

struct Grain {
    float4 position [[position]];
    float diameter [[point_size]];
    half4 tint;
};

vertex Grain contourVertex(uint id [[vertex_id]],
                           const device float4 *seeds [[buffer(0)]],
                           const device GrainState *state [[buffer(1)]],
                           constant FrameUniforms &frame [[buffer(2)]]) {
    float4 noise = seeds[2 * id + 1];
    RestPoint r = restPoint(seeds[2 * id], noise, frame);
    GrainState s = state[id];
    float2 point = r.point + s.offset;

    // Subtle shimmer and a smooth birth/death envelope.
    float glint = 0.5 + 0.5 * sin(frame.time * 1.4 - r.u * 3.2 + noise.w * 6.28318);
    float fade = smoothstep(0.0, 0.08, r.t) * (1.0 - smoothstep(0.58, 1.0, r.t)) * frame.calm;

    // Keep the traffic lights and the empty-state prompt legible.
    fade *= smoothstep(0.0, 26.0, length(point - float2(-246.0, -148.0)) - 26.0);
    float2 label = (point - float2(0.0, 67.0)) / float2(150.0, 30.0);
    fade *= mix(0.09, 1.0, smoothstep(0.62, 1.42, length(label)));

    float energy = clamp(s.heat * 1.1 + frame.dropBoost * 0.65, 0.0, 1.4);
    float opacity = fade * (1.0 + 0.72 * energy) * (0.40 + 0.60 * noise.w) * (0.72 + 0.28 * glint);

    half3 baseInk = mix(half3(0.92, 0.28, 0.045), half3(1.0, 0.70, 0.45), half(frame.isDark));
    half3 hotInk = mix(half3(1.0, 0.31, 0.02), half3(1.0, 0.84, 0.64), half(frame.isDark));
    half3 ink = mix(baseInk, hotInk, half(clamp(energy * 0.7, 0.0, 1.0)));

    Grain g;
    g.position = float4(point.x / 280.0, -point.y / 220.0, 0.0, 1.0);
    g.diameter = (1.12 + noise.z * 1.24 + energy * 0.42) * frame.scale;
    g.tint = half4(ink, 1.0) * half(opacity * frame.baseOpacity);
    return g;
}

fragment half4 contourFragment(Grain g [[stage_in]], float2 coord [[point_coord]]) {
    float r = length(coord - 0.5);
    return g.tint * half(1.0 - smoothstep(0.08, 0.49, r));
}

// 4x4 Bayer ordered-dither completion sheen sweep for finished file thumbnails.
[[ stitchable ]] half4 completionGlint(float2 pos, half4 color, float2 size, float progress) {
    constexpr float bayer[16] = {
         0,  8,  2, 10,
        12,  4, 14,  6,
         3, 11,  1,  9,
        15,  7, 13,  5
    };
    float w = max(1.0, size.x);
    float h = max(1.0, size.y);
    int2 cell = int2(floor(pos / 2.0)) & 3;
    float diag = (pos.x / w) * 0.78 + (pos.y / h) * 0.22;
    float front = progress * 1.5 - 0.25;
    float band = 1.0 - smoothstep(0.0, 0.22, abs(diag - front));
    float threshold = (bayer[cell.y * 4 + cell.x] + 0.5) / 16.0;
    half highlight = half(step(threshold, band) * 0.20 * smoothstep(0.0, 0.12, progress) * (1.0 - smoothstep(0.82, 1.0, progress)));
    return mix(color, half4(color.a), highlight);
}

// MARK: - 60/120 Hz Format Pill Particle Flight & Smooth SDF Under-Fill

struct FormatFillUniforms {
    float2 viewSize;
    float2 center;
    float2 halfSize;
    float2 flowDir;
    float progress;
    float alpha;
    float isSource;
    float scale;
    float4 color;
};

struct FormatFillVertexOut {
    float4 position [[position]];
    float2 pointPt;
};

vertex FormatFillVertexOut formatFillVertex(uint id [[vertex_id]],
                                            constant FormatFillUniforms &u [[buffer(0)]]) {
    constexpr float2 corners[6] = {
        float2(-1.0, -1.0), float2( 1.0, -1.0), float2(-1.0,  1.0),
        float2( 1.0, -1.0), float2( 1.0,  1.0), float2(-1.0,  1.0)
    };
    float2 pad = u.halfSize + float2(3.0, 3.0);
    float2 pt = u.center + corners[id] * pad;
    float2 ndc = float2((pt.x / max(1.0, u.viewSize.x)) * 2.0 - 1.0,
                        1.0 - (pt.y / max(1.0, u.viewSize.y)) * 2.0);
    FormatFillVertexOut out;
    out.position = float4(ndc, 0.0, 1.0);
    out.pointPt = pt;
    return out;
}

fragment half4 formatFillFragment(FormatFillVertexOut in [[stage_in]],
                                  constant FormatFillUniforms &u [[buffer(0)]]) {
    float r = min(u.halfSize.x, u.halfSize.y);
    float2 q = abs(in.pointPt - u.center) - float2(max(0.0, u.halfSize.x - r), max(0.0, u.halfSize.y - r));
    float d = length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - r;
    float aa = max(0.75 / max(1.0, u.scale), 0.35);
    float mask = 1.0 - smoothstep(-aa, aa, d);
    if (mask <= 0.001) return half4(0.0);

    float span = max(1.0, abs(u.flowDir.x) * u.halfSize.x + abs(u.flowDir.y) * u.halfSize.y);
    float along = clamp(dot(in.pointPt - u.center, u.flowDir) / (2.0 * span) + 0.5, 0.0, 1.0);
    float wave;
    if (u.isSource > 0.5) {
        wave = 1.0 - smoothstep(0.0, 0.32, u.progress * 1.32 - (1.0 - along) * 0.92);
    } else {
        wave = smoothstep(0.0, 0.30, u.progress * 1.30 - along * 0.95);
    }
    float a = mask * wave * u.alpha;
    return half4(half3(u.color.rgb) * half(a), half(a));
}

struct FormatGrainSeed {
    float2 origin;
    float2 target;
    float delay;
    float scatter;
    float size;
    float bright;
};

struct FormatGrainUniforms {
    float2 viewSize;
    float phase;
    float scale;
    float4 color;
};

struct FormatGrainOut {
    float4 position [[position]];
    float diameter [[point_size]];
    half4 tint;
};

vertex FormatGrainOut formatGrainVertex(uint id [[vertex_id]],
                                        const device FormatGrainSeed *seeds [[buffer(0)]],
                                        constant FormatGrainUniforms &u [[buffer(1)]]) {
    FormatGrainSeed s = seeds[id];
    float localT = saturate((u.phase - s.delay) / max(0.08, 1.0 - s.delay));
    float eased = 1.0 - pow(1.0 - localT, 2.7);

    float2 delta = s.target - s.origin;
    float dist = max(1.0, length(delta));
    float2 dir = delta / dist;
    float2 perp = float2(-dir.y, dir.x);
    float arc = sin(3.14159265 * eased);
    float spread = arc * s.scatter * min(11.0, dist * 0.075) * (1.0 - eased * 0.35);
    float2 pos = mix(s.origin, s.target, eased) + perp * spread;

    float fadeIn = smoothstep(0.0, 0.06, localT);
    float fadeOut = 1.0 - smoothstep(0.76, 1.0, localT);
    float alpha = fadeIn * fadeOut * (0.72 + 0.28 * s.bright) * u.color.a;

    float3 ink = mix(u.color.rgb, float3(0.42, 0.76, 1.0), s.bright * 0.36 * arc);
    float2 ndc = float2((pos.x / max(1.0, u.viewSize.x)) * 2.0 - 1.0,
                        1.0 - (pos.y / max(1.0, u.viewSize.y)) * 2.0);

    FormatGrainOut out;
    out.position = float4(ndc, 0.0, 1.0);
    out.diameter = (s.size * (0.88 + 0.28 * arc)) * u.scale;
    out.tint = half4(half3(ink) * half(alpha), half(alpha));
    return out;
}

fragment half4 formatGrainFragment(FormatGrainOut g [[stage_in]], float2 coord [[point_coord]]) {
    float r = length(coord - 0.5);
    float soft = 1.0 - smoothstep(0.14, 0.5, r);
    return g.tint * half(soft);
}
