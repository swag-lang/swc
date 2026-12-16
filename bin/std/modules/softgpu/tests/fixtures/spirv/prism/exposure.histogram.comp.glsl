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


// Counts the texels of the half-resolution post source by log2 luminance into the 64 bins of
// the exposure histogram: bin zero for black, bins 1 to 63 spread evenly over the metered range.
// Center and highlight weights use fixed-point counts. Each workgroup counts in shared memory
// first, then adds its counts to the buffer.
// Each invocation visits one texel in each quadrant of a 16 by 16 tile.
layout(local_size_x = 8, local_size_y = 8) in;

PRISM_PUSH_CONSTANTS
{
    uvec4 tables;     // Histogram buffer, source texture and nearest sampler entries.
    ivec4 size;       // Width and height of the source.
    vec4  range;      // Lowest log2 luminance, range in stops, base weight and center/highlight weight.
};

PRISM_BUFFER(Histogram) { uint bins[]; } PRISM_BUFFER_INSTANCE(histograms);

const uint BinCount = 64u;
const uint PartitionCount = 4u;

// Interleaved lanes use independent counters for frequently hit bins.
shared uint counts[BinCount * PartitionCount];

void addTexel(ivec2 texel, uint lanePartition)
{
    if (any(greaterThanEqual(texel, size.xy)))
        return;

    vec3 color      = texelFetch(prismTexture2D(none, tables.y, tables.z), texel, 0).rgb;
    float luminance = dot(color, vec3(0.2126, 0.7152, 0.0722));
    uint bin        = 0u;
    float highlight = 0.0;
    if (luminance > 0.0)
    {
        float logLuminance = log2(luminance);
        float t = clamp((logLuminance - range.x) / range.y, 0.0, 1.0);
        bin     = min(uint(t * 63.0), 62u) + 1u;
        float h = clamp((logLuminance - log2(0.18)) / (log2(4.0) - log2(0.18)), 0.0, 1.0);
        highlight = h * h * (3.0 - 2.0 * h);
    }

    vec2 centered = (vec2(texel) + 0.5) / vec2(size.xy) * 2.0 - 1.0;
    float radialSquared = dot(centered, centered) * 0.5;
    float c = clamp((radialSquared - 0.0225) / 0.70, 0.0, 1.0);
    float center = 1.0 - c * c * (3.0 - 2.0 * c);
    uint weight = uint(range.z) + uint(center * range.w + 0.5) + uint(highlight * range.w + 0.5);
    atomicAdd(counts[bin * PartitionCount + lanePartition], weight);
}

void main()
{
    uint local = gl_LocalInvocationIndex;
    uint lanePartition = local % PartitionCount;
    for (uint index = local; index < BinCount * PartitionCount; index += BinCount)
        counts[index] = 0u;
    barrier();

    ivec2 texel = ivec2(gl_WorkGroupID.xy) * 16 + ivec2(gl_LocalInvocationID.xy);
    addTexel(texel, lanePartition);
    addTexel(texel + ivec2(8, 0), lanePartition);
    addTexel(texel + ivec2(0, 8), lanePartition);
    addTexel(texel + ivec2(8, 8), lanePartition);

    barrier();
    uint count = 0u;
    for (uint index = 0u; index < PartitionCount; ++index)
        count += counts[local * PartitionCount + index];
    if (count != 0u)
        atomicAdd(prismBuffer(histograms, tables.x).bins[local], count);
}
