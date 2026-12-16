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


// One step of the bloom chain of Jimenez 2014, on levels stored one after the other in a storage
// buffer of RGBA float texels. A downsample halves a level with the 13-tap filter; an upsample
// adds the next coarser upsampled level, widened by a 3x3 tent, to a level. Both filters keep the
// average of what they read, so the sum of the upsampled levels divided by their count keeps the
// energy of the frame. Level zero is the half-resolution source texture, read through the tables.
layout(local_size_x = 8, local_size_y = 8) in;

PRISM_PUSH_CONSTANTS
{
    uvec4 tables;      // Chain buffer, source texture and linear sampler entries; 0 downsample, 1 upsample.
    ivec4 sizes;       // Width and height of the level read, then of the level written.
    uvec4 offsets;     // First texel of the level read, of the level written, and of the level added.
};

PRISM_BUFFER(BloomChain) { vec4 texels[]; } PRISM_BUFFER_INSTANCE(bloomChains);

// Offset that names the source texture instead of a level of the chain.
const uint SourceTexture = 0xffffffffu;

vec3 fetchLevel(uint offset, ivec2 size, ivec2 texel)
{
    texel = clamp(texel, ivec2(0), size - 1);
    if (offset == SourceTexture)
        return texelFetch(prismTexture2D(none, tables.y, tables.z), texel, 0).rgb;
    return prismBuffer(bloomChains, tables.x).texels[offset + uint(texel.y * size.x + texel.x)].rgb;
}

// Average of the 2x2 texels around the texel corner `corner`.
vec3 box(ivec2 corner)
{
    ivec2 size = sizes.xy;
    if (offsets.x == SourceTexture)
        return textureLod(prismTexture2D(none, tables.y, tables.z), vec2(corner) / vec2(size), 0.0).rgb;

    return (fetchLevel(offsets.x, size, corner + ivec2(-1, -1)) + fetchLevel(offsets.x, size, corner + ivec2(0, -1)) +
            fetchLevel(offsets.x, size, corner + ivec2(-1, 0)) + fetchLevel(offsets.x, size, corner)) * 0.25;
}

vec3 downsample(ivec2 texel)
{
    ivec2 c = texel * 2 + 1;
    vec3 result = box(c) * 0.125;
    result += (box(c + ivec2(-2, -2)) + box(c + ivec2(2, -2)) + box(c + ivec2(-2, 2)) + box(c + ivec2(2, 2))) * 0.03125;
    result += (box(c + ivec2(0, -2)) + box(c + ivec2(-2, 0)) + box(c + ivec2(2, 0)) + box(c + ivec2(0, 2))) * 0.0625;
    result += (box(c + ivec2(-1, -1)) + box(c + ivec2(1, -1)) + box(c + ivec2(-1, 1)) + box(c + ivec2(1, 1))) * 0.125;
    return result;
}

// Fold the three bilinear taps of one tent axis into the weights of the three
// distinct source texels they cover. The step is at most half a source texel,
// including for odd output sizes. The center weight preserves a constant image.
vec3 tentWeights(float delta, float stepSize)
{
    vec2 d = vec2(-delta, delta);
    vec2 sides = (max(d - stepSize, 0.0) + 2.0 * max(d, 0.0) + max(d + stepSize, 0.0)) * 0.25;
    return vec3(sides.x, 1.0 - sides.x - sides.y, sides.y);
}

// Eight consecutive output centers span at most 3.5 coarse texels. Their
// bases cover at most five texels, plus one tap at each end of the tent.
const int TileSize = 7;
shared vec3 tile[TileSize][TileSize];

vec3 upsample(ivec2 texel, vec2 scale, ivec2 firstBase)
{
    vec2 center = (vec2(texel) + 0.5) * scale;
    ivec2 base  = ivec2(floor(center));
    vec2 delta  = center - vec2(base) - 0.5;
    vec3 wx     = tentWeights(delta.x, scale.x);
    vec3 wy     = tentWeights(delta.y, scale.y);
    vec3 tent   = vec3(0.0);
    for (int y = 0; y < 3; ++y)
    {
        vec3 row = vec3(0.0);
        for (int x = 0; x < 3; ++x)
            row += tile[base.y - firstBase.y + y][base.x - firstBase.x + x] * wx[x];
        tent += row * wy[y];
    }

    return tent + fetchLevel(offsets.z, sizes.zw, texel);
}

void main()
{
    ivec2 texel = ivec2(gl_GlobalInvocationID.xy);
    vec3 result;
    if (tables.w == 0u)
    {
        if (any(greaterThanEqual(texel, sizes.zw)))
            return;
        result = downsample(texel);
    }
    else
    {
        vec2 scale = vec2(sizes.xy) / vec2(sizes.zw);
        ivec2 local = ivec2(gl_LocalInvocationID.xy);
        ivec2 firstBase = ivec2(floor((vec2(texel - local) + 0.5) * scale));
        if (all(lessThan(local, ivec2(TileSize))))
            tile[local.y][local.x] = fetchLevel(offsets.x, sizes.xy, firstBase + local - 1);
        barrier();

        if (any(greaterThanEqual(texel, sizes.zw)))
            return;
        result = upsample(texel, scale, firstBase);
    }

    prismBuffer(bloomChains, tables.x).texels[offsets.y + uint(texel.y * sizes.z + texel.x)] = vec4(result, 1.0);
}
