// Keeps the diffuse light that reaches the surfaces the gather's rays meet, in cells of the world that
// last from frame to frame. The first ray that meets a cell in a frame claims its refresh, which a
// pass of its own does once the rays are traced: it lights the surface again and follows one more
// ray, up to `GatherCellChain` times, which adds the light of the cell it meets. The cells so
// exchange every further bounce, in recesses that the probes are too far apart to see. The rays
// only read the cells, without any shadow ray: a ray that lit a cell on its way would hold back
// every other ray of its thread.
//
// An entry holds the key of its cell; the frame of its last refresh over its count of frames, the low
// eight bits; its mean light, packed in one word so that no thread reads half of it; and the stamps
// of the lighting and of the placements it was computed for.
//
// The claims follow the table: an entry that counts those of the even frames and those of the odd
// ones, then two entries a claim, the surface a ray met on the cell.
PRISM_BUFFER(GatherSurfaceCache) { coherent uvec4 entries[]; } PRISM_BUFFER_INSTANCE(gatherSurfaceCaches);

#extension GL_EXT_control_flow_attributes : enable

#define gatherCell(index) prismBuffer(gatherSurfaceCaches, passExtra.y).entries[index]

const uint  GatherCells        = 131072u;     // Entries of the table, a power of two.
const uint  GatherClaims       = 32768u;      // Cells a frame may refresh.
const uint  GatherCellTries    = 4u;          // Entries a key may take.
const uint  GatherCellStale    = 64u;         // Frames without a refresh after which a cell holds nothing.
const float GatherCellFrames   = 24.0;        // Most frames a cell averages.
const float GatherCellMoved    = 4.0;         // The same after a placement moved,
const float GatherCellRelit    = 1.0;         // and after the lighting changed.
const uint  GatherCellChain    = 3u;          // Cells one ray may refresh,
const float GatherCellFew      = 12.0;        // past the first only those with fewer frames than this
const uint  GatherCellRest     = 2u;          // or without a refresh for this many frames.
const float GatherCellDensity  = 4.0;         // Cells along the spacing of the finest probes,
const float GatherCellAngle    = 0.02;        // which double in size to keep this part of their distance to the eye.

// Returns the share of its light that a polished metal mirrors, through the second ray of `gatherRay`.
float gatherPolish(TraceSurface s)
{
    return s.metallic * (1.0 - s.roughness) * (1.0 - smoothstep(0.1, 0.3, s.roughness));
}

// Returns the share of the light reaching a hit that it scatters: all that a metal does not mirror, and for the
// others the diffuse part and the specular lobe, by its mean over both hemispheres, fitted over the
// roughness. This lobe is most of what a deep color reflects.
//
// A sheet that transmits diffuse light also scatters what reaches its other face. The hit then stands,
// in proportion to that light, for this other face: `s` is turned over, and the share is the color
// the sheet gives to the light it lets through.
vec3 gatherScatter(inout TraceSurface s, inout TraceRandom random)
{
    vec4  sheet   = s.diffuseTransmission;
    float through = sheet.a * (1.0 - s.metallic);
    if (through > 0.0 && traceNext(random) < through)
    {
        s.normal    = -s.normal;
        s.geometric = -s.geometric;
        return sheet.rgb;
    }

    float specular = (0.085 - 0.068 * s.roughness) * s.specular;
    // A screen hit already carries diffuse reflectance and sets the
    // weight to zero. Only take Fresnel loss for the lobe we add.
    vec3 dielectric = s.baseColor * (1.0 - 0.044 * s.specular) + specular;
    return mix(dielectric, s.baseColor, s.metallic) * (1.0 - gatherPolish(s));
}

// Octahedral coordinates of a unit vector in one word, and back.
uint gatherPackDirection(vec3 n)
{
    vec2 p = n.xy / (abs(n.x) + abs(n.y) + abs(n.z));
    if (n.z < 0.0)
        p = (1.0 - abs(p.yx)) * vec2(p.x >= 0.0 ? 1.0 : -1.0, p.y >= 0.0 ? 1.0 : -1.0);
    return packSnorm2x16(p);
}

vec3 gatherUnpackDirection(uint packed)
{
    vec2  p = unpackSnorm2x16(packed);
    vec3  n = vec3(p, 1.0 - abs(p.x) - abs(p.y));
    float t = max(-n.z, 0.0);
    n.xy   += vec2(n.x >= 0.0 ? -t : t, n.y >= 0.0 ? -t : t);
    return normalize(n);
}

// Claims the refresh of the cell at `cell`, whose entry read `entry` with `count` frames, for a ray
// that met surface `s` on it. One ray a frame wins a cell; a frame with more claims than
// `GatherClaims` leaves the others to the next.
void gatherClaim(uint cell, uvec4 entry, float count, TraceSurface s)
{
    uint claimed = ((passExtra.z & 0xffffffu) << 8u) | uint(count);
    if (atomicCompSwap(gatherCell(cell).y, entry.y, claimed) != entry.y)
        return;
    uint claim = (passExtra.w & 2u) == 0u ? atomicAdd(gatherCell(GatherCells).x, 1u) : atomicAdd(gatherCell(GatherCells).y, 1u);
    if (claim >= GatherClaims)
    {
        // A cell without a queue slot still has its original age.
        atomicCompSwap(gatherCell(cell).y, claimed, entry.y);
        return;
    }
    uint at = GatherCells + 1u + claim * 2u;
    gatherCell(at)      = uvec4(floatBitsToUint(s.position), cell);
    gatherCell(at + 1u) = uvec4(gatherPackDirection(s.normal), gatherPackDirection(s.geometric), passExtra.z, entry.x);
}

// Returns the claims of this frame.
uint gatherClaimCount()
{
    uvec4 counts = gatherCell(GatherCells);
    return min((passExtra.w & 2u) == 0u ? counts.x : counts.y, GatherClaims);
}

// Reads claim `claim` of this frame: its cell and the surface to light. False when the cell has
// changed hands since.
bool gatherClaimed(uint claim, out uint cell, out uint key, out TraceSurface s)
{
    uint  at     = GatherCells + 1u + claim * 2u;
    uvec4 first  = gatherCell(at);
    uvec4 second = gatherCell(at + 1u);
    cell        = first.w;
    key         = second.w;
    s.position  = uintBitsToFloat(first.xyz);
    s.normal    = gatherUnpackDirection(second.x);
    s.geometric = gatherUnpackDirection(second.y);
    return second.z == passExtra.z && cell < GatherCells && gatherCell(cell).x == key;
}

uint gatherStamps()
{
    uint placements = tracePcg(probeVolumeTexel(16u).y);
    uint lighting   = tracePcg(probeLightingEdit() ^ floatBitsToUint(probeParams().z));
    return (placements & 0xffffu) | (lighting << 16u);
}

uint gatherCellAge(uint state)
{
    return (passExtra.z - (state >> 8u)) & 0xffffffu;
}

float gatherCellSize(vec3 position)
{
    float size = 1.0 / (GatherCellDensity * probeCascadeSpacing(0u).y);
    return size * exp2(ceil(max(log2(distance(position, traceFrame.cameraPosition.xyz) * GatherCellAngle / size), 0.0)));
}

// Returns the key of the cell of a surface. A random shift of up to half a cell along the surface blurs the
// borders of the cells.
uint gatherCellKey(TraceSurface s, inout TraceRandom random)
{
    float size = gatherCellSize(s.position);
    mat3  basis = tangentFrame(s.geometric);
    vec3  shift = basis[0] * (traceNext(random) - 0.5) + basis[1] * (traceNext(random) - 0.5) + s.geometric * 0.3;
    uvec3 cell  = uvec3(ivec3(floor(s.position / size + shift)));
    uvec3 side  = uvec3(ivec3(round(s.geometric * 2.0)) + 2);
    // A cached value already includes the cosine of its shading normal.
    // Nearby flat surfaces still share a key, opposing mapped lobes do not.
    uvec3 lobe = uvec3(ivec3(round(s.normal * 2.0)) + 2);
    uint orientation = side.x + 5u * side.y + 25u * side.z;
    orientation += 125u * (lobe.x + 5u * lobe.y + 25u * lobe.z);
    uint key = tracePcg(cell.x + tracePcg(cell.y + tracePcg(cell.z + tracePcg(orientation + 15625u * floatBitsToUint(size)))));
    return clamp(key, 1u, TraceNone - 1u);
}

// Returns the slot and its contents, claiming a free or stale slot on a miss.
// The caller ignores the contents when no slot is available (TraceNone).
uint gatherCellFind(uint key, out uvec4 entry)
{
    // The loop has one exit, and the table is read behind branches: llvmpipe still runs the rest of
    // a loop every lane has left, and reads null descriptors.
    uint free = TraceNone, owner = 0u, result = TraceNone;
    bool searching = true, reserve = true;
    for (uint i = 0u; searching && i < GatherCellTries; i++)
    {
        uint index    = (key + i) & (GatherCells - 1u);
        uint observed = atomicAdd(gatherCell(index).x, 0u);
        bool settled  = observed != TraceNone;
        [[dont_flatten]] if (settled)
        {
            entry   = gatherCell(index);
            settled = entry.x == observed;
        }

        if (!settled || entry.x == key)
        {
            result    = settled ? index : TraceNone;
            reserve   = false;
            searching = false;
        }
        else
        {
            if (free == TraceNone && (entry.x == 0u || gatherCellAge(entry.y) > GatherCellStale))
            {
                free  = index;
                owner = entry.x;
            }
            // Keys are replaced in place and never cleared during a table's lifetime.
            // No later entry can hold this key past a never-used slot.
            searching = entry.x != 0u;
        }
    }

    [[dont_flatten]] if (reserve && free != TraceNone)
    {
        // Reserve the slot before initializing the stamp. Other lanes use the
        // uncached result while it is reserved, without waiting on this wave.
        uint found = atomicCompSwap(gatherCell(free).x, owner, TraceNone);
        if (found == owner)
        {
            gatherCell(free).yzw = uvec3(((passExtra.z - 1u) & 0xffffffu) << 8u, 0u, 0u);
            memoryBarrierBuffer();
            atomicExchange(gatherCell(free).x, key);
        }

        [[dont_flatten]] if (found == owner || found == key)
        {
            entry  = gatherCell(free);
            result = free;
        }
    }
    return result;
}

// Returns the light of an entry, and the count of frames it averages: zero when it holds nothing.
vec3 gatherCellLight(uvec4 entry, out float count)
{
    bool kept = (passExtra.w & 1u) != 0u && gatherCellAge(entry.y) <= GatherCellStale;
    count = kept ? float(entry.y & 0xffu) : 0.0;
    return traceUnpackLight(entry.z);
}
