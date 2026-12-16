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
#define PRISM_STORAGE_TEXTURES 1
#define PRISM_IMAGE(format, type, name) layout(set = 0, binding = 3, format) uniform type name[]
#define prismImage(name, index) name[nonuniformEXT(index)]

#define LIGHT_CLUSTERS_OFFSETS
// Builds the cluster lists of a Prism.LightGrid on the GPU, into the light data that lights.glsl
// reads: the same lists as the CPU build of lighting/lightgrid.swg, its reference.
//
// The CPU bounds each local light by a sphere and a plane in view space, bins it into the depth
// slices it crosses and clips it to a rectangle of screen tiles in each one; these inputs follow
// the index list in the light data. Three passes then fill the cluster table and the index list:
//
// - LIGHT_CLUSTERS_COUNT: one invocation per cluster tests the lights of its slice whose
//   rectangle holds its tile against its box, and stores how many reach it;
// - LIGHT_CLUSTERS_OFFSETS: one work group turns the counts into the first entry of each
//   cluster, in cluster order;
// - LIGHT_CLUSTERS_LIST: the invocations of the first pass test the same lights again and write
//   their indices from that entry.
//
// Within a cluster, lights keep the order of the slice, which is the order of their GPU indices,
// as on the CPU. The tests repeat the arithmetic of LightGrid.fillSlice operation for operation,
// `precise` so that the compiler fuses no multiply with an add: every product and sum is rounded
// once, as IEEE 754 requires of both sides, and the lists match those of the CPU but for a light
// whose sphere or plane touches a cluster box to within a rounding of a fused multiply-add the
// CPU compiler may use.
//
// Words of the build inputs, from push.inputWord:
// - per slice: near and far view depth, first pair and pair count;
// - per slice: the view-space X bounds of each tile column, then the Y bounds of each tile row;
// - per local light: the center and radius of its sphere, its plane (zero for none) and its GPU
//   light index;
// - per pair: a local light and its tile rectangle, its first and last column and row by bytes.

PRISM_PUSH_CONSTANTS
{
    uint lightData;     // Entry of the light data in the buffer table.
    uint inputWord;     // Word of the light data where the build inputs start.
    uint boundCount;    // Local lights with a bound.
    uint unused;
} push;

PRISM_BUFFER(LightWords) { uint words[]; } PRISM_BUFFER_INSTANCE(prismLightWordBuffers);

uint lightWord(uint index)
{
    return prismBuffer(prismLightWordBuffers, push.lightData).words[index];
}

float lightFloat(uint index)
{
    return uintBitsToFloat(lightWord(index));
}

void setLightWord(uint index, uint value)
{
    prismBuffer(prismLightWordBuffers, push.lightData).words[index] = value;
}

// The header: tiles across and down and slices in texel 2, the first texel of the clusters and of
// the light indices in texel 3.
uint clusterTotal()  { return lightWord(8u) * lightWord(9u) * lightWord(10u); }
uint clustersWord()  { return lightWord(14u) * 4u; }
uint indicesWord()   { return lightWord(15u) * 4u; }

#if defined(LIGHT_CLUSTERS_COUNT) || defined(LIGHT_CLUSTERS_LIST)

layout(local_size_x = 64) in;

void main()
{
    uint tilesX  = lightWord(8u);
    uint tilesY  = lightWord(9u);
    uint slices  = lightWord(10u);
    uint tiles   = tilesX * tilesY;
    uint cluster = gl_GlobalInvocationID.x;
    if (cluster >= tiles * slices)
        return;

    uint slice = cluster / tiles;
    uint tile  = cluster - slice * tiles;
    uint x     = tile % tilesX;
    uint y     = tile / tilesX;

    uint  sliceWord = push.inputWord + slice * 4u;
    float near      = lightFloat(sliceWord);
    float far       = lightFloat(sliceWord + 1u);
    uint  firstPair = lightWord(sliceWord + 2u);
    uint  pairCount = lightWord(sliceWord + 3u);

    uint  edgeWord = push.inputWord + slices * 4u + slice * (tilesX + tilesY) * 2u;
    float minX     = lightFloat(edgeWord + x * 2u);
    float maxX     = lightFloat(edgeWord + x * 2u + 1u);
    float minY     = lightFloat(edgeWord + (tilesX + y) * 2u);
    float maxY     = lightFloat(edgeWord + (tilesX + y) * 2u + 1u);

    uint boundsWord  = push.inputWord + slices * 4u + slices * (tilesX + tilesY) * 2u;
    uint pairsWord   = boundsWord + push.boundCount * 9u;
    uint clusterWord = clustersWord() + cluster * 2u;
#ifdef LIGHT_CLUSTERS_LIST
    uint entry = indicesWord() + lightWord(clusterWord);
#endif

    uint hits = 0u;
    for (uint pair = firstPair; pair < firstPair + pairCount; pair++)
    {
        uint rect = lightWord(pairsWord + pair * 2u + 1u);
        if (x < (rect & 0xFFu) || x > ((rect >> 8) & 0xFFu) || y < ((rect >> 16) & 0xFFu) || y > (rect >> 24))
            continue;

        uint  bound = boundsWord + lightWord(pairsWord + pair * 2u) * 9u;
        vec3  c     = vec3(lightFloat(bound), lightFloat(bound + 1u), lightFloat(bound + 2u));
        float r     = lightFloat(bound + 3u);
        vec4  plane = vec4(lightFloat(bound + 4u), lightFloat(bound + 5u), lightFloat(bound + 6u), lightFloat(bound + 7u));

        // The distance from the sphere's center to the cluster's box.
        precise float dz         = max(max(near - c.z, c.z - far), 0.0);
        precise float dzSquared  = dz * dz;
        precise float radiusSq   = r * r;
        precise float dy         = max(max(minY - c.y, c.y - maxY), 0.0);
        precise float dySq       = dy * dy;
        precise float dx         = max(max(minX - c.x, c.x - maxX), 0.0);
        precise float distanceSq = dx * dx + dySq + dzSquared;
        if (distanceSq > radiusSq)
            continue;

        // The corner of the box farthest along the plane normal is behind it.
        if (plane.x != 0.0 || plane.y != 0.0 || plane.z != 0.0 || plane.w != 0.0)
        {
            float depthEdge = plane.z > 0.0 ? far : near;
            precise float front = (plane.x > 0.0 ? maxX : minX) * plane.x +
                                  (plane.y > 0.0 ? maxY : minY) * plane.y +
                                  depthEdge * plane.z + plane.w;
            if (front < 0.0)
                continue;
        }

#ifdef LIGHT_CLUSTERS_LIST
        setLightWord(entry + hits, lightWord(bound + 8u));
#endif
        hits++;
    }

#ifdef LIGHT_CLUSTERS_COUNT
    setLightWord(clusterWord + 1u, hits);
#endif
}

#endif

#ifdef LIGHT_CLUSTERS_OFFSETS

layout(local_size_x = 256) in;

shared uint lightClusterRuns[256];

void main()
{
    uint total    = clusterTotal();
    uint clusters = clustersWord();
    uint lane     = gl_LocalInvocationIndex;
    uint share    = (total + 255u) / 256u;
    uint first    = min(lane * share, total);
    uint end      = min(first + share, total);

    uint sum = 0u;
    for (uint cluster = first; cluster < end; cluster++)
        sum += lightWord(clusters + cluster * 2u + 1u);

    lightClusterRuns[lane] = sum;
    memoryBarrierShared();
    barrier();
    if (lane == 0u)
    {
        uint run = 0u;
        for (uint i = 0u; i < 256u; i++)
        {
            uint count = lightClusterRuns[i];
            lightClusterRuns[i] = run;
            run += count;
        }
    }

    memoryBarrierShared();
    barrier();
    uint run = lightClusterRuns[lane];
    for (uint cluster = first; cluster < end; cluster++)
    {
        setLightWord(clusters + cluster * 2u, run);
        run += lightWord(clusters + cluster * 2u + 1u);
    }
}

#endif
