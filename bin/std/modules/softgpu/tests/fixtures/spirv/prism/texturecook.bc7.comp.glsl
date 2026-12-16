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

// One invocation fits one BC7 mode 6 block. Input words are RGBA8, bottom row first.
// Output blocks are packed little endian, top row first, with repeated edge texels.
layout(local_size_x = 8, local_size_y = 8) in;

PRISM_BUFFER(CookBuffer) { uint words[]; } PRISM_BUFFER_INSTANCE(cookBuffers);
PRISM_PUSH_CONSTANTS
{
    uint source;
    uint destination;
    uint width;
    uint height;
} cook;

const int Weights[16] = int[16](0, 4, 9, 13, 17, 21, 26, 30, 34, 38, 43, 47, 51, 55, 60, 64);

int squaredError(ivec4 delta)
{
    return delta.x * delta.x + delta.y * delta.y + delta.z * delta.z + delta.w * delta.w;
}

ivec4 quantize(ivec4 value, int forcedParity)
{
    ivec4 even = value & ~1;
    ivec4 odd  = max(ivec4(1), even - ivec4(1) + 2 * (value & 1));
    if (forcedParity == 0)
        return even;
    if (forcedParity == 1)
        return odd;
    return squaredError(value - even) <= squaredError(value - odd) ? even : odd;
}

void putBits(inout uvec4 block, inout uint position, uint value, uint count)
{
    uint word  = position / 32u;
    uint shift = position % 32u;
    block[word] |= value << shift;
    if (shift + count > 32u)
        block[word + 1u] |= value >> (32u - shift);
    position += count;
}

void main()
{
    uvec2 blockPos = gl_GlobalInvocationID.xy;
    uvec2 size = uvec2(cook.width, cook.height);
    uvec2 grid = (size + 3u) / 4u;
    if (any(greaterThanEqual(blockPos, grid)))
        return;

    ivec4 texels[16];
    ivec4 minimum = ivec4(255);
    ivec4 maximum = ivec4(0);
    for (uint i = 0u; i < 16u; ++i)
    {
        uvec2 point = min(blockPos * 4u + uvec2(i % 4u, i / 4u), size - 1u);
        uint pixel = prismBuffer(cookBuffers, cook.source).words[(cook.height - 1u - point.y) * cook.width + point.x];
        texels[i] = ivec4((uvec4(pixel) >> uvec4(0u, 8u, 16u, 24u)) & 255u);
        minimum = min(minimum, texels[i]);
        maximum = max(maximum, texels[i]);
    }

    // Fit to the actual extreme texels along the channel with the widest spread.
    ivec4 spread = maximum - minimum;
    int axis = 0;
    for (int channel = 1; channel < 4; ++channel)
        if (spread[channel] > spread[axis])
            axis = channel;

    ivec4 low = texels[0];
    ivec4 high = low;
    for (int i = 1; i < 16; ++i)
    {
        if (texels[i][axis] < low[axis])
            low = texels[i];
        if (texels[i][axis] > high[axis])
            high = texels[i];
    }

    int parity = minimum.a == 255 ? 1 : (maximum.a == 0 ? 0 : -1);
    low = quantize(low, parity);
    high = quantize(high, parity);

    ivec4 palette[16];
    for (int index = 0; index < 16; ++index)
        palette[index] = (low * (64 - Weights[index]) + high * Weights[index] + 32) >> 6;

    uint indices[16];
    for (int i = 0; i < 16; ++i)
    {
        int bestError = squaredError(texels[i] - palette[0]);
        indices[i] = 0u;
        for (int index = 1; index < 16; ++index)
        {
            int error = squaredError(texels[i] - palette[index]);
            if (error < bestError)
            {
                bestError = error;
                indices[i] = uint(index);
            }
        }
    }

    // The first texel's anchor index lacks its high bit. Mirror the line when needed.
    if (indices[0] >= 8u)
    {
        ivec4 swap = low;
        low = high;
        high = swap;
        for (int i = 0; i < 16; ++i)
            indices[i] = 15u - indices[i];
    }

    uvec4 block = uvec4(64u, 0u, 0u, 0u);
    uint position = 7u;
    for (int channel = 0; channel < 4; ++channel)
    {
        putBits(block, position, uint(low[channel] >> 1), 7u);
        putBits(block, position, uint(high[channel] >> 1), 7u);
    }
    putBits(block, position, uint(low.r & 1), 1u);
    putBits(block, position, uint(high.r & 1), 1u);
    putBits(block, position, indices[0], 3u);
    for (int i = 1; i < 16; ++i)
        putBits(block, position, indices[i], 4u);

    uint destination = (blockPos.y * grid.x + blockPos.x) * 4u;
    for (uint word = 0u; word < 4u; ++word)
        prismBuffer(cookBuffers, cook.destination).words[destination + word] = block[word];
}
