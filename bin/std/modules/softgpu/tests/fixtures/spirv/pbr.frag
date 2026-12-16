#version 450
#extension GL_EXT_nonuniform_qualifier : require
// A PBR style fragment shader in the idiom of the Prism forward pass: push constants, a bindless
// buffer table holding a light list with a runtime array of structs, a loop with a dynamic count,
// GGX terms and a tone curve.
layout(push_constant, std430) uniform Push
{
    vec4 baseColor;
    vec4 params;        // Metallic, roughness, unused, exposure.
    uvec4 buffers;      // Descriptor of the light buffer in X.
    vec4 camera;
} pc;

struct Light
{
    vec4 positionRange;
    vec4 colorIntensity;
};

layout(std430, set = 0, binding = 2) readonly buffer Lights
{
    uint count;
    uint pad[3];
    Light lights[];
} lightBuffers[];

layout(location = 0) in vec3 worldPos;
layout(location = 1) in vec3 normal;
layout(location = 0) out vec4 outColor;

const float PI = 3.14159265358979;

float distributionGGX(float NoH, float a)
{
    float a2 = a * a;
    float d  = NoH * NoH * (a2 - 1.0) + 1.0;
    return a2 / (PI * d * d);
}

float visibilitySmith(float NoV, float NoL, float a)
{
    float k  = a * 0.5;
    float gv = NoV * (1.0 - k) + k;
    float gl = NoL * (1.0 - k) + k;
    return 0.25 / (gv * gl);
}

vec3 fresnelSchlick(vec3 f0, float VoH)
{
    return f0 + (1.0 - f0) * pow(1.0 - VoH, 5.0);
}

void main()
{
    vec3 N = normalize(normal);
    vec3 V = normalize(pc.camera.xyz - worldPos);
    float metallic = pc.params.x;
    float rough    = max(pc.params.y, 0.045);
    float a        = rough * rough;
    vec3 albedo    = pc.baseColor.rgb;
    vec3 f0        = mix(vec3(0.04), albedo, metallic);
    vec3 diffuseColor = albedo * (1.0 - metallic);
    vec3 color     = vec3(0.0);
    uint count     = lightBuffers[nonuniformEXT(pc.buffers.x)].count;
    for (uint i = 0u; i < count; i++)
    {
        Light l = lightBuffers[nonuniformEXT(pc.buffers.x)].lights[i];
        vec3 L = l.positionRange.xyz - worldPos;
        float dist = length(L);
        L /= dist;
        float att = clamp(1.0 - dist / l.positionRange.w, 0.0, 1.0);
        att *= att;
        vec3 H = normalize(L + V);
        float NoL = clamp(dot(N, L), 0.0, 1.0);
        float NoV = max(dot(N, V), 1e-4);
        float NoH = clamp(dot(N, H), 0.0, 1.0);
        float VoH = clamp(dot(V, H), 0.0, 1.0);
        vec3 F = fresnelSchlick(f0, VoH);
        vec3 spec = distributionGGX(NoH, a) * visibilitySmith(NoV, NoL, a) * F;
        vec3 diff = (1.0 - F) * diffuseColor / PI;
        color += (diff + spec) * l.colorIntensity.rgb * l.colorIntensity.a * att * NoL;
    }

    color *= pc.params.w;
    color = color / (1.0 + color);
    color = pow(color, vec3(1.0 / 2.2));
    outColor = vec4(color, pc.baseColor.a);
}
