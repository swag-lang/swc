struct WaterConstants
{
    mat4 viewProjection;
    mat4 inverseViewProjection;
    mat4 environmentRotation;
    vec4 eye;
    vec4 origin;
    vec4 bounds;
    vec4 flow;
    vec4 shore;
    vec4 absorption;
    vec4 scattering;
    vec4 sunDirection;
    vec4 sunlight;
    vec4 sky;
    vec4 ground;
    vec4 viewport;
    vec4 waves[6];
    vec4 cascadeLengths;
    vec4 wind;
    vec4 shallowDomain;
    vec4 shallowTexel;
    vec4 breaker;
    vec4 breakerFlow;
    vec4 breakerMotion;
};

PRISM_BUFFER(WaterBuffer) { WaterConstants value; } PRISM_BUFFER_INSTANCE(waterBuffers);
PRISM_PUSH_CONSTANTS
{
    uint constants;
    uint scene;
    uint depth;
    uint samplerIndex;
    uint firstLevel;
    uint lastLevel;
    uint environment;
    uint environmentSampler;
    uvec4 displacement;
    uint repeatSampler;
    uint detailMap;
    uint simulation;
    uint gridCells;
    uint velocity;
    uint lip;
} water;
#define body prismBuffer(waterBuffers, water.constants).value

const float Tau = 6.28318530718;
const float AirToWater = 1.0 / 1.333;

float shallowWeight(vec2 uv)
{
    vec2 distance = min(uv, 1.0 - uv) / body.shallowDomain.zw;
    return smoothstep(0.0, 2.2, min(distance.x, distance.y));
}

vec4 shallowState(vec2 uv)
{
    return textureLod(prismTexture2D(none, water.simulation, water.samplerIndex), uv, 0.0);
}

// The back of the sheet shares a rising shoulder with the underlying surface.
float breakerShoulder(vec2 p)
{
    if (body.breaker.w == 0.0)
        return 0.0;

    vec2 inland = -body.breakerFlow.xy;
    vec2 delta = p - body.breaker.xy;
    float a = dot(delta, inland) / body.breaker.w;
    if (a <= -3.5 || a >= 0.24)
        return 0.0;
    float side = abs(dot(delta, vec2(-inland.y, inland.x))) / body.breakerFlow.w;
    float alongFront = 1.0 - smoothstep(0.52, 1.0, side);
    float swell = smoothstep(-3.5, -1.04, a) * (1.0 - smoothstep(-1.04, 0.24, a));
    return (0.50 * body.breaker.w) * alongFront * swell;
}

float shoreDepth(vec2 p)
{
    return dot(body.shore.xy, p) * body.shore.w + body.shore.z;
}

float shorePhase(vec2 p)
{
    // Integrate the shallow-water wavenumber along a linear beach. The crests
    // slow down toward the beach while their period stays constant.
    float depth = shoreDepth(p);
    float rising = 2.0 * sqrt(max(depth, 0.02));
    return body.bounds.z * rising + body.bounds.w;
}

// A shore-parallel Gaussian window and a carrier moving with shallow-water
// travel time. The foam age follows the carrier behind each breaking crest.
vec3 surfWavelet(float along, float phase)
{
    const float Span = 7.8;
    float cell = floor(along / Span);
    vec3 profile = vec3(0.0);
    float weights = 0.0;
    for (int neighbor = -1; neighbor <= 1; ++neighbor)
    {
        float packet = cell + float(neighbor);
        float seed = sin(packet * 2.71 + 0.6);
        float lateral = (along - (packet + 0.5 + seed * 0.2) * Span) / Span;
        float window = exp(-3.2 * lateral * lateral) * (1.0 - smoothstep(0.75, 1.15, abs(lateral)));
        float carrier = phase + 1.12 * seed + 0.78 * lateral;
        float group = 0.68 + 0.32 * cos(phase * 0.25 + 2.4 * seed);
        float age = fract(carrier / Tau + 0.055);
        float foam = smoothstep(0.0, 0.042, age) * exp(-4.2 * age) * (1.0 - smoothstep(0.40, 0.75, age));
        profile += vec3(cos(carrier), -sin(carrier), foam) * (window * group);
        weights += window;
    }
    return profile / max(weights, 0.01);
}

vec3 toWorld(vec2 uv, float depth)
{
    vec4 q = body.inverseViewProjection * vec4(uv * 2.0 - 1.0, depth * 2.0 - 1.0, 1.0);
    return q.xyz / q.w;
}

vec3 toScreen(vec4 clip)
{
    return clip.xyz / clip.w * 0.5 + 0.5;
}
