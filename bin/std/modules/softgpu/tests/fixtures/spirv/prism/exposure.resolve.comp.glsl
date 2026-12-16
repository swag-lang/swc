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


// Turns the exposure histogram into the exposure of the frame, then clears the histogram for the
// next frame. Mirrors `AutoExposure.meter` and `AutoExposure.adapt` of the renderer, which test it.
layout(local_size_x = 64) in;

PRISM_PUSH_CONSTANTS
{
    uvec4 tables;     // Histogram and state buffer entries, then 1 to take the metered value at once.
    vec4  range;      // Lowest log2 luminance, width of the range in stops, manual exposure scale, compensation.
    vec4  limits;     // Lowest and highest EV100, share of the change applied this frame, low percentile.
    vec4  extra;      // High percentile.
};

PRISM_BUFFER(Histogram) { uint bins[]; } PRISM_BUFFER_INSTANCE(histograms);
PRISM_BUFFER(ExposureState) { vec4 state; } PRISM_BUFFER_INSTANCE(exposureStates);    // EV100, factor on exposed radiance, global log average.

shared uint counts[64];

void main()
{
    uint index    = gl_LocalInvocationIndex;
    counts[index] = prismBuffer(histograms, tables.x).bins[index];
    prismBuffer(histograms, tables.x).bins[index] = 0u;
    barrier();
    if (index != 0u)
        return;

    float total = 0.0;
    for (uint i = 1u; i < 64u; i++)
        total += float(counts[i]);

    vec4 state = prismBuffer(exposureStates, tables.y).state;
    float ev   = state.x;
    float average = state.z;
    if (total > 0.0)
    {
        float low  = total * limits.w;
        float high = total * extra.x;
        float seen = 0.0;
        float sumWeight = 0.0;
        float sumLog    = 0.0;
        for (uint i = 1u; i < 64u; i++)
        {
            float count  = float(counts[i]);
            float weight = clamp(seen + count, low, high) - clamp(seen, low, high);
            sumWeight += weight;
            sumLog    += weight * (range.x + (float(i) - 0.5) / 63.0 * range.y);
            seen      += count;
        }

        // The histogram holds exposed luminance: remove the manual scale, then the saturation
        // based EV100 of the average, log2(L * 100 / 12.5).
        average = sumWeight > 0.0 ? sumLog / sumWeight : range.x;
        float target  = clamp(average - log2(range.z) + 3.0, limits.x, limits.y) - range.w;
        ev = tables.z != 0u ? target : ev + (target - ev) * limits.z;
    }

    float scale = 1.0 / (1.2 * exp2(ev));
    prismBuffer(exposureStates, tables.y).state = vec4(ev, scale / range.z, average, 0.0);
}
