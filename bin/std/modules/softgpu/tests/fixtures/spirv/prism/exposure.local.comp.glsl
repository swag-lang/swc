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


// Builds a coarse edge-preserving log-luminance map. The bilateral range term prevents bright
// and dark regions from averaging across their boundary; the output shader uses the stored center
// luminance again when it upsamples the map.
layout(local_size_x = 8, local_size_y = 8) in;

PRISM_PUSH_CONSTANTS
{
    uvec4 tables;      // Local map buffer, source texture and nearest sampler entries.
    ivec4 sizes;       // Source width and height, then local map width and height.
    vec4  parameters;  // Local map spacing in source pixels, then bilateral range strength.
};

PRISM_BUFFER(LocalExposure) { vec4 cells[]; } PRISM_BUFFER_INSTANCE(localExposureMaps);

const float SpatialWeight[5] = float[5](1.0, 0.84089642, 0.5, 0.21022410, 0.0625);
const int Radius = 4;
const int GroupSize = int(gl_WorkGroupSize.x);
const int TileSize = GroupSize + 2 * Radius;
shared float luminanceTile[TileSize][TileSize];

float logLuminance(ivec2 texel)
{
    vec3 color = texelFetch(prismTexture2D(none, tables.y, tables.z), texel, 0).rgb;
    float luminance = dot(color, vec3(0.2126, 0.7152, 0.0722));
    return log2(max(luminance, 1e-6));
}

// Separate call sites let the compiler remove the sample-source choice from the tap loop.
vec2 filterExposure(ivec2 center, ivec2 last, int stepSize, ivec2 tileCenter, bool tiled)
{
    float centerLog = tiled ? luminanceTile[tileCenter.y][tileCenter.x] : logLuminance(center);
    float sum = 0.0;
    float total = 0.0;

    for (int y = -Radius; y <= Radius; ++y)
    {
        for (int x = -Radius; x <= Radius; ++x)
        {
            float sampleLog;
            if (tiled)
                sampleLog = luminanceTile[tileCenter.y + y][tileCenter.x + x];
            else
                sampleLog = logLuminance(clamp(center + ivec2(x, y) * stepSize, ivec2(0), last));
            float spatial = SpatialWeight[abs(x)] * SpatialWeight[abs(y)];
            float range = exp2(-abs(sampleLog - centerLog) * parameters.y);
            float weight = spatial * range;
            sum += sampleLog * weight;
            total += weight;
        }
    }

    return vec2(centerLog, sum / max(total, 1e-6));
}

void main()
{
    ivec2 cell = ivec2(gl_GlobalInvocationID.xy);
    ivec2 local = ivec2(gl_LocalInvocationID.xy);
    int stepSize = int(parameters.x);
    ivec2 last = sizes.xy - 1;

    ivec2 groupOrigin = ivec2(gl_WorkGroupID.xy) * GroupSize;
    ivec2 cells = min(ivec2(GroupSize), sizes.zw - groupOrigin);

    // Adjacent cells share their bilateral samples. Small partial groups use direct sampling
    // to avoid loading a halo and synchronizing for just a few active lanes.
    bool useTile = cells.x * cells.y >= 32;
    if (useTile)
    {
        ivec2 tileOrigin = (groupOrigin - Radius) * stepSize + ivec2(stepSize / 2);
        ivec2 tileExtent = cells + 2 * Radius;
        for (int y = local.y; y < tileExtent.y; y += GroupSize)
        {
            for (int x = local.x; x < tileExtent.x; x += GroupSize)
            {
                ivec2 texel = clamp(tileOrigin + ivec2(x, y) * stepSize, ivec2(0), last);
                luminanceTile[y][x] = logLuminance(texel);
            }
        }
        barrier();
    }

    if (any(greaterThanEqual(cell, sizes.zw)))
        return;

    // When the last cell's center is clipped, its taps are offset from the tile grid.
    ivec2 nominalCenter = cell * stepSize + ivec2(stepSize / 2);
    ivec2 center = min(nominalCenter, last);
    bool onGrid = useTile && all(equal(center, nominalCenter));
    ivec2 tileCenter = local + Radius;
    vec2 exposure;
    if (onGrid)
        exposure = filterExposure(center, last, stepSize, tileCenter, true);
    else
        exposure = filterExposure(center, last, stepSize, tileCenter, false);

    uint index = uint(cell.y * sizes.z + cell.x);
    prismBuffer(localExposureMaps, tables.x).cells[index] = vec4(exposure, 0.0, 0.0);
}
