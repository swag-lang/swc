#version 450
#extension GL_EXT_nonuniform_qualifier : require
// Declares one resource of each common kind, for the reflection tests.

layout(set = 0, binding = 0) uniform sampler2D baseColor;
layout(set = 0, binding = 1) uniform texture2D layers[4];
layout(set = 0, binding = 2) uniform sampler linearSampler;
layout(set = 1, binding = 0) uniform Frame
{
    mat4 viewProjection;
    vec4 tint;
} frame;
layout(set = 1, binding = 1, rgba8) uniform readonly image2D mask;
layout(set = 1, binding = 2, std430) readonly buffer Lights
{
    vec4 lights[];
};
layout(set = 2, binding = 0) uniform texture2D bindless[];

layout(push_constant) uniform Draw
{
    layout(offset = 16) mat4 model;
    vec4 color;
} draw;

layout(location = 0) in vec2 uv;
layout(location = 1) flat in int layer;
layout(location = 0) out vec4 result;

void main()
{
    vec4 sampled = texture(baseColor, uv) + texture(sampler2D(layers[layer & 3], linearSampler), uv);
    sampled += texture(sampler2D(bindless[nonuniformEXT(layer)], linearSampler), uv);
    result = sampled * frame.tint * draw.color * imageLoad(mask, ivec2(uv)) + lights[layer] + draw.model[0];
}
