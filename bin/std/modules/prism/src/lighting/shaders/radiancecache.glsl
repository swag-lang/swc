// Fixed-capacity hash table shared by the probe trace and cache update passes. Each entry is two
// uvec4 values: signed world-cell coordinates plus a publication state, then fixed-point radiance
// sums plus a sample count.

#ifndef PRISM_RADIANCE_CACHE_GLSL
#define PRISM_RADIANCE_CACHE_GLSL

const uint RadianceCacheCapacity = 4096u;
const uint RadianceCacheEmpty    = 0u;
const uint RadianceCacheLocked   = 1u;
const uint RadianceCacheReady    = 2u;
const uint RadianceCacheSamples  = 4096u;
const uint RadianceCacheProbeLimit = 16u;
const float RadianceCacheScale   = 256.0;

PRISM_BUFFER(RadianceCacheEntries) { uvec4 texels[]; } PRISM_BUFFER_INSTANCE(radianceCacheBuffers);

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

uint radianceCacheSlot(ivec3 cell, uint offset)
{
    return (radianceCacheHash(cell) + offset) & (RadianceCacheCapacity - 1u);
}

bool radianceCacheLookup(uint table, ivec3 cell, out vec3 radiance)
{
    radiance = vec3(0.0);
    for (uint offset = 0u; offset < RadianceCacheProbeLimit; offset++)
    {
        uint slot = radianceCacheSlot(cell, offset);
        uvec4 address = prismBuffer(radianceCacheBuffers, table).texels[slot * 2u];
        if (address.w != RadianceCacheReady)
            return false;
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

void radianceCacheAccumulate(uint table, uint valueIndex, vec3 radiance)
{
    uvec4 value = prismBuffer(radianceCacheBuffers, table).texels[valueIndex];
    uint count = value.w;
    if (count >= RadianceCacheSamples)
    {
        value.xyz /= 2u;
        count /= 2u;
    }

    uvec3 fixedRadiance = uvec3(round(clamp(radiance, vec3(0.0), vec3(64.0)) * RadianceCacheScale));
    value.xyz += fixedRadiance;
    value.w = count + 1u;
    prismBuffer(radianceCacheBuffers, table).texels[valueIndex] = value;
}

void radianceCacheUpdate(uint table, ivec3 cell, vec3 radiance)
{
    uint base = radianceCacheHash(cell) & (RadianceCacheCapacity - 1u);
    for (uint offset = 0u; offset < RadianceCacheProbeLimit; offset++)
    {
        uint slot = (base + offset) & (RadianceCacheCapacity - 1u);
        uint addressIndex = slot * 2u;
        uint state = atomicAdd(prismBuffer(radianceCacheBuffers, table).texels[addressIndex].w, 0u);
        if (state == RadianceCacheEmpty)
        {
            uint previous = atomicCompSwap(prismBuffer(radianceCacheBuffers, table).texels[addressIndex].w, RadianceCacheEmpty, RadianceCacheLocked);
            if (previous == RadianceCacheEmpty)
            {
                prismBuffer(radianceCacheBuffers, table).texels[addressIndex].xyz = uvec3(cell);
                prismBuffer(radianceCacheBuffers, table).texels[addressIndex + 1u] = uvec4(0u);
                radianceCacheAccumulate(table, addressIndex + 1u, radiance);
                memoryBarrierBuffer();
                atomicExchange(prismBuffer(radianceCacheBuffers, table).texels[addressIndex].w, RadianceCacheReady);
                state = RadianceCacheReady;
            }
            else
            {
                state = previous;
            }
        }

        // Wait for the thread that claimed an empty slot to publish its cell before deciding
        // whether this is the same cell or a hash collision. Skipping a locked slot could create
        // duplicate entries for one cell, which would split its sample count and mean.
        while (state == RadianceCacheLocked)
        {
            memoryBarrierBuffer();
            state = atomicAdd(prismBuffer(radianceCacheBuffers, table).texels[addressIndex].w, 0u);
        }

        while (state == RadianceCacheReady && all(equal(ivec3(prismBuffer(radianceCacheBuffers, table).texels[addressIndex].xyz), cell)))
        {
            uint previous = atomicCompSwap(prismBuffer(radianceCacheBuffers, table).texels[addressIndex].w, RadianceCacheReady, RadianceCacheLocked);
            if (previous == RadianceCacheReady)
            {
                radianceCacheAccumulate(table, addressIndex + 1u, radiance);
                memoryBarrierBuffer();
                atomicExchange(prismBuffer(radianceCacheBuffers, table).texels[addressIndex].w, RadianceCacheReady);
                return;
            }

            state = previous;
            while (state == RadianceCacheLocked)
            {
                memoryBarrierBuffer();
                state = atomicAdd(prismBuffer(radianceCacheBuffers, table).texels[addressIndex].w, 0u);
            }
        }
    }
}

#endif
