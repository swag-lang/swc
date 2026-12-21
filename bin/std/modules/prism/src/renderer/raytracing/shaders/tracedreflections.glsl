// Declarations shared by the passes of the traced reflections (std.prism.023): their parameters
// and the layout of the rays they exchange. Inserted after the screen-space declarations
// (`screenspace.glsl`) and before the pass; the trace, which defines TRACED_REFLECTION_TRACE,
// starts with the traced scene (`raytrace.glsl`) and inserts the probe volume (`probes.glsl`)
// between this file and its own.
//
// The trace writes two images at the ray resolution, one ray per texel:
//
//     rays      Rgba32Float   a hit: its world position, then 1; a miss: its direction, then 0;
//                             no ray (the sky, a surface rougher than the traced lobes): -1 in W;
//                             a surface whose reflection the probes give: -2 in W
//     radiance  Rgba16Float   the light the ray brings back from either screen or scene.

// Parameters of the passes, one record of a storage buffer, in std430 layout.
struct TracedReflectionParameters
{
    uvec2 raySize;            // Texels of the rays.
    uint  scale;              // Full-resolution texels per ray texel along each axis: 1 or 2.
    uint  samples;            // Rays of neighboring texels the resolve reuses, from 1 to 8.
    float maxRoughness;       // Roughest perceptual roughness that traces rays.
    float screenRoughness;    // Roughest that keeps the screen-space hits; negative when the frame has none.
    float distance;           // Longest traced ray, in world units.
    float screenDistance;     // Longest screen-space ray.
    float screenThickness;    // Depth behind a surface the screen tracer counts as a hit, relative to its depth.
    float roughnessFade;     // Width of the transition to the probe reflection.
    uint  iterations;        // Maximum steps of a screen-space ray.
    float minWeight;         // Neighbor weight floor relative to the center sample.
};

PRISM_BUFFER(TracedReflectionParameterBuffer) { TracedReflectionParameters record; } PRISM_BUFFER_INSTANCE(tracedReflectionParameters);

#define TRACED_REFLECTION_PARAMETERS(index) prismBuffer(tracedReflectionParameters, index).record

// Indirect compute arguments precede the compact list of scene rays.
struct ReflectionMiss
{
    vec3 direction;
    uint cell;
};

PRISM_BUFFER(ReflectionMissBuffer)
{
    uint groupsX;
    uint groupsY;
    uint groupsZ;
    uint count;
    ReflectionMiss rays[];
} PRISM_BUFFER_INSTANCE(reflectionMissBuffers);

// Smallest GGX alpha traced, so that densities stay within half floats in the resolve.
const float TracedMinAlpha = 0.005;

// Share of a reflection that the probes must give for its ray to be left out.
const float TracedProbeShare = 0.99;

#ifdef TRACED_REFLECTION_TRACE
// The trace reads the probe volume for the further bounces of its hits, through what probes.glsl,
// inserted next, asks of the stage: the volume constants, named by the trace's push constants, the
// probe data, named by the constants, and the atlases.
PRISM_BUFFER(TracedProbeTexels) { uvec4 texels[]; } PRISM_BUFFER_INSTANCE(tracedProbeBuffers);

uvec4 probeVolumeTexel(uint index) { return prismBuffer(tracedProbeBuffers, passParams.z).texels[index]; }
uvec4 probeDataTexel(uint index)   { return prismBuffer(tracedProbeBuffers, probeVolumeTexel(2u).w).texels[index]; }

vec4 probeSampleAtlas(uint textureIndex, uint samplerIndex, vec2 uv)
{
    return textureLod(prismTexture2D(probeAtlas, textureIndex, samplerIndex), uv, 0.0);
}
#endif
