// Keeps the diffuse light that reaches the surfaces the gather's rays meet, in cells of the world that
// last from frame to frame. The first ray that meets a cell in a frame refreshes it: it lights the
// surface again and follows one more ray, up to `GatherCellChain` times, which adds the light of the
// cell it meets. The cells so exchange every further bounce, in recesses that the probes are too
// far apart to see. The other rays only read the cell, without any shadow ray.
//
// An entry holds the key of its cell; the frame of its last refresh over its count of frames, the low
// eight bits; its mean light, packed in one word so that no thread reads half of it; and the stamps
// of the lighting and of the placements it was computed for.
PRISM_BUFFER(GatherSurfaceCache) { uvec4 entries[]; } PRISM_BUFFER_INSTANCE(gatherSurfaceCaches);

#define gatherCell(index) prismBuffer(gatherSurfaceCaches, passExtra.y).entries[index]

const uint  GatherCells        = 131072u;     // Entries of the table, a power of two.
const uint  GatherCellTries    = 4u;          // Entries a key may take.
const uint  GatherCellStale    = 64u;         // Frames without a refresh after which a cell holds nothing.
const float GatherCellFrames   = 24.0;        // Most frames a cell averages.
const float GatherCellMoved    = 4.0;         // The same after a placement moved,
const float GatherCellRelit    = 1.0;         // and after the lighting changed.
const uint  GatherCellChain    = 3u;          // Cells one ray may refresh,
const float GatherCellFew      = 4.0;         // past the first only those with fewer frames than this
const uint  GatherCellRest     = 4u;          // or without a refresh for this many frames.
const float GatherCellDensity  = 8.0;         // Cells along the spacing of the finest probes,
const float GatherCellAngle    = 0.02;        // which double in size to keep this part of their distance to the eye.

// Returns the share of its light that a polished metal mirrors, through `gatherMirror`.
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
    return mix(s.baseColor * 0.956 + specular, s.baseColor, s.metallic) * (1.0 - gatherPolish(s));
}

uint gatherStamps()
{
    uint placements = tracePcg(floatBitsToUint(probeParams().w));
    uint lighting   = tracePcg(probeVolumeTexel(16u).y ^ floatBitsToUint(probeParams().z));
    return (placements & 0xffffu) | (lighting << 16u);
}

uint gatherCellAge(uint state)
{
    return (passExtra.z - (state >> 8u)) & 0xffffffu;
}

// Returns the key of the cell of a surface. A random shift of up to half a cell along the surface blurs the
// borders of the cells.
uint gatherCellKey(TraceSurface s, inout TraceRandom random)
{
    float size = 1.0 / (GatherCellDensity * probeCascadeSpacing(0u).y);
    size *= exp2(ceil(max(log2(distance(s.position, traceFrame.cameraPosition.xyz) * GatherCellAngle / size), 0.0)));
    mat3  basis = tangentFrame(s.geometric);
    vec3  shift = basis[0] * (traceNext(random) - 0.5) + basis[1] * (traceNext(random) - 0.5) + s.geometric * 0.3;
    uvec3 cell  = uvec3(ivec3(floor(s.position / size + shift)));
    uvec3 side  = uvec3(ivec3(round(s.geometric * 2.0)) + 2);
    uint  key   = tracePcg(cell.x + tracePcg(cell.y + tracePcg(cell.z + tracePcg(side.x + 5u * side.y + 25u * side.z + 125u * floatBitsToUint(size)))));
    return max(key, 1u);
}

// Returns the entry of `key`, or `TraceNone`. With `claim`, a cell without an entry takes a free or a stale one.
uint gatherCellFind(uint key, bool claim)
{
    uint free = TraceNone, owner = 0u;
    for (uint i = 0u; i < GatherCellTries; i++)
    {
        uint  index = (key + i) & (GatherCells - 1u);
        uvec4 entry = gatherCell(index);
        if (entry.x == key)
            return index;
        if (free == TraceNone && (entry.x == 0u || gatherCellAge(entry.y) > GatherCellStale))
        {
            free  = index;
            owner = entry.x;
        }
    }

    if (!claim || free == TraceNone)
        return TraceNone;
    uint found = atomicCompSwap(gatherCell(free).x, owner, key);
    if (found == owner)
        gatherCell(free).y = ((passExtra.z - 1u) & 0xffffffu) << 8u;
    return found == owner || found == key ? free : TraceNone;
}

// Returns the light of an entry, and the count of frames it averages: zero when it holds nothing.
vec3 gatherCellLight(uvec4 entry, out float count)
{
    bool kept = passExtra.w != 0u && gatherCellAge(entry.y) <= GatherCellStale;
    count = kept ? float(entry.y & 0xffu) : 0.0;
    return traceUnpackLight(entry.z);
}
