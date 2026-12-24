// Fixed-capacity hash table shared by the probe trace and cache update passes. Each entry is two
// uvec4 values: signed world-cell coordinates plus a publication state, then fixed-point radiance
// sums plus a sample count.

#ifndef PRISM_RADIANCE_CACHE_GLSL
#define PRISM_RADIANCE_CACHE_GLSL

const uint RadianceCacheCapacity = 4096u;
const uint RadianceCacheEmpty    = 0u;
const uint RadianceCacheLocked   = 1u;
const uint RadianceCacheReady    = 2u; // Plus the last publication frame.
const uint RadianceCacheLifetime = 64u;
const uint RadianceCacheSamples  = 4096u;
const uint RadianceCacheProbeLimit = 16u;
const float RadianceCacheScale   = 256.0;

PRISM_BUFFER(RadianceCacheEntries) { coherent uvec4 texels[]; } PRISM_BUFFER_INSTANCE(radianceCacheBuffers);

ivec3 radianceCacheCell(vec3 position)
{
    return ivec3(floor(position * 2.0));
}

uint radianceCacheHash(ivec3 cell)
{
    uvec3 value = uvec3(cell) * uvec3(73856093u, 19349663u, 83492791u);
    uint result = value.x ^ value.y ^ value.z;
    result ^= result >> 16u;
    result *= 2246822519u;
    result ^= result >> 13u;
    return result;
}

uint radianceCacheFirst(uint frame)
{
    uint edited = max(probeVolumeTexel(16u).y, probeVolumeTexel(4u).w);
    return RadianceCacheReady + max(edited, frame - min(frame, RadianceCacheLifetime));
}

bool radianceCacheLookup(uint table, ivec3 cell, out vec3 radiance)
{
    radiance = vec3(0.0);
    uint base = radianceCacheHash(cell) & (RadianceCacheCapacity - 1u);
    for (uint offset = 0u; offset < RadianceCacheProbeLimit; offset++)
    {
        uint slot = (base + offset) & (RadianceCacheCapacity - 1u);
        uvec4 address = prismBuffer(radianceCacheBuffers, table).texels[slot * 2u];
        if (address.w == RadianceCacheEmpty)
            return false;
        if (address.w < radianceCacheFirst(probeVolumeTexel(1u).w))
            continue;
        if (all(equal(ivec3(address.xyz), cell)))
        {
            uvec4 value = prismBuffer(radianceCacheBuffers, table).texels[slot * 2u + 1u];
            if (value.w == 0u)
                return false;
            radiance = vec3(value.xyz) / (RadianceCacheScale * float(value.w));
            return true;
        }
    }

    return false;
}

// Claim a matching entry, an empty slot or the oldest entry in a full
// window. Never spin on a writer that may be executing in the same wave.
void radianceCacheUpdate(uint table, ivec3 cell, uvec4 observation)
{
    uint frame = probeVolumeTexel(1u).w;
    uint stamp = RadianceCacheReady + frame;
    uint first = radianceCacheFirst(frame);
    uint base = radianceCacheHash(cell) & (RadianceCacheCapacity - 1u);
    uint candidate = 0u;
    uint previous = stamp;
    bool matched = false;
    for (uint offset = 0u; offset < RadianceCacheProbeLimit; ++offset)
    {
        uint address = ((base + offset) & (RadianceCacheCapacity - 1u)) * 2u;
        uint state = atomicAdd(prismBuffer(radianceCacheBuffers, table).texels[address].w, 0u);
        if (state == RadianceCacheLocked)
            return;
        if (state >= first && all(equal(ivec3(prismBuffer(radianceCacheBuffers, table).texels[address].xyz), cell)))
        {
            matched = true;
            candidate = address;
            previous = state;
            break;
        }
        if (state < previous)
        {
            candidate = address;
            previous = state;
        }
        if (state == RadianceCacheEmpty)
            break;
    }
    if (!matched && previous == stamp)
        return;
    if (atomicCompSwap(prismBuffer(radianceCacheBuffers, table).texels[candidate].w, previous, RadianceCacheLocked) != previous)
        return;
    uvec4 value = uvec4(0u);
    if (matched)
    {
        value = prismBuffer(radianceCacheBuffers, table).texels[candidate + 1u];
        if (value.w >= RadianceCacheSamples)
            value /= 2u;
    }
    else
        prismBuffer(radianceCacheBuffers, table).texels[candidate].xyz = uvec3(cell);
    prismBuffer(radianceCacheBuffers, table).texels[candidate + 1u] = value + observation;
    memoryBarrierBuffer();
    atomicExchange(prismBuffer(radianceCacheBuffers, table).texels[candidate].w, stamp);
}

// Both writers use 64 lanes. Even misses reach the barriers. A local
// hash collision between distinct keys falls back to a separate update.
shared uint cacheOwners[64];
shared ivec3 cacheKeys[64];
shared uvec4 cacheSums[64];
bool cacheHit = false;
ivec3 cacheCell = ivec3(0);
vec3 cacheLight = vec3(0.0);

void radianceCachePublish(uint table)
{
    uint lane = gl_LocalInvocationIndex;
    uint bin = radianceCacheHash(cacheCell) & 63u;
    cacheOwners[lane] = 64u;
    cacheKeys[lane] = cacheCell;
    cacheSums[lane] = uvec4(0u);
    barrier();
    if (cacheHit)
        atomicMin(cacheOwners[bin], lane);
    barrier();
    uint owner = cacheOwners[bin];
    // A dim sample rounds up as often as its fraction asks, so that its mean survives the sums.
    uint seed = radianceCacheHash(ivec3(gl_GlobalInvocationID.xy, probeVolumeTexel(1u).w));
    vec3 dither = vec3(uvec3(seed, seed >> 10u, seed >> 20u) & 1023u) / 1024.0;
    uvec3 fixedLight = uvec3(clamp(cacheLight, vec3(0.0), vec3(64.0)) * RadianceCacheScale + dither);
    bool joined = cacheHit && all(equal(cacheKeys[min(owner, 63u)], cacheCell));
    if (joined)
    {
        atomicAdd(cacheSums[bin].x, fixedLight.x);
        atomicAdd(cacheSums[bin].y, fixedLight.y);
        atomicAdd(cacheSums[bin].z, fixedLight.z);
        atomicAdd(cacheSums[bin].w, 1u);
    }
    barrier();
    if (cacheHit && (!joined || owner == lane))
        radianceCacheUpdate(table, cacheCell, joined ? cacheSums[bin] : uvec4(fixedLight, 1u));
}

#endif
