// Declarations shared by the passes of the traced reflections (std.prism.023): their parameters
// and the layout of the rays they exchange. Inserted after the screen-space declarations
// (`screenspace.glsl`) and before the pass; the trace, which defines TRACED_REFLECTION_TRACE,
// starts with the traced scene (`raytrace.glsl`) and inserts the probe volume (`probes.glsl`)
// between this file and its own.
//
// The trace writes two images at the ray resolution, one ray per texel:
//
//     rays      Rgba32Float   a hit: its world position, then 1; a miss: its direction, then 0;
//                             no ray (the sky, a surface rougher than the traced lobes): -1 in W
//     radiance  Rgba16Float   the light the ray brings back, then 1 when the screen-space
//                             reflections do not cover the ray, 0 when they do
//
// A ray is covered by the screen when its hit is a point the screen shows (inside the image,
// within the screen tracer's thickness of the depth stored there, within its distance) and it
// starts from a surface whose rays the screen traces at all. The resolve then estimates the light
// of the uncovered rays alone, which is what replaces the fallback beside the screen's hits.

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
    float spread;             // Ray texels between the rays the resolve reuses.
    float unused0;
    float unused1;
};

PRISM_BUFFER(TracedReflectionParameterBuffer) { TracedReflectionParameters record; } PRISM_BUFFER_INSTANCE(tracedReflectionParameters);

#define TRACED_REFLECTION_PARAMETERS(index) prismBuffer(tracedReflectionParameters, index).record

// Smallest GGX alpha traced, so that densities stay within half floats in the resolve.
const float TracedMinAlpha = 0.005;

// Returns the texel of the full-resolution image whose ray ray texel `cell` holds in frame
// `frame`: at half resolution, each ray texel takes in turn one texel of its two by two block.
ivec2 tracedSourceTexel(ivec2 cell, uint scale, uint frame, ivec2 last)
{
    ivec2 offset = scale > 1u ? ivec2(frame & 1u, (frame >> 1) & 1u) : ivec2(0);
    return min(cell * int(scale) + offset, last);
}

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
