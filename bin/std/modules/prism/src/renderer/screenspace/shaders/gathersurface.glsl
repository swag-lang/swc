// Reuse diffuse exit radiance on small patches of a surface. Each entry holds a
// frame stamp, a surface signature and a half-precision RGB value. Read only the
// previous bank so a thread never observes another thread publishing a payload.
PRISM_BUFFER(GatherSurfaceCache) { uvec4 entries[]; } PRISM_BUFFER_INSTANCE(gatherSurfaceCaches);

const uint GatherBankSize = 65536u;

void gatherSurfaceWrite(uint key, vec3 light)
{
    if (key == 0u)
        return;

    uint index = (passExtra.z & 1u) * GatherBankSize + (key & (GatherBankSize - 1u));
    // The first writer owns the entire slot until the next use of this bank.
    if (atomicExchange(prismBuffer(gatherSurfaceCaches, passExtra.y).entries[index].x, passExtra.z) == passExtra.z)
        return;
    vec3 rgb = clamp(light, vec3(0.0), vec3(65504.0));
    prismBuffer(gatherSurfaceCaches, passExtra.y).entries[index].y = key;
    prismBuffer(gatherSurfaceCaches, passExtra.y).entries[index].z = packHalf2x16(rgb.rg);
    prismBuffer(gatherSurfaceCaches, passExtra.y).entries[index].w = packHalf2x16(vec2(rgb.b, 0.0));
}

// Returns the diffuse reflectance of a hit. As in the probes, the rough part of a metal scatters like
// a diffuse surface; `gatherMirror` reflects the rest.
vec3 gatherReflectance(TraceSurface s)
{
    return s.baseColor * mix(1.0, s.roughness, s.metallic);
}

bool gatherSurfaceRead(TraceSurface s, out uint key, out vec3 light)
{
    key = 0u;
    if (any(greaterThan(s.emission, vec3(0.0))))
        return false;

    // Include diffuse reflectance even on screen hits, where there is no
    // material index. Opposite sides of a wall must never share illumination.
    ivec3 cell = ivec3(floor(s.position * (8.0 * probeCascadeSpacing(0u).y)));
    uvec3 h = uvec3(cell) * uvec3(73856093u, 19349663u, 83492791u);
    uint normal = packSnorm4x8(vec4(s.normal * 0.125, 0.0));
    uint color = packUnorm4x8(vec4(gatherReflectance(s), 1.0));
    uint hash = h.x ^ h.y ^ h.z ^ (normal * 2654435761u) ^ (color * 2246822519u) ^ s.material;
    hash ^= (floatBitsToUint(probeParams().w) * 3266489917u) ^ (probeVolumeTexel(16u).y * 668265263u);
    hash ^= floatBitsToUint(probeParams().z);
    hash ^= hash >> 16u;
    hash *= 2246822519u;
    key = hash ^ (hash >> 13u);

    // Stagger refreshes across four frames even when the light has not been
    // edited, so newer DDGI estimates reach frequently reused surfaces too.
    if (passExtra.w == 0u || passExtra.z <= 1u || ((key + passExtra.z) & 3u) == 0u)
        return false;
    uint previous = passExtra.z - 1u;
    uint index = (previous & 1u) * GatherBankSize + (key & (GatherBankSize - 1u));
    uvec4 entry = prismBuffer(gatherSurfaceCaches, passExtra.y).entries[index];
    if (entry.x != previous || entry.y != key)
        return false;

    light = vec3(unpackHalf2x16(entry.z), unpackHalf2x16(entry.w).x);
    gatherSurfaceWrite(key, light);
    return true;
}
