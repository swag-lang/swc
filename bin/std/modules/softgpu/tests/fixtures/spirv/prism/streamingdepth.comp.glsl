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


layout(local_size_x = 8, local_size_y = 8) in;

PRISM_PUSH_CONSTANTS
{
    uvec4 tables;  // Depth texture, sampler and output buffer entries.
    uvec4 size;    // Source width, source height, tile side and grid width.
};

PRISM_BUFFER(StreamingDepth) { vec2 depths[]; } PRISM_BUFFER_INSTANCE(streamingDepths);

shared vec2 depths[64];

void main()
{
    uvec2 first = gl_WorkGroupID.xy * size.z;
    uvec2 end = min(first + size.zz, size.xy);
    uint lane = gl_LocalInvocationIndex;
    vec2 range = vec2(1.0, 0.0);
    for (uint y = first.y + gl_LocalInvocationID.y; y < end.y; y += 8u)
        for (uint x = first.x + gl_LocalInvocationID.x; x < end.x; x += 8u)
        {
            float depth = texelFetch(prismTexture2D(none, tables.x, tables.y), ivec2(x, y), 0).r;
            range = vec2(min(range.x, depth), max(range.y, depth));
        }

    depths[lane] = range;
    for (uint stride = 32u; stride > 0u; stride >>= 1u)
    {
        barrier();
        if (lane < stride)
        {
            vec2 other = depths[lane + stride];
            range = vec2(min(range.x, other.x), max(range.y, other.y));
            depths[lane] = range;
        }
    }

    if (lane == 0u)
        prismBuffer(streamingDepths, tables.z).depths[gl_WorkGroupID.y * size.w + gl_WorkGroupID.x] = depths[0];
}
