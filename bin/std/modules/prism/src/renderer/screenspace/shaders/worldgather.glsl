// The gather's eight directional bins, keyed by a receiver in world space.
// Placement reads the completed cache. A separate dispatch publishes this frame's observations.
const uint WorldGatherCapacity = 32768u;
const uint WorldGatherTries = 4u;
const uint WorldGatherLifetime = 240u;
const float WorldGatherCell = 0.24;
const uint WorldGatherLocked = 1u;

struct WorldGatherEntry
{
    uvec4 address;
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

uint worldGatherKey(vec3 normal)
{
    ivec3 direction = ivec3(round(normal * 4.0)) + 4;
    return uint(direction.x + 9 * (direction.y + 9 * direction.z)) + 2u;
}

uint worldGatherHash(ivec3 coordinate, uint key)
{
    uvec3 cell = uvec3(coordinate) * uvec3(73856093u, 19349663u, 83492791u);
    uint value = cell.x ^ cell.y ^ cell.z ^ (key * 0x9e3779b9u);
    value ^= value >> 16u;
    value *= 2246822519u;
    return value ^ (value >> 13u);
}

float worldGatherSupport(vec3 position, vec3 normal, vec4 receiver, vec3 oldNormal)
{
    if ((abs(normal.z) < 0.999) != (abs(oldNormal.z) < 0.999) ||
        dot(tangentFrame(normal)[0], tangentFrame(oldNormal)[0]) < 0.95)
        return 0.0;

    vec3 delta = position - receiver.xyz;
    float plane = max(abs(dot(delta, normal)), abs(dot(delta, oldNormal)));
    return smoothstep(0.94, 0.995, dot(normal, oldNormal)) *
           (1.0 - smoothstep(0.018, 0.065, plane)) *
           (1.0 - smoothstep(0.09, 0.27, length(delta)));
}

bool worldGatherFresh(uint previous)
{
    uint age = WORLD_FRAME - previous;
    return age <= min(WorldGatherLifetime, WORLD_LIGHTING_AGE);
}

#ifndef WORLD_GATHER_UPDATE
void worldGatherLookup(ivec3 coordinate, uint key, vec3 position, vec3 normal, inout uint best, inout float weight)
{
    uint base = worldGatherHash(coordinate, key);
    for (uint i = 0u; i < WorldGatherTries; ++i)
    {
        uint index = (base + i) & (WorldGatherCapacity - 1u);
        uvec4 address = worldGatherEntry(index).address;
        if (address.w == 0u)
            break;
        if (address.w != key || any(notEqual(address.xyz, uvec3(coordinate))))
            continue;

        vec4 old = worldGatherEntry(index).normalFrame;
        vec4 receiver = worldGatherEntry(index).receiver;
        if (!worldGatherFresh(floatBitsToUint(old.w)))
            continue;

        float support = worldGatherSupport(position, normal, receiver, old.xyz);
        support *= smoothstep(1.0, 5.0, receiver.w);
        if (support > weight)
        {
            best = index;
            weight = support;
        }
    }
}

float worldGatherPrior(vec3 position, vec3 normal, out uint index)
{
    index = 0u;
    float weight = 0.0;
    ivec3 coordinate = ivec3(floor(position / WorldGatherCell));
    uint key = worldGatherKey(normal);
    worldGatherLookup(coordinate, key, position, normal, index, weight);

    // A compatible point may lie on either side of a cell midpoint.
    // Visit each intersecting cell at most once. Its closest point and
    // projected half extent bound the two spatial support factors.
    if (weight >= 1.0)
        return weight;
    vec3 local = position - vec3(coordinate) * WorldGatherCell;
    ivec3 lo = ivec3(floor((local - 0.27) / WorldGatherCell));
    ivec3 hi = ivec3(floor((local + 0.27) / WorldGatherCell));
    float planeRadius = dot(abs(normal), vec3(0.5 * WorldGatherCell));
    for (int z = lo.z; z <= hi.z; ++z)
    for (int y = lo.y; y <= hi.y; ++y)
    for (int x = lo.x; x <= hi.x; ++x)
    {
        ivec3 offset = ivec3(x, y, z);
        if (all(equal(offset, ivec3(0))))
            continue;
        vec3 delta = (vec3(offset) + 0.5) * WorldGatherCell - local;
        vec3 nearest = max(abs(delta) - 0.5 * WorldGatherCell, vec3(0.0));
        float plane = abs(dot(delta, normal)) - planeRadius;
        float bound = (1.0 - smoothstep(0.018, 0.065, plane)) *
                      (1.0 - smoothstep(0.09, 0.27, length(nearest)));
        if (bound > weight)
            worldGatherLookup(coordinate + offset, key, position, normal, index, weight);
    }

    return weight;
}
#else
void worldGatherStore(ivec2 probe, vec3 position, vec3 normal)
{
    ivec3 coordinate = ivec3(floor(position / WorldGatherCell));
    uint key = worldGatherKey(normal);
    uint base = worldGatherHash(coordinate, key);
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
        bool same = state == key && all(equal(worldGatherEntry(index).address.xyz, uvec3(coordinate))) &&
                    worldGatherSupport(position, normal, receiver, old.xyz) > 0.3;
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
        atomicExchange(worldGatherEntry(index).address.w, key);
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
