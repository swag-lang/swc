// What the compute passes of the probe volume share: their push constants, the volume constants
// they read, and the ray results they exchange. Prism.GlobalIllumination builds each compute
// stage from this file, then probes.glsl, then the stage's own file, after the device prelude.
// The trace defines PROBE_TRACES and starts with the traced scene of `raytrace.glsl`, whose push
// constants it shares: the probe's indices are then its pass tables.
//
// The schedule pass lists the probes a frame updates in the schedule buffer, in uvec4 texels:
//
//     0       dispatch of the trace of the probes that trace every ray: rays / 32, probes, 1
//     1       dispatch of the trace of the probes that trace their fixed rays only: 1, probes, 1
//     2       dispatch of the relocation of every listed probe: groups of 32, 1, 1
//     3       dispatch of the blends: one workgroup per probe that traces every ray, 1, 1
//     4       first probe of each sweep of the schedule for the next frame: fresh, changed, others
//     5       probes that trace every ray, probes that trace their fixed rays only
//     6...    the list, four probes per texel: from the first entry, the probes that trace every
//             ray; from the last entry back, the probes that trace their fixed rays only
//
// A slot names a listed probe: the probes that trace every ray first, then the others. The ray
// results hold two texels per traced ray, slot after slot. The first is its radiance, then
// the distance to its hit, negative for the back of a one-sided surface and ProbeMissDistance for
// a miss. The second holds the proxy offset and the RGB share of the radiance that does not come
// from the probes (emission and direct light at a hit, the environment on a miss), or the contact
// normal for a fixed placement ray that starts on a surface. Other fixed rays
// use that second texel for a packed emitter direction and weighted RGB.

#ifndef PRISM_PROBECOMMON_GLSL
#define PRISM_PROBECOMMON_GLSL

#ifdef PROBE_TRACES
#define probePushVolume passTables.x
#define probePushRays   passTables.y
#define probePushData   passTables.z
#define probePushTarget passTables.w
#define probePushCache  passParams.x
#else
PRISM_PUSH_CONSTANTS
{
    uint volume;       // Volume constants (buffer).
    uint rays;         // Ray results (buffer).
    uint data;         // Probe data (buffer), written by the relocation pass.
    uint target;       // Storage image the pass writes, Rgba16Float or Rg16Float.
    uint cache;        // Persistent world-space radiance cache.
    uint maxFull;      // Full trace rows and atlas blend groups.
    uint maxPartial;   // Fixed-ray trace rows.
    uint maxListed;    // Probe slots covered by the relocation groups.
} push;
#define probePushVolume push.volume
#define probePushRays   push.rays
#define probePushData   push.data
#define probePushTarget push.target
#define probePushCache  push.cache
#endif

PRISM_BUFFER(ProbeTexels) { uvec4 texels[]; } PRISM_BUFFER_INSTANCE(probeBuffers);

uvec4 probeVolumeTexel(uint index) { return prismBuffer(probeBuffers, probePushVolume).texels[index]; }
uvec4 probeDataTexel(uint index)   { return prismBuffer(probeBuffers, probePushData).texels[index]; }

vec4 probeSampleAtlas(uint textureIndex, uint samplerIndex, vec2 uv)
{
    return textureLod(prismTexture2D(probeAtlas, textureIndex, samplerIndex), uv, 0.0);
}

const float ProbeMissDistance = 1e27;

#define PROBE_DIRECTION_TABLE
const uint ProbeScheduleHeader = 6u;

uint  probeScheduleBuffer()            { return probeVolumeTexel(16u).x; }
uvec4 probeScheduleTexel(uint index)   { return prismBuffer(probeBuffers, probeScheduleBuffer()).texels[index]; }

uint probeDirectionBase()
{
    uvec4 counts = probeVolumeTexel(0u);
    return ProbeScheduleHeader + (counts.x * counts.y * counts.z * counts.w + 3u) / 4u;
}

// Returns the probes of this frame that trace every ray, then those that trace their fixed rays only.
uvec2 probeListed() { return probeScheduleTexel(5u).xy; }

// Returns the list entry of slot `slot` of this frame's update, out of `probes` entries.
uint probeEntryOfSlot(uint slot, uint probes)
{
    uint full = probeListed().x;
    return slot < full ? slot : probes - 1u - (slot - full);
}

// Returns the probe that slot `slot` of this frame's update names.
uint probeOfSlot(uint slot)
{
    uvec4 counts = probeVolumeTexel(0u);
    uint  entry  = probeEntryOfSlot(slot, counts.x * counts.y * counts.z * counts.w);
    return probeScheduleTexel(ProbeScheduleHeader + entry / 4u)[entry % 4u];
}

// Returns the first ray result of slot `slot`: the probes that trace every ray come first.
uint probeRayBase(uint slot)
{
    uvec4 rays = probeVolumeTexel(1u);
    uint  full = probeListed().x;
    return slot < full ? slot * rays.x : full * rays.x + (slot - full) * rays.y;
}

// Returns what ray `ray` of slot `slot` brought back: the radiance, then the distance of its hit,
// negative toward a back face. Each ray has two texels: this result, then the offset and emitted radiance of the hit.
vec4 probeRayResult(uint slot, uint ray)
{
    return uintBitsToFloat(prismBuffer(probeBuffers, probePushRays).texels[(probeRayBase(slot) + ray) * 2u]);
}

// Geometric error of the proxy in x, and in yzw the radiance that does not come from the probes or
// the placement contact normal.
vec4 probeRaySurface(uint slot, uint ray)
{
    return uintBitsToFloat(prismBuffer(probeBuffers, probePushRays).texels[(probeRayBase(slot) + ray) * 2u + 1u]);
}

#endif
