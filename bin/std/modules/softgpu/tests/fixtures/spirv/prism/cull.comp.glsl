#version 450
#extension GL_EXT_nonuniform_qualifier : require
#extension GL_EXT_samplerless_texture_functions : require
#define PRISM_VULKAN 1
layout(set = 0, binding = 0) uniform texture2D prismTextures2D[];
layout(set = 0, binding = 0) uniform textureCube prismTexturesCube[];
layout(set = 0, binding = 0) uniform texture3D prismTextures3D[];
layout(set = 0, binding = 0) uniform texture2DArray prismTextures2DArray[];
layout(set = 0, binding = 0) uniform utexture2D prismUTextures2D[];
layout(set = 0, binding = 0) uniform texture2DMS prismTextures2DMS[];
layout(set = 0, binding = 1) uniform sampler prismSamplers[];
#define PRISM_PUSH_CONSTANTS layout(push_constant, std430) uniform PrismPushConstants
#define PRISM_TEXTURE_2D(name)
#define PRISM_TEXTURE_CUBE(name)
#define prismTexture2D(name, textureIndex, samplerIndex) sampler2D(prismTextures2D[nonuniformEXT(textureIndex)], prismSamplers[nonuniformEXT(samplerIndex)])
#define prismTextureCube(name, textureIndex, samplerIndex) samplerCube(prismTexturesCube[nonuniformEXT(textureIndex)], prismSamplers[nonuniformEXT(samplerIndex)])
#define prismTexture2DShadow(textureIndex, samplerIndex) sampler2DShadow(prismTextures2D[nonuniformEXT(textureIndex)], prismSamplers[nonuniformEXT(samplerIndex)])
#define prismTexture3D(textureIndex, samplerIndex) sampler3D(prismTextures3D[nonuniformEXT(textureIndex)], prismSamplers[nonuniformEXT(samplerIndex)])
#define prismTextureArray(textureIndex, samplerIndex) sampler2DArray(prismTextures2DArray[nonuniformEXT(textureIndex)], prismSamplers[nonuniformEXT(samplerIndex)])
#define prismUTexture2D(textureIndex) prismUTextures2D[nonuniformEXT(textureIndex)]
#define prismTexture2DMS(textureIndex) prismTextures2DMS[nonuniformEXT(textureIndex)]
#define PRISM_BUFFER(block) layout(std430, set = 0, binding = 2) buffer block
#define PRISM_BUFFER_INSTANCE(name) name[]
#define prismBuffer(name, index) name[nonuniformEXT(index)]

#extension GL_EXT_nonuniform_qualifier : require

// Writes the indirect arguments of the blocks of a frame or a batch of debug geometry, one
// invocation a block, with no instance for a block the view cannot show.
//
// A block is culled when the box around its anchors, grown by the radius of its shapes, lies
// wholly past one side of the view, past its margin in pixels, or wholly behind the clip depth.
// Blocks placed on the view are never culled.
layout(local_size_x = 64) in;

layout(push_constant) uniform CullPush
{
    mat4 viewProjection;
    vec4 viewport;     // Width and height in pixels, view depth where segments are clipped.
    uvec4 buffers;     // Descriptors of the block bounds in X, the shape ranges in Y, the arguments in Z; blocks in W.
    uvec4 draw;        // First argument written in X, shapes in Y, descriptor of the block styles in Z; in W, the style entry where the transform of a batch starts, or zero.
} pc;

layout(std430, set = 0, binding = 2) readonly buffer CullTable
{
    uvec4 data[];
} cullTable[];

layout(std430, set = 0, binding = 2) writeonly buffer ArgsTable
{
    uvec4 data[];
} argsTable[];

#define BOUNDS(i) cullTable[pc.buffers.x].data[i]
#define RANGE(i) cullTable[pc.buffers.y].data[i]
#define ARGS(i) argsTable[pc.buffers.z].data[i]
#define PLACEMENT(i) cullTable[pc.draw.z].data[pc.draw.w + i]

// Kinds of the blocks of shapes, records of a block, and vertices drawn for each record.
const uint KindWire       = 4u;
const uint KindSolid      = 5u;
const uint BlockRecords   = 256u;
const uint RecordVertices = 6u;

// Reports whether the box from `low` to `high` lies past one side of the view, the sides moved
// out by `margin`, in clip units, or behind the clip depth. Each side is a half-space of the
// clip coordinates, so the test holds for corners behind the camera too. The corners of a batch
// placed by a transform move with it.
bool outside(vec3 low, vec3 high, vec2 margin)
{
    mat4 place = mat4(1.0);
    if (pc.draw.w != 0u)
        place = transpose(mat4(uintBitsToFloat(PLACEMENT(0u)), uintBitsToFloat(PLACEMENT(1u)), uintBitsToFloat(PLACEMENT(2u)), vec4(0.0, 0.0, 0.0, 1.0)));
    mat4 toClip = pc.viewProjection * place;

    uint all = 31u;
    for (uint i = 0u; i < 8u; i++)
    {
        vec3 corner = vec3((i & 1u) != 0u ? high.x : low.x, (i & 2u) != 0u ? high.y : low.y, (i & 4u) != 0u ? high.z : low.z);
        vec4 clip   = toClip * vec4(corner, 1.0);
        float sideX = clip.w * (1.0 + margin.x);
        float sideY = clip.w * (1.0 + margin.y);
        uint sides  = 0u;
        sides |= clip.x < -sideX ? 1u : 0u;
        sides |= clip.x > sideX ? 2u : 0u;
        sides |= clip.y < -sideY ? 4u : 0u;
        sides |= clip.y > sideY ? 8u : 0u;
        sides |= clip.w < pc.viewport.z ? 16u : 0u;
        all &= sides;
    }

    return all != 0u;
}

void main()
{
    uint index = gl_GlobalInvocationID.x;
    if (index >= pc.buffers.w)
        return;

    uvec4 info = BOUNDS(index * 3u);
    vec4 low   = uintBitsToFloat(BOUNDS(index * 3u + 1u));
    vec4 high  = uintBitsToFloat(BOUNDS(index * 3u + 2u));
    uint kind  = info.x & 255u;
    uint used  = info.z;

    // Vertex count, instance count, first vertex, first instance, as the upload writes them
    // without culling.
    uvec4 args  = uvec4(0u);
    float reach = 0.0;
    if (kind == KindWire || kind == KindSolid)
    {
        if (info.y < pc.draw.y)
        {
            uvec4 range = RANGE(info.y * 2u);
            reach       = low.w * uintBitsToFloat(RANGE(info.y * 2u + 1u).x);
            uint first  = index * BlockRecords / 2u;
            if (kind == KindWire)
                args = uvec4(range.y * RecordVertices, used / 2u, range.x * RecordVertices, first);
            else
                args = uvec4(range.w, used / 2u, range.z, first);
        }
    }
    else
    {
        args = uvec4(used * RecordVertices, 1u, index * BlockRecords * RecordVertices, 0u);
    }

    bool screen = ((info.x >> 16) & 1u) != 0u;
    if (!screen && used > 0u && outside(low.xyz - reach, high.xyz + reach, high.w * 2.0 / pc.viewport.xy))
        args.y = 0u;

    ARGS(pc.draw.x + index) = args;
}
