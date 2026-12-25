// Probe volumes of Prism.ProbeVolume: dynamic diffuse global illumination after Majercik et al.,
// "Dynamic Diffuse Global Illumination with Ray-Traced Irradiance Fields" (2019) and "Scaling
// Probe-Based Real-Time Dynamic Global Illumination for Production" (2021).
//
// The volume constants are texels of four 32-bit words in a storage buffer (Prism.GpuProbeVolume):
//
//     0       probes along X, Y, Z, cascades
//     1       rays per probe, fixed rays, ray budget of a frame, frame
//     2       irradiance atlas, distance atlas, linear clamped sampler, probe data buffer (descriptors)
//     3       one over the irradiance atlas size, one over the distance atlas size
//     4       hysteresis per frame, bias over spacing, intensity, frame of the last lighting edit
//     5..7    rows of the rotation of the random rays of this frame
//     8 + 2c  cascade c: world grid coordinate of its first probe; then spacing, one over spacing
//     16      schedule buffer (descriptor), last occluder edit, direct mesh lighting, sheet cache
//     17      atlas slots along X, Y, Z, then slots per cascade
//
// The placement table holds three texels per probe: the relocation offset and the state; the world
// grid coordinate the probe was last traced at and the number of updates since it became active
// there; the frame of its last blend, the frames between its last two blends, how far its last
// irradiance update lay beyond its noise, and the number of updates since the last edit of the
// lighting. A probe whose stored coordinate is not its current one gives no light until
// its first update. The placement table is followed by two texels per slot for the RGB
// radiance moments and the signed change used for adaptive hysteresis.
//
// The including stage provides three functions before this file:
//
//     uvec4 probeVolumeTexel(uint index);                          texel of the constants
//     uvec4 probeDataTexel(uint index);                            texel of the probe data
//     vec4  probeSampleAtlas(uint texture, uint sampler, vec2 uv); bilinear sample at level zero
//
// and gets, for shading:
//
//     vec4 sampleProbeIrradiance(vec3 position, vec3 normal);
//         irradiance arriving at a surface point of normal `normal` in .rgb, and in .a how much
//         the volumes cover the point, from
//         zero to one; the caller blends the rest from the environment.
//     vec4 sampleProbeRadiance(vec3 position, vec3 normal, vec3 direction);
//         an estimate of the radiance arriving at `position` from around `direction`: the
//         irradiance of a surface facing it over pi, for a reflection ray that found nothing on
//         screen and for rough reflections. Coverage in .a.

#ifndef PRISM_PROBES_GLSL
#define PRISM_PROBES_GLSL

const uint  ProbeIrradianceTexels = 8u;
const uint  ProbeVisibilityTexels = 16u;
const uint  ProbeStateFresh       = 0u;
const uint  ProbeStateActive      = 1u;
const uint  ProbeStateInactive    = 2u;
const uint  ProbeStatePending     = 3u;
const float ProbePi               = 3.14159265358979;

// Volume constants.
uvec4 probeCounts()       { return probeVolumeTexel(0u); }
uvec4 probeStorage()      { return probeVolumeTexel(17u); }
uvec4 probeRays()         { return probeVolumeTexel(1u); }
uvec4 probeAtlases()      { return probeVolumeTexel(2u); }
vec4  probeAtlasScale()   { return uintBitsToFloat(probeVolumeTexel(3u)); }
vec4  probeParams()       { return uintBitsToFloat(probeVolumeTexel(4u)); }
uint  probeLightingEdit() { return probeVolumeTexel(4u).w; }
ivec3 probeCascadeOrigin(uint cascade) { return ivec3(probeVolumeTexel(8u + cascade * 2u).xyz); }
vec2  probeCascadeSpacing(uint cascade) { return uintBitsToFloat(probeVolumeTexel(9u + cascade * 2u).xy); }

uint probesPerCascade()
{
    return probeStorage().w;
}

// Unflattens the index of a cell in a grid of the given dimensions.
uvec3 probeCoordinate(uint local, uvec3 counts)
{
    return uvec3(local % counts.x, (local / counts.x) % counts.y, local / (counts.x * counts.y));
}

// Returns `value` modulo `count`, from zero to `count - 1` whatever its sign; GLSL leaves `%` of
// a negative operand undefined.
ivec3 probeWrap(ivec3 value, ivec3 count)
{
    // Divide at cell centers. At an exact boundary a rounded reciprocal
    // can otherwise put the last slice outside the grid (e.g. 33 / 33).
    // For distant cells the quotient can lose integer precision. Only pay
    // for integer division if the remainder is outside the valid interval.
    ivec3 quotient = ivec3(floor((vec3(value) + 0.5) / vec3(count)));
    ivec3 wrapped = value - count * quotient;
    if (all(lessThan(uvec3(wrapped), uvec3(count))))
        return wrapped;

    // Reflect negative coordinates about -0.5 before unsigned division.
    // This also handles the most negative integer without negating it.
    bvec3 negative = lessThan(value, ivec3(0));
    ivec3 cell = ivec3(uvec3(mix(value, ~value, negative)) % uvec3(count));
    return mix(cell, count - 1 - cell, negative);
}

// Returns the world grid coordinate of probe `index`.
ivec3 probeGridOf(uint index)
{
    uint  cascade = index / probesPerCascade();
    uvec3 counts  = probeStorage().xyz;
    ivec3 origin  = probeCascadeOrigin(cascade);
    return origin + probeWrap(ivec3(probeCoordinate(index % probesPerCascade(), counts)) - origin, ivec3(counts));
}

// Returns the probe of `cascade` at world grid coordinate `grid`, which the cascade holds.
uint probeIndexAt(uint cascade, ivec3 grid)
{
    uvec3 counts  = probeStorage().xyz;
    uvec3 storage = uvec3(probeWrap(grid, ivec3(counts)));
    return cascade * probesPerCascade() + storage.x + counts.x * (storage.y + counts.y * storage.z);
}

// Maps an entry in the active, scrolled grid to the larger atlas ring.
uint probeActiveIndex(uint index, out ivec3 grid)
{
    uvec3 counts = probeCounts().xyz;
    uint activePerCascade = counts.x * counts.y * counts.z;
    uint cascade = index / activePerCascade;
    ivec3 origin = probeCascadeOrigin(cascade);
    grid = origin + probeWrap(ivec3(probeCoordinate(index % activePerCascade, counts)) - origin, ivec3(counts));
    return activePerCascade == probesPerCascade() ? index : probeIndexAt(cascade, grid);
}

// Reports whether `cascade` holds the probe at world grid coordinate `grid`.
bool probeInCascade(uint cascade, ivec3 grid)
{
    ivec3 offset = grid - probeCascadeOrigin(cascade);
    return all(greaterThanEqual(offset, ivec3(0))) && all(lessThan(offset, ivec3(probeCounts().xyz)));
}

// Probe data.
const uint ProbeDataTexels = 3u;

// The directional cache follows the placement records in the same scrolling
// rings. It shares their validity keys, relocation, update budget and barriers.
uint probeMomentIndex(uint index)
{
    return probesPerCascade() * probeCounts().w * ProbeDataTexels + 2u * index;
}

// Transmitted radiance for thin surfaces with too little space for probes on the far side, in
// two hash tables after the directional cache. The probe rays of a frame add their light to the
// cells of `SheetAdded`. The schedule of the next frame folds each cell into the running mean
// that `SheetKept` holds for it, and empties the first table. A reader blends both.
//
// Cell of `SheetAdded`: key, rays, frame, then the sum of their light in fixed point.
// Cell of `SheetKept`: key, frame of its last ray, rays behind the mean and rays a frame as
// floats, then the mean.
const uint  SheetCells  = 4096u;
const uint  SheetAdded  = 0u;
const uint  SheetKept   = 1u;
const float SheetFrames = 32.0;     // Frames of rays the mean of a cell keeps, at its rate of rays.
const float SheetLeast  = 8.0;      // Rays the mean keeps whatever its rate.
const uint  SheetIdle   = 128u;     // Frames without a ray after which another surface may take a cell.
uint sheetBase(uint table)
{
    return probeMomentIndex(probesPerCascade() * probeCounts().w) + table * SheetCells * 2u;
}

// Rays a frame of a cell that held `samples` rays at `rate` a frame and receives `count`.
float sheetRate(float rate, float samples, float count)
{
    return samples > 0.0 ? mix(rate, count, 1.0 / 16.0) : count;
}

// Mean of a cell and the rays behind it, after `count` rays of mean `light` reach a cell whose
// `mean` stands on `samples` rays. A frame with few rays weighs as little as its rays.
vec4 sheetBlend(vec3 mean, float samples, float rate, vec3 light, float count)
{
    float total = min(samples + count, max(max(rate * SheetFrames, SheetLeast), count));
    return vec4(mix(mean, light, count / total), total);
}

// Project onto the dominant plane. Distinguish opposite faces and parallel
// sheets with much finer depth bins than the spacing along the surface.
vec2 sheetCoordinates(vec3 position, vec3 normal, vec3 origin, out uint plane)
{
    vec3 n = abs(normal);
    int axis = n.x > n.y && n.x > n.z ? 0 : (n.y > n.z ? 1 : 2);
    float pitch = probeCascadeSpacing(0u).x;
    vec3 p = (position - origin) / pitch;
    uvec3 id = floatBitsToUint(origin);
    uint placement = id.x * 1664525u ^ id.y * 1013904223u ^ id.z * 2246822519u;
    plane = uint(int(round(dot(p, normal) * 32.0))) * 7u + uint(axis) * 2u + uint(normal[axis] < 0.0);
    plane ^= floatBitsToUint(pitch) ^ placement;
    return (axis == 0 ? p.yz : (axis == 1 ? p.xz : p.xy)) * 2.0;
}

uint sheetKey(ivec2 cell, uint plane)
{
    uint h = uint(cell.x) * 73856093u ^ uint(cell.y) * 19349663u ^ plane * 83492791u;
    h = (h ^ (h >> 16u)) * 0x7feb352du;
    return max(1u, h ^ (h >> 15u));
}

// Mean light of cell `key` and the rays behind it: its running mean with the rays of this frame.
// `first` is the first frame whose rays still hold.
vec4 sheetCell(uint key, uint frame, uint first)
{
    uint  index   = (key % SheetCells) * 2u;
    vec3  mean    = vec3(0.0);
    float samples = 0.0;
    float rate    = 0.0;
    uvec4 kept    = probeDataTexel(sheetBase(SheetKept) + index);
    if (kept.x == key && kept.y >= first)
    {
        mean    = uintBitsToFloat(probeDataTexel(sheetBase(SheetKept) + index + 1u).rgb);
        samples = uintBitsToFloat(kept.z);
        rate    = uintBitsToFloat(kept.w);
    }

    uvec4 added = probeDataTexel(sheetBase(SheetAdded) + index);
    if (added.x != key || added.z != frame || added.y == 0u)
        return vec4(mean, samples);
    float count = float(min(added.y, 4096u));
    vec3  light = vec3(probeDataTexel(sheetBase(SheetAdded) + index + 1u).rgb) / (1024.0 * count);
    return sheetBlend(mean, samples, sheetRate(rate, samples, count), light, count);
}

// Light behind a sheet in rgb, and in a how far its cells have rays to tell it.
vec4 sheetRadiance(vec3 position, vec3 normal, vec3 origin)
{
    if (probeVolumeTexel(16u).w == 0u)
        return vec4(0.0);
    uint plane;
    vec2 uv = sheetCoordinates(position, normal, origin, plane) - 0.5;
    vec2 f = fract(uv);
    uint frame = probeRays().w;
    uint first = max(probeVolumeTexel(16u).y, probeLightingEdit());
    vec4 sum = vec4(0.0);
    for (int i = 0; i < 4; ++i)
    {
        ivec2 offset = ivec2(i & 1, i >> 1);
        vec2  w      = mix(1.0 - f, f, vec2(offset));
        vec4  cell   = sheetCell(sheetKey(ivec2(floor(uv)) + offset, plane), frame, first);

        // Four rays make a cell count in full: the cells then blend by distance alone, and a cell
        // with many rays does not pull its neighbors to its own light.
        float known = min(cell.a, 4.0) * w.x * w.y;
        sum += vec4(cell.rgb * known, known);
    }
    if (sum.a <= 0.0)
        return vec4(0.0);
    return vec4(sum.rgb * (ProbePi * probeParams().z / sum.a), clamp(sum.a / 4.0, 0.0, 1.0));
}

vec3  probeOffset(uint index)      { return uintBitsToFloat(probeDataTexel(index * ProbeDataTexels).xyz); }
uint  probeState(uint index)       { return probeDataTexel(index * ProbeDataTexels).w; }
ivec3 probeStoredGrid(uint index)  { return ivec3(probeDataTexel(index * ProbeDataTexels + 1u).xyz); }
uint  probeUpdates(uint index)     { return probeDataTexel(index * ProbeDataTexels + 1u).w; }
uint  probePeriod(uint index)      { return probeDataTexel(index * ProbeDataTexels + 2u).y; }
float probeExcess(uint index)      { return uintBitsToFloat(probeDataTexel(index * ProbeDataTexels + 2u).z); }
uint  probeRelit(uint index)       { return probeDataTexel(index * ProbeDataTexels + 2u).w; }

// A change of scale moves even probes whose integer coordinates have not
// changed. Include the scale in the stored key without growing the atlas.
ivec3 probeGridKey(uint cascade, ivec3 grid)
{
    return grid ^ ivec3(int(probeVolumeTexel(9u + cascade * 2u).z));
}

// Reports whether probe `index` was updated at its current grid coordinate `grid`.
bool probeIsCurrent(uint index, ivec3 grid)
{
    // After a stream settles, retry old placements from their grid
    // centers. A zero stamp belongs to a probe still finding its way out.
    uint restart = probeVolumeTexel(8u).w;
    if (restart != 0u)
    {
        uint stamp = probeDataTexel(index * ProbeDataTexels + 2u).x;
        if (stamp != 0u && stamp < restart && any(notEqual(probeOffset(index), vec3(0.0))))
            return false;
    }
    return all(equal(probeStoredGrid(index), probeGridKey(index / probesPerCascade(), grid))) && probeState(index) != ProbeStateFresh;
}

// Fixed rays are deterministic at the same origin in the same scene. A probe that still needs
// to move has no placement stamp, even if its most recent classification was inactive.
bool probePlacementCurrent(uint index, ivec3 grid)
{
    uint state = probeState(index);
    uint stamp = probeDataTexel(index * ProbeDataTexels + 2u).x;
    return (state == ProbeStateActive || state == ProbeStateInactive) && all(equal(probeStoredGrid(index), probeGridKey(index / probesPerCascade(), grid)))
        && stamp != 0u && stamp >= probeVolumeTexel(16u).y;
}

// First-order spherical representation of incident radiance. Each row
// stores the mean of L times direction followed by the mean of L.
mat3x4 probeRadiance(uint address)
{
    uvec4 a = probeDataTexel(address);
    uvec4 b = probeDataTexel(address + 1u);
    return mat3x4(vec4(unpackHalf2x16(a.x), unpackHalf2x16(a.y)),
                  vec4(unpackHalf2x16(a.z), unpackHalf2x16(a.w)),
                  vec4(unpackHalf2x16(b.x), unpackHalf2x16(b.y)));
}

// First angular moment of incident radiance, normalized by its mean luminance.
// Search outwards from the finest grid. Only use this as a proposal density:
// a bright source visible from the probe may be hidden from the receiver.
vec4 probeGuide(vec3 position, vec3 normal, out mat3 momentRGB)
{
    momentRGB = mat3(0.0);
    for (uint level = 0u; level < probeCounts().w; ++level)
    {
        vec3 cell = position * probeCascadeSpacing(level).y + normal * probeParams().y;
        ivec3 grid = ivec3(floor(cell + 0.5));
        if (!probeInCascade(level, grid))
            continue;
        uint index = probeIndexAt(level, grid);
        if (probeState(index) != ProbeStateActive || !probePlacementCurrent(index, grid))
            continue;
        mat3x4 radiance = probeRadiance(probeMomentIndex(index));
        vec4 energy = radiance * vec3(0.2126, 0.7152, 0.0722);
        vec3 moment = energy.xyz / max(energy.w, 1e-8);
        float contrast = length(moment);
        if (contrast > 1e-4 && dot(moment, normal) > 0.0)
        {
            momentRGB = mat3(radiance) * probeParams().z;
            return vec4(moment / contrast, min(contrast, 1.0));
        }
    }
    return vec4(normal, 0.0);
}

// Returns the world position of probe `index` at grid coordinate `grid`, relocated once it was
// updated there.
vec3 probePosition(uint index, ivec3 grid)
{
    uint cascade = index / probesPerCascade();
    vec3 result  = vec3(grid) * probeCascadeSpacing(cascade).x;
    return probeIsCurrent(index, grid) ? result + probeOffset(index) : result;
}

// Octahedral mapping of the unit sphere onto the square from -1 to 1 (Cigolle et al. 2014).
float probeSignNotZero(float value) { return value >= 0.0 ? 1.0 : -1.0; }

vec2 probeOctEncode(vec3 direction)
{
    vec2 p = direction.xy / (abs(direction.x) + abs(direction.y) + abs(direction.z));
    if (direction.z < 0.0)
        p = (1.0 - abs(p.yx)) * vec2(probeSignNotZero(p.x), probeSignNotZero(p.y));
    return p;
}

vec3 probeOctDecode(vec2 p)
{
    vec3 result = vec3(p, 1.0 - abs(p.x) - abs(p.y));
    if (result.z < 0.0)
        result.xy = (1.0 - abs(result.yx)) * vec2(probeSignNotZero(result.x), probeSignNotZero(result.y));
    return normalize(result);
}

// Returns point `index` of `count` spread over the unit sphere along a spherical Fibonacci spiral.
vec3 probeSphericalFibonacci(uint index, uint count)
{
    float phi      = 2.0 * ProbePi * fract((float(index) + 0.5) * 0.6180339887498949);
    float cosTheta = 1.0 - (2.0 * float(index) + 1.0) / float(count);
    float sinTheta = sqrt(clamp(1.0 - cosTheta * cosTheta, 0.0, 1.0));
    return vec3(cos(phi) * sinTheta, sin(phi) * sinTheta, cosTheta);
}

// Fixed rays keep their directions for classification and relocation.
vec3 probeFixedRayDirection(uint ray)
{
#ifdef PROBE_DIRECTION_TABLE
    return uintBitsToFloat(probeScheduleTexel(probeDirectionBase() + ray).xyz);
#else
    return probeSphericalFibonacci(ray, probeRays().y);
#endif
}

// Rotate a different ray pattern in nearby probes. Otherwise they can all miss the same
// opening on one frame and see it on the next, making a patch of indirect light pulse.
vec3 probeRayDirection(uint probe, uint ray)
{
    uvec4 rays  = probeRays();
    uint  fixedRays = rays.y;
    if (ray < fixedRays)
        return probeFixedRayDirection(ray);
#ifdef PROBE_DIRECTION_TABLE
    vec3 d = uintBitsToFloat(probeScheduleTexel(probeDirectionBase() + ray).xyz);
#else
    vec3 d = probeSphericalFibonacci(ray - fixedRays, rays.x - fixedRays);
#endif
    uint pattern = ((probe ^ (probe >> 3u)) * 0x9e3779b9u) >> 30u;
    vec2 flip = vec2(1.0) - 2.0 * vec2(pattern & 1u, pattern >> 1u);
    d *= vec3(flip, flip.x * flip.y);
    return vec3(dot(uintBitsToFloat(probeVolumeTexel(5u).xyz), d),
                dot(uintBitsToFloat(probeVolumeTexel(6u).xyz), d),
                dot(uintBitsToFloat(probeVolumeTexel(7u).xyz), d));
}

// Returns the first interior texel of the tile of probe `index` in an atlas of maps `texels` across.
// Local light and sky follow irradiance and unbordered direct history.
uint probeLocalOffset()
{
    return probeStorage().z * probeCounts().w * (ProbeIrradianceTexels * 2u + 2u);
}

uint probeSkyOffset()
{
    return probeStorage().z * probeCounts().w * (ProbeIrradianceTexels * 3u + 4u);
}

uvec2 probeTileOrigin(uint index, uint texels)
{
    uvec3 counts  = probeStorage().xyz;
    uint  columns = counts.x * counts.y;
    return uvec2(index % columns, index / columns) * (texels + 2u) + 1u;
}

// Returns the atlas coordinates of `direction` in the map of probe `index`, `texels` across, in
// an atlas whose size is one over `scale`.
vec2 probeAtlasUv(uint index, vec3 direction, uint texels, vec2 scale)
{
    vec2 octahedral = (probeOctEncode(direction) * 0.5 + 0.5) * float(texels);
    return (vec2(probeTileOrigin(index, texels)) + octahedral) * scale;
}

#ifdef PRISM_PROBE_VERIFY
// Test the segment to the relocated probe from the real receiver. The larger
// DDGI bias used to sample depth moments can itself cross a nearby wall.
float probeSegmentVisibility(vec3 position, vec3 normal, vec3 toCenter)
{
    vec3 origin = traceOffset(position, normal, normal);
    vec3 ray = toCenter - (origin - position);
    float reach = length(ray);
    if (reach <= TraceEpsilon)
        return 1.0;

    vec4 guard = traceGuard;
    traceGuard = vec4(normal, 1.0);
    bool blocked = traceAny(origin, ray / reach, reach - TraceEpsilon);
    traceGuard = guard;
    return blocked ? 0.0 : 1.0;
}
#endif

// Cell of eight probes around a surface point, and the place of the point in it.
struct ProbeCell
{
    ivec3 base;
    vec3  alpha;
    vec3  biased;
};

// Sample on the outward side of the surface at a world-space position independent of the camera.
ProbeCell probeCell(uint cascade, vec3 position, vec3 normal)
{
    ProbeCell result;
    float spacing = probeCascadeSpacing(cascade).x;
    result.biased = position + normal * probeParams().y * min(spacing, uintBitsToFloat(probeVolumeTexel(9u).w));
    vec3 cell     = result.biased / spacing;
    result.base   = ivec3(floor(cell));
    result.alpha  = cell - vec3(result.base);
    return result;
}

ivec3 probeCorner(uint corner)
{
    return ivec3(corner & 1u, (corner >> 1) & 1u, (corner >> 2) & 1u);
}

// Returns the trilinear weight of a corner.
float probeInfluence(ProbeCell cell, uint corner)
{
    vec3 trilinear = mix(1.0 - cell.alpha, cell.alpha, vec3(probeCorner(corner)));
    return trilinear.x * trilinear.y * trilinear.z;
}

// Returning probes already hold their history. Blend genuinely new tiles
// over several updates where a coarser cascade can supply the missing light.
float probeWarmup(uint cascade, uint updates)
{
    uvec3 counts  = probeCounts().xyz;
    bool  handoff = cascade + 1u < probeCounts().w && probesPerCascade() != counts.x * counts.y * counts.z;
    return handoff ? smoothstep(0.0, 6.0, float(updates)) : min(float(updates) / 2.0, 1.0);
}

// Returns the irradiance and usable trilinear coverage of a cascade at a surface.
vec3 probeCascadeIrradiance(uint cascade, vec3 position, vec3 normal, vec2 diffuseUv, vec2 specularUv,
                            bool sampleDiffuse, bool sampleSpecular, bool directional, out vec3 specular, out vec4 sky, out float coverage,
                            bool verify, out vec4 diagnostics, out float verified)
{
    diagnostics = vec4(0.0);
    verified = 0.0;
    const float minimumWrapWeight = 0.2;
    uvec4 atlases = probeAtlases();
    vec4  scale   = probeAtlasScale();
    float spacing = probeCascadeSpacing(cascade).x;

    ProbeCell cell = probeCell(cascade, position, normal);
    ivec3 base     = cell.base;
    vec3  biased   = cell.biased;
    ivec3 counts = ivec3(probeCounts().xyz);
    ivec3 storageCounts = ivec3(probeStorage().xyz);
    ivec3 origin = probeCascadeOrigin(cascade);
    ivec3 firstTile = probeWrap(base, storageCounts);
    uint columns = uint(storageCounts.x * storageCounts.y);
    vec3 sum = vec3(0.0);
    specular = vec3(0.0);
    sky = vec4(0.0);
    // Square-root interpolation hides the grid in the displayed image. Repeating it
    // at every bounce suppresses isolated bright samples from small mesh lights.
#ifdef PROBE_TRACES
    bool propagateEmission = traceFrame.counts.x != 0u;
#else
    const bool propagateEmission = false;
#endif
    float weightSum = 0.0;
    float visibleCoverage = 0.0;
    float eligible = 0.0;
    coverage = 0.0;
    for (uint corner = 0u; corner < 8u; corner++)
    {
        ivec3 offset = probeCorner(corner);
        ivec3 grid   = base + offset;
        ivec3 local = grid - origin;
        if (any(lessThan(local, ivec3(0))) || any(greaterThanEqual(local, counts)))
            continue;

        float influence = probeInfluence(cell, corner);
        if (influence <= 0.0)
            continue;

        // The neighboring probes are consecutive on each toroidal axis. Wrap the first
        // corner once, then derive atlas and data addresses from the same tile coordinates.
        ivec3 storage = firstTile + offset;
        storage = mix(storage, ivec3(0), equal(storage, storageCounts));
        uvec2 tile = uvec2(storage.x + storageCounts.x * storage.y, storage.z + int(cascade) * storageCounts.z);
        uint index = tile.y * columns + tile.x;
        uvec4 update = probeDataTexel(index * ProbeDataTexels + 1u);
        uvec4 placement = probeDataTexel(index * ProbeDataTexels);
        uint state = all(equal(ivec3(update.xyz), probeGridKey(cascade, grid))) ? placement.w : ProbeStateFresh;
        // A cell classified as empty or inside geometry has no missing irradiance to fill.
        // Fresh and pending probes still take their share as their lighting settles.
        if (state == ProbeStateInactive)
            continue;
        eligible += influence;
        if (state != ProbeStateActive || update.w == 0u)
            continue;

        float covered = influence * probeWarmup(cascade, update.w);
        coverage += covered;
        vec3 toCenter = vec3(grid) * spacing + uintBitsToFloat(placement.xyz) - position;
        float alongNormal = dot(toCenter, normal);
        // The plane fade and the clear weight are both zero behind the
        // receiver. Keep coverage but skip the visibility and light taps.
        if (!verify && alongNormal <= -0.15 * spacing)
            continue;

        // Octahedral coordinates are homogeneous:
        // visibility needs the direction ratios, not a second unit-length vector.
        vec3 toProbe = vec3(grid) * spacing + uintBitsToFloat(placement.xyz) - biased;
        float distance = length(toProbe);
        vec3 visibilityRay = distance > 1e-6 ? -toProbe : -normal;
        vec2 visibilityOrigin = vec2(tile * (ProbeVisibilityTexels + 2u) + 1u);
        vec2 visibilityDirection = (probeOctEncode(visibilityRay) * 0.5 + 0.5) * float(ProbeVisibilityTexels);
        vec2 moments = probeSampleAtlas(atlases.y, atlases.z, (visibilityOrigin + visibilityDirection) * scale.zw).rg;

        float facing = alongNormal * inversesqrt(max(dot(toCenter, toCenter), 1e-12));
        float wrap = 0.5 * (facing + 1.0);
        float weight = wrap * wrap + minimumWrapWeight;

        // Only a receiver beyond the mean depth needs Chebyshev attenuation. Guard
        // zero variance and zero excess, which occur together at an unoccluded probe.
        float excess = max(distance * probeCascadeSpacing(cascade).y - moments.x, 0.0);
        // Keep the depth spread small at grazing angles: at a beam edge the
        // filter mixes nearby hits with distant sky, which would let light leak.
        // A probe looking nearly straight into the receiving surface can see a
        // perpendicular surface in the same angular footprint. Allow the spread
        // of those distances when the probe is well in front of the receiver.
        float maxDeviation = mix(0.05, 0.20,
                                 smoothstep(0.75, 0.95, facing) * smoothstep(0.35, 0.70, alongNormal / spacing));
        float variance = clamp(moments.y - moments.x * moments.x, 0.0, maxDeviation * maxDeviation);
        float bound = excess > 0.0 ? variance / (variance + excess * excess) : 1.0;
        weight *= bound * bound * bound;
        // The visibility lobe can straddle the roof at a corner. Fade probes behind
        // the receiver plane over half the default bias, keeping their coverage so
        // the environment cannot replace the blocked light.
        weight *= smoothstep(-0.15 * spacing, 0.0, alongNormal);
        float crush = min(weight * 5.0, 1.0);
        weight *= crush * crush;

        // A probe that sees the front of the receiver can reconstruct its light
        // even when most of this cell's other probes are behind a nearby wall.
        // Count its interpolation support so a probe entering at zero weight
        // cannot abruptly change the normalization.
        float clear = smoothstep(0.65, 0.95, bound) * smoothstep(0.1, 0.45, facing);
        visibleCoverage += covered * clear;
        weight *= covered;

        vec2 irradianceOrigin = vec2(tile * (ProbeIrradianceTexels + 2u) + 1u);
        if (sampleDiffuse && weight != 0.0)
        {
            vec3 irradiance = probeSampleAtlas(atlases.x, atlases.z, (irradianceOrigin + diffuseUv) * scale.xy).rgb;
            irradiance = max(irradiance, vec3(0.0));
            vec3 encoded = propagateEmission ? irradiance : sqrt(irradiance);
            sum += encoded * weight;
        }

        diagnostics.z += covered * bound;
#ifdef PRISM_PROBE_VERIFY
        if (verify)
        {
            float visible = probeSegmentVisibility(position, normal, toCenter);
            diagnostics.w += covered * abs(bound - visible);
            verified += covered * visible;
        }
#endif
        if (sampleSpecular && weight != 0.0)
        {
            vec2 pixel = irradianceOrigin + specularUv;
            vec3 reflected;
            if (directional)
            {
                vec2 localUv = (pixel + vec2(0.0, float(probeLocalOffset()))) * scale.xy;
                vec2 skyUv = (pixel + vec2(0.0, float(probeSkyOffset()))) * scale.xy;
                reflected = probeSampleAtlas(atlases.x, atlases.z, localUv).rgb;
                vec4 incoming = probeSampleAtlas(atlases.x, atlases.z, skyUv);
                sky += vec4(sqrt(max(incoming.rgb, vec3(0.0))), incoming.a) * weight;
            }
            else
                reflected = probeSampleAtlas(atlases.x, atlases.z, pixel * scale.xy).rgb;
            specular += sqrt(max(reflected, vec3(0.0))) * weight;
        }
        weightSum += weight;
    }

    if (coverage <= 0.0)
        return vec3(0.0);

    // A normalization by weight alone cancels visibility when every active probe is hidden.
    // Keep an occlusion floor where the volume lacks a clear view of the receiver.
    // Keep the coverage of blocked probes so the environment cannot replace their shadow.
    float confidence = smoothstep(0.01, 0.15, visibleCoverage / coverage);
    float normalizer = max(weightSum, minimumWrapWeight * coverage * mix(1.0, 0.125, confidence));
    diagnostics.xy = vec2(confidence, weightSum / coverage);
    diagnostics.zw /= coverage;
    if (verify)
    {
        verified /= coverage;
    }
    coverage /= max(eligible, 0.125);
    sky /= normalizer;
    sky.rgb *= sky.rgb;
    specular /= normalizer;
    specular *= specular;
    vec3 result = sum / normalizer;
    // Keep the same squared visibility attenuation when the normalization floor applies.
    return propagateEmission ? result * (weightSum / normalizer) : result * result;
}

// Returns how fully `cascade` covers `position`. Fade the fine grid into the next grid over two
// cells to suppress abrupt changes between their estimates of the same surface. The last grid
// reaches one cell beyond its outer probes, where the probes it holds can still light a point.
float probeCascadeCoverage(uint cascade, vec3 position)
{
    float spacing = probeCascadeSpacing(cascade).x;
    vec3  low     = vec3(probeCascadeOrigin(cascade)) * spacing;
    vec3  high    = low + vec3(probeCounts().xyz - 1u) * spacing;
    vec3  inside  = min(position - low, high - position) / spacing;
    float nearest = min(inside.x, min(inside.y, inside.z));
    if (cascade + 1u == probeCounts().w)
        return clamp(nearest + 1.0, 0.0, 1.0);

    // Grids need room for the transition on both sides and an interior at full coverage.
    if (cascade == 0u && all(greaterThanEqual(probeCounts().xyz, uvec3(6u))))
        return smoothstep(0.0, 2.0, nearest);

    return clamp(nearest, 0.0, 1.0);
}

// Returns the coverage of `gatherProbeLobes` at a surface point, from the probe data alone.
float sampleProbeCoverage(vec3 position, vec3 normal)
{
    uint  cascades  = probeCounts().w;
    ivec3 counts    = ivec3(probeCounts().xyz);
    ivec3 storageCounts = ivec3(probeStorage().xyz);
    uint columns = uint(storageCounts.x * storageCounts.y);
    float remaining = 1.0;
    for (uint cascade = 0u; cascade < cascades && remaining > 1e-5; cascade++)
    {
        float inside = probeCascadeCoverage(cascade, position);
        if (inside <= 0.0)
            continue;

        ProbeCell cell     = probeCell(cascade, position, normal);
        ivec3 origin = probeCascadeOrigin(cascade);
        ivec3 firstTile = probeWrap(cell.base, storageCounts);
        float     eligible = 0.0;
        float     coverage = 0.0;
        for (uint corner = 0u; corner < 8u; corner++)
        {
            ivec3 offset = probeCorner(corner);
            ivec3 grid   = cell.base + offset;
            ivec3 local  = grid - origin;
            if (any(lessThan(local, ivec3(0))) || any(greaterThanEqual(local, counts)))
                continue;

            float influence = probeInfluence(cell, corner);
            ivec3 storage = firstTile + offset;
            storage = mix(storage, ivec3(0), equal(storage, storageCounts));
            uvec2 tile = uvec2(storage.x + storageCounts.x * storage.y, storage.z + int(cascade) * storageCounts.z);
            uint index = tile.y * columns + tile.x;
            uvec4 update = probeDataTexel(index * ProbeDataTexels + 1u);
            uint state = all(equal(ivec3(update.xyz), probeGridKey(cascade, grid))) ? probeState(index) : ProbeStateFresh;
            uint updates = update.w;
            if (state == ProbeStateInactive)
                continue;
            eligible += influence;
            if (state == ProbeStateActive && updates != 0u)
                coverage += influence * probeWarmup(cascade, updates);
        }

        remaining -= inside * clamp(coverage / max(eligible, 0.125), 0.0, 1.0) * remaining;
    }

    return 1.0 - remaining;
}

// Returns the share of a glossy reflection that the probes give instead of the traced rays. Their
// lobe is more stable for broad reflections: fade out the per-pixel rays as roughness grows, over
// a higher range for conductors, whose lighting depends on the reflected lobe alone.
float probeReflectionShare(float roughness, float metallic)
{
    // The directional probe lobe already spans rough dielectric reflections.
    // Keep dedicated rays longer for conductors, especially polished metal.
    return smoothstep(0.28, 0.46, roughness - 0.22 * metallic);
}

// Visibility belongs to the receiving surface. Changing a lobe direction reads a different
// texel of the same visible probes, without moving the receiver across a wall or a grid cell.
vec4 gatherProbeLobes(vec3 position, vec3 normal, vec3 diffuseDirection, vec3 specularDirection,
                      bool sampleDiffuse, bool sampleSpecular, bool directional, out vec3 specular, out vec4 sky,
                      bool verify, out vec4 diagnostics, out float verified)
{
    diagnostics = vec4(0.0);
    verified = 0.0;
    uint  cascades  = probeCounts().w;
    vec3  result    = vec3(0.0);
    vec2 diffuseUv = (probeOctEncode(diffuseDirection) * 0.5 + 0.5) * float(ProbeIrradianceTexels);
    vec2 specularUv = sampleSpecular ? (probeOctEncode(specularDirection) * 0.5 + 0.5) * float(ProbeIrradianceTexels) : vec2(0.0);
    specular = vec3(0.0);
    sky = vec4(0.0);
    float remaining = 1.0;
    for (uint cascade = 0u; cascade < cascades && remaining > 1e-5; cascade++)
    {
        float coverage = probeCascadeCoverage(cascade, position);
        if (coverage <= 0.0)
            continue;

        float available;
        vec3 reflected;
        vec4 reflectedSky;
        vec4 metrics;
        float tested;
        vec3 irradiance = probeCascadeIrradiance(cascade, position, normal, diffuseUv, specularUv,
                                                sampleDiffuse, sampleSpecular, directional, reflected, reflectedSky, available,
                                                verify, metrics, tested);
        float share = coverage * clamp(available, 0.0, 1.0) * remaining;
        diagnostics += metrics * share;
        verified += tested * share;
        result    += irradiance * share;
        specular  += reflected * share;
        sky += reflectedSky * share;
        remaining -= share;
    }

    float covered = 1.0 - remaining;
    // Transport remains in physical units. Gain applies once at display.
#ifdef PROBE_TRACES
    float intensity = covered > 0.0 ? 1.0 / covered : 0.0;
#else
    float intensity = covered > 0.0 ? probeParams().z / covered : 0.0;
#endif
    if (covered > 0.0)
    {
        diagnostics /= covered;
        verified /= covered;
        sky.a /= covered;
    }
    specular *= intensity;
    sky.rgb *= intensity;
    return vec4(result * intensity, covered);
}

// Diagnostics follow the same cascade handoff as irradiance. Report confidence,
// relative weight, mean depth bound and mean absolute error against segment rays.
// With PRISM_PROBE_VERIFY and verify enabled, verified holds the mean traced visibility. Otherwise it is zero.
vec4 sampleProbeDiagnostics(vec3 position, vec3 normal, bool verify, out vec4 diagnostics, out float verified)
{
    vec3 unused;
    vec4 sky;
    return gatherProbeLobes(position, normal, normal, normal, true, false, false, unused, sky, verify, diagnostics, verified);
}

// Without `sampleDiffuse`, the irradiance is black and its coverage and the specular lobe stand.
vec4 sampleProbeTransport(vec3 position, vec3 normal, vec3 diffuseDirection, vec3 specularDirection,
                      bool sampleDiffuse, bool sampleSpecular, bool directional, out vec3 specular, out vec4 sky)
{
    vec4 diagnostics;
    float verified;
    return gatherProbeLobes(position, normal, diffuseDirection, specularDirection, sampleDiffuse, sampleSpecular,
                            directional, specular, sky, false, diagnostics, verified);
}

vec4 sampleProbeLobes(vec3 position, vec3 normal, vec3 diffuseDirection, vec3 specularDirection,
                      bool sampleSpecular, bool directional, out vec3 specular)
{
    vec4 sky;
    vec4 probes = sampleProbeTransport(position, normal, diffuseDirection, specularDirection,
                                       true, sampleSpecular, directional, specular, sky);
    specular += sky.rgb;
    return probes;
}

vec4 sampleProbeIrradiance(vec3 position, vec3 normal, vec3 direction)
{
    vec3 unused;
    return sampleProbeLobes(position, normal, direction, direction, false, false, unused);
}

vec4 sampleProbeIrradiance(vec3 position, vec3 normal)
{
    return sampleProbeIrradiance(position, normal, normal);
}

vec4 sampleProbeRadiance(vec3 position, vec3 normal, vec3 direction)
{
    vec3 reflected;
    vec4 probes = sampleProbeLobes(position, normal, direction, direction, true, true, reflected);
    return vec4(reflected / ProbePi, probes.a);
}

#endif
