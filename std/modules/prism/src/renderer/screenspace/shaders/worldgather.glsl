// The gather's eight directional bins, keyed by a receiver in world space.
// Placement reads the completed cache. A separate dispatch publishes this frame's observations.
const uint WorldGatherCapacity = 32768u;
const uint WorldGatherTries = 4u;
const uint WorldGatherLifetime = 240u;
const uint WorldGatherLocked = 1u;
const uint WorldGatherReady = 2u;
const float WorldGatherCell = 0.24;
const int WorldGatherMinLevel = -10;
const int WorldGatherMaxLevel = 12;

struct WorldGatherEntry
{
    uvec4 address;       // Signed cell coordinates, then empty, locked or ready + level offset.
    vec4 receiver;       // World position and number of observations.
    vec4 normalFrame;    // Receiver normal and frame of the last observation.
    vec4 radiance[8];    // Cosine-weighted RGB and weight in each angular sector.
};

PRISM_BUFFER(WorldGatherEntries) { coherent WorldGatherEntry entries[]; } PRISM_BUFFER_INSTANCE(worldGatherBuffers);
#ifdef WORLD_GATHER_UPDATE
#define WORLD_CACHE pc.worldCache
#define WORLD_FRAME pc.worldFrame
#define WORLD_LIGHTING_AGE pc.lightingAge
#else
#define WORLD_CACHE passExtra.x
#define WORLD_FRAME passExtra.y
#define WORLD_LIGHTING_AGE passExtra.z
#endif
#define worldGatherEntry(index) prismBuffer(worldGatherBuffers, WORLD_CACHE).entries[index]

// Keep the native receiver grid while its projected width stays within
// half to twice a probe tile. This preserves reuse across ordinary camera
// motion. Outside that band, scale with the footprint in the probe atlas.
float worldGatherLod(float footprint)
{
    float lod = log2(max(footprint, 1e-6) * (16.0 / WorldGatherCell));
    lod -= clamp(lod, -1.0, 1.0);
    return clamp(lod, float(WorldGatherMinLevel), float(WorldGatherMaxLevel));
}

uint worldGatherTag(int level)
{
    return WorldGatherReady + uint(level - WorldGatherMinLevel);
}

uint worldGatherHash(ivec3 coordinate, uint tag)
{
    uvec3 cell = uvec3(coordinate) * uvec3(73856093u, 19349663u, 83492791u);
    uint value = cell.x ^ cell.y ^ cell.z ^ ((tag - worldGatherTag(0)) * 2654435761u);
    value ^= value >> 16u;
    value *= 2246822519u;
    return value ^ (value >> 13u);
}

float worldGatherSupport(vec3 position, vec3 normal, vec4 receiver, vec3 oldNormal, float invCell)
{
    if ((abs(normal.z) < 0.999) != (abs(oldNormal.z) < 0.999) ||
        dot(tangentFrame(normal)[0], tangentFrame(oldNormal)[0]) < 0.95)
        return 0.0;

    vec3 delta = position - receiver.xyz;
    float plane = max(abs(dot(delta, normal)), abs(dot(delta, oldNormal)));
    // Broaden the guide along the surface, never across a wall. Small
    // cells also tighten the plane test for miniature receivers.
    return smoothstep(0.94, 0.995, dot(normal, oldNormal)) *
           (1.0 - smoothstep(0.018, 0.065, plane * max(1.0, WorldGatherCell * invCell))) *
           (1.0 - smoothstep(0.375, 1.125, length(delta) * invCell));
}

bool worldGatherFresh(uint previous)
{
    uint age = WORLD_FRAME - previous;
    return age <= min(WorldGatherLifetime, WORLD_LIGHTING_AGE);
}

#ifndef WORLD_GATHER_UPDATE
void worldGatherLookup(ivec3 coordinate, uint tag, vec3 position, vec3 normal, float invCell,
                       inout uint best, inout float weight)
{
    uint base = worldGatherHash(coordinate, tag);
    for (uint i = 0u; i < WorldGatherTries; ++i)
    {
        uint index = (base + i) & (WorldGatherCapacity - 1u);
        uvec4 address = worldGatherEntry(index).address;
        if (address.w == 0u)
            break;
        if (address.w != tag || any(notEqual(address.xyz, uvec3(coordinate))))
            continue;

        vec4 old = worldGatherEntry(index).normalFrame;
        vec4 receiver = worldGatherEntry(index).receiver;
        if (!worldGatherFresh(floatBitsToUint(old.w)))
            continue;

        float support = worldGatherSupport(position, normal, receiver, old.xyz, invCell);
        support *= smoothstep(1.0, 5.0, receiver.w);
        if (support > weight)
        {
            best = index;
            weight = support;
        }
    }
}

float worldGatherPrior(vec3 position, vec3 normal, int level, out uint index)
{
    index = 0u;
    float weight = 0.0;
    float invCell = exp2(-float(level)) / WorldGatherCell;
    vec3 grid = position * invCell;
    ivec3 cell = ivec3(floor(grid));
    vec3 local = fract(grid) - 0.5;
    ivec3 side = mix(ivec3(-1), ivec3(1), greaterThanEqual(local, vec3(0.0)));
    // Start in the receiver cell, then visit the seven nearest neighbors.
    // Even in the overlap this bounds the search to sixteen buckets.
    for (int i = 0; i < 8 && weight < 1.0; ++i)
    {
        ivec3 offset = side * (ivec3(i, i >> 1, i >> 2) & 1);
        vec3 delta = vec3(offset) - local;
        float plane = abs(dot(delta, normal)) - dot(abs(normal), vec3(0.5));
        if (plane < min(0.065 / WorldGatherCell, 0.065 * invCell))
            worldGatherLookup(cell + offset, worldGatherTag(level), position, normal, invCell, index, weight);
    }

    return weight;
}
#else
void worldGatherStore(ivec2 probe, vec3 position, vec3 normal)
{
    float footprint = fetchTexel(pc.atlas, probe + ivec2(0, 2), 0).z;
    float lod = worldGatherLod(footprint);
    // Alternate publications in the overlap rather than doubling writes.
    // Adjacent probes use opposite phases, including on a stationary view.
    uint phase = (pc.worldFrame + uint(probe.x + probe.y)) & 1u;
    int level = int(floor(lod)) + int(fract(lod) > (phase == 0u ? 0.25 : 0.75));
    float invCell = exp2(-float(level)) / WorldGatherCell;
    ivec3 coordinate = ivec3(floor(position * invCell));
    uint tag = worldGatherTag(level);
    uint base = worldGatherHash(coordinate, tag);
    for (uint i = 0u; i < WorldGatherTries; ++i)
    {
        uint index = (base + i) & (WorldGatherCapacity - 1u);
        uint state = atomicAdd(worldGatherEntry(index).address.w, 0u);
        // A lane in the same subgroup may own this entry. Drop this contended observation.
        if (state == WorldGatherLocked)
            return;
        if (atomicCompSwap(worldGatherEntry(index).address.w, state, WorldGatherLocked) != state)
            return;

        vec4 receiver = worldGatherEntry(index).receiver;
        vec4 old = worldGatherEntry(index).normalFrame;
        bool fresh = state != 0u && worldGatherFresh(floatBitsToUint(old.w));
        bool same = state == tag && all(equal(worldGatherEntry(index).address.xyz, uvec3(coordinate))) &&
                    worldGatherSupport(position, normal, receiver, old.xyz, invCell) > 0.3;
        if (fresh && !same)
        {
            atomicExchange(worldGatherEntry(index).address.w, state);
            continue;
        }

        float count = fresh ? min(receiver.w, 19.0) : 0.0;
        if (count < 1.0)
        {
            receiver = vec4(position, 0.0);
            old.xyz = normal;
        }

        for (int sector = 0; sector < 8; ++sector)
        {
            vec4 incoming = fetchTexel(pc.atlas, probe + ivec2(0, 5 + sector), 0);
            vec4 light = incoming;
            if (count > 0.0)
                light = mix(incoming, worldGatherEntry(index).radiance[sector], count / (count + 1.0));
            worldGatherEntry(index).radiance[sector] = light;
        }

        worldGatherEntry(index).address.xyz = uvec3(coordinate);
        worldGatherEntry(index).receiver = vec4(receiver.xyz, count + 1.0);
        worldGatherEntry(index).normalFrame = vec4(old.xyz, uintBitsToFloat(pc.worldFrame));
        memoryBarrierBuffer();
        atomicExchange(worldGatherEntry(index).address.w, tag);
        return;
    }
}

void main()
{
    uint slot = gl_LocalInvocationID.x;
    if (slot >= 4u)
        return;

    ivec2 probe = atlasCell(ivec2(gl_WorkGroupID.xy), slot);
    vec4 receiver = fetchTexel(pc.atlas, probe, 0);
    if (receiver.w <= 0.0)
        return;

    vec3 normal = fetchTexel(pc.atlas, probe + ivec2(0, 1), 0).xyz;
    worldGatherStore(probe, receiver.xyz, normal);
}
#endif
