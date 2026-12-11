// What the compute passes of the probe volume share: their push constants, the volume and scene
// constants they read, and the ray results they exchange. Include after bindless.glsl.
//
// The ray results hold one texel per traced ray, probe after probe of the update: the radiance
// the ray brings back, then the distance to its hit, negative for the back of a one-sided surface
// and ProbeMissDistance for a miss.

#ifndef PRISM_PROBECOMMON_GLSL
#define PRISM_PROBECOMMON_GLSL

PRISM_PUSH_CONSTANTS
{
    uint volume;       // Volume constants (buffer).
    uint rays;         // Ray results (buffer).
    uint data;         // Probe data (buffer), written by the relocation pass.
    uint target;       // Storage image the pass writes, Rgba16Float or Rg16Float.
} push;

uvec4 probeVolumeTexel(uint index) { return prismTexels[nonuniformEXT(push.volume)].texels[index]; }
uvec4 probeDataTexel(uint index)   { return prismTexels[nonuniformEXT(push.data)].texels[index]; }

vec4 probeSampleAtlas(uint textureIndex, uint samplerIndex, vec2 uv)
{
    return prismSampleLod(textureIndex, samplerIndex, uv, 0.0);
}

const float ProbeMissDistance = 1e27;

vec4 probeRayResult(uint slot, uint ray)
{
    return uintBitsToFloat(prismTexels[nonuniformEXT(push.rays)].texels[slot * probeVolumeTexel(1u).x + ray]);
}

// Returns the probe that slot `slot` of this frame's update names.
uint probeOfSlot(uint slot)
{
    uvec4 counts = probeVolumeTexel(0u);
    uvec4 rays   = probeVolumeTexel(1u);
    return (rays.z + slot) % (counts.x * counts.y * counts.z * counts.w);
}

#endif
