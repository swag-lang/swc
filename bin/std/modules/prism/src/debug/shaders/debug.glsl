#version 450
#extension GL_EXT_nonuniform_qualifier : require

// Declarations shared by the debug draw shaders, which are written for Vulkan.
//
// The shaders pull their records from storage buffers of the bindless buffer table, at set 0 and
// binding 2, whose entries the push constants name.
layout(push_constant) uniform DebugPush
{
    mat4 viewProjection;
    vec4 eye;          // Camera position in XYZ, view depth where segments are clipped in W.
    vec4 viewport;     // Width and height in pixels, alpha scale, inverse exposure.
    uvec4 buffers;     // Descriptor of the records in X, of the block styles in Y.
} pc;

layout(std430, set = 0, binding = 2) readonly buffer DebugTable
{
    uvec4 data[];
} debugTable[];

#define RECORD(i) debugTable[pc.buffers.x].data[i]
#define BLOCK_STYLE(i) debugTable[pc.buffers.y].data[i]

// Records of a block: each draw of a block starts at its first record.
const uint BlockRecords = 256u;

// Vertices of the two triangles drawn for each record.
const uint RecordVertices = 6u;

// Returns the alpha of a fragment at `world` once faded with distance from the camera.
float distanceFade(float alpha, vec3 world, float fadeDistance)
{
    if (fadeDistance > 0.0)
        alpha *= 1.0 - smoothstep(fadeDistance * 0.5, fadeDistance, distance(world, pc.eye.xyz));
    return alpha;
}

// Returns the color stored for a display color with its coverage: premultiplied by alpha, before
// the exposure the scene color is kept with.
vec4 storedColor(vec4 color, float coverage)
{
    float alpha = color.a * coverage * pc.viewport.z;
    return vec4(color.rgb * pc.viewport.w * alpha, alpha);
}
