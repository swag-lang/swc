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
//     4       hysteresis per frame, bias over spacing, intensity, unused
//     5..7    rows of the rotation of the random rays of this frame
//     8 + 2c  cascade c: world grid coordinate of its first probe; then spacing, one over spacing
//     16      schedule buffer (descriptor), then unused
//
// The probe data holds three texels per probe: the relocation offset and the state; the world
// grid coordinate the probe was last traced at and the number of traces since it got there; the
// frame of its last blend, the frames between its last two blends, how far its last irradiance
// update lay beyond its noise, and the number of blends since it got there. A probe whose stored
// coordinate is not its current one entered the volume since: it is fresh, and gives no light
// until its first update.
//
// The including stage provides three functions before this file:
//
//     uvec4 probeVolumeTexel(uint index);                          texel of the constants
//     uvec4 probeDataTexel(uint index);                            texel of the probe data
//     vec4  probeSampleAtlas(uint texture, uint sampler, vec2 uv); bilinear sample at level zero
//
// and gets, for shading:
//
//     vec4 sampleProbeIrradiance(vec3 position, vec3 normal, vec3 view);
//         irradiance arriving at a surface point of normal `normal` seen along `view` (unit vector
//         from the point to the eye), in .rgb, and in .a how much the volumes cover the point, from
//         zero to one; the caller blends the rest from the environment.
//     vec4 sampleProbeRadiance(vec3 position, vec3 direction);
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
const float ProbePi               = 3.14159265358979;

// Volume constants.
uvec4 probeCounts()       { return probeVolumeTexel(0u); }
uvec4 probeRays()         { return probeVolumeTexel(1u); }
uvec4 probeAtlases()      { return probeVolumeTexel(2u); }
vec4  probeAtlasScale()   { return uintBitsToFloat(probeVolumeTexel(3u)); }
vec4  probeParams()       { return uintBitsToFloat(probeVolumeTexel(4u)); }
ivec3 probeCascadeOrigin(uint cascade) { return ivec3(probeVolumeTexel(8u + cascade * 2u).xyz); }
vec2  probeCascadeSpacing(uint cascade) { return uintBitsToFloat(probeVolumeTexel(9u + cascade * 2u).xy); }

uint probesPerCascade()
{
    uvec4 counts = probeCounts();
    return counts.x * counts.y * counts.z;
}

// Returns the storage coordinate of probe `index` in its cascade.
uvec3 probeStorageOf(uint index)
{
    uvec3 counts = probeCounts().xyz;
    uint  local  = index % probesPerCascade();
    return uvec3(local % counts.x, (local / counts.x) % counts.y, local / (counts.x * counts.y));
}

// Returns `value` modulo `count`, from zero to `count - 1` whatever its sign; GLSL leaves `%` of
// a negative operand undefined.
ivec3 probeWrap(ivec3 value, ivec3 count)
{
    return value - count * ivec3(floor(vec3(value) / vec3(count)));
}

// Returns the world grid coordinate of probe `index`.
ivec3 probeGridOf(uint index)
{
    uint  cascade = index / probesPerCascade();
    ivec3 counts  = ivec3(probeCounts().xyz);
    ivec3 origin  = probeCascadeOrigin(cascade);
    return origin + probeWrap(ivec3(probeStorageOf(index)) - origin, counts);
}

// Returns the probe of `cascade` at world grid coordinate `grid`, which the cascade holds.
uint probeIndexAt(uint cascade, ivec3 grid)
{
    uvec3 counts  = probeCounts().xyz;
    uvec3 storage = uvec3(probeWrap(grid, ivec3(counts)));
    return cascade * probesPerCascade() + storage.x + counts.x * (storage.y + counts.y * storage.z);
}

// Reports whether `cascade` holds the probe at world grid coordinate `grid`.
bool probeInCascade(uint cascade, ivec3 grid)
{
    ivec3 offset = grid - probeCascadeOrigin(cascade);
    return all(greaterThanEqual(offset, ivec3(0))) && all(lessThan(offset, ivec3(probeCounts().xyz)));
}

// Probe data.
const uint ProbeDataTexels = 3u;
vec3  probeOffset(uint index)      { return uintBitsToFloat(probeDataTexel(index * ProbeDataTexels).xyz); }
uint  probeState(uint index)       { return probeDataTexel(index * ProbeDataTexels).w; }
ivec3 probeStoredGrid(uint index)  { return ivec3(probeDataTexel(index * ProbeDataTexels + 1u).xyz); }
uint  probeUpdates(uint index)     { return probeDataTexel(index * ProbeDataTexels + 1u).w; }
uint  probePeriod(uint index)      { return probeDataTexel(index * ProbeDataTexels + 2u).y; }
float probeExcess(uint index)      { return uintBitsToFloat(probeDataTexel(index * ProbeDataTexels + 2u).z); }
uint  probeBlends(uint index)      { return probeDataTexel(index * ProbeDataTexels + 2u).w; }

// Reports whether probe `index` was updated at its current grid coordinate `grid`.
bool probeIsCurrent(uint index, ivec3 grid)
{
    return all(equal(probeStoredGrid(index), grid)) && probeUpdates(index) > 0u;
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

// Returns the direction of ray `ray` of an update: the fixed rays keep theirs, the others turn
// with the rotation of the frame.
vec3 probeRayDirection(uint ray)
{
    uvec4 rays  = probeRays();
    uint  fixedRays = rays.y;
    if (ray < fixedRays)
        return probeSphericalFibonacci(ray, fixedRays);
    vec3 d = probeSphericalFibonacci(ray - fixedRays, rays.x - fixedRays);
    return vec3(dot(uintBitsToFloat(probeVolumeTexel(5u).xyz), d),
                dot(uintBitsToFloat(probeVolumeTexel(6u).xyz), d),
                dot(uintBitsToFloat(probeVolumeTexel(7u).xyz), d));
}

// Returns the first interior texel of the tile of probe `index` in an atlas of maps `texels` across.
uvec2 probeTileOrigin(uint index, uint texels)
{
    uvec3 counts  = probeCounts().xyz;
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

// Returns the irradiance cascade `cascade` gives at `position` and the sum of the weights of
// its probes; the sum is zero where no probe of the cascade lights the point.
vec3 probeCascadeIrradiance(uint cascade, vec3 position, vec3 normal, vec3 view, out float weightSum)
{
    uvec4 atlases = probeAtlases();
    vec4  scale   = probeAtlasScale();
    float spacing = probeCascadeSpacing(cascade).x;

    // The surface moves off itself toward the viewer, mostly, and along its normal, which keeps
    // the visibility test from catching the surface itself (Majercik et al. 2021).
    vec3  biased = position + (normal * 0.2 + view * 0.8) * probeParams().y * spacing;
    vec3  cell   = biased / spacing;
    ivec3 base   = ivec3(floor(cell));
    vec3  alpha  = cell - vec3(base);

    vec3 sum  = vec3(0.0);
    weightSum = 0.0;
    for (uint corner = 0u; corner < 8u; corner++)
    {
        ivec3 offset = ivec3(corner & 1u, (corner >> 1) & 1u, (corner >> 2) & 1u);
        ivec3 grid   = base + offset;
        if (!probeInCascade(cascade, grid))
            continue;

        uint index = probeIndexAt(cascade, grid);
        if (!probeIsCurrent(index, grid) || probeState(index) != ProbeStateActive)
            continue;

        vec3  probe        = probePosition(index, grid);
        vec3  toProbe      = probe - biased;
        float distance     = length(toProbe);
        toProbe           /= max(distance, 1e-6);

        // Probes behind the surface count less: a smooth backface term.
        float wrap   = (dot(normalize(probe - position), normal) + 1.0) * 0.5;
        float weight = wrap * wrap + 0.2;

        // Chebyshev's inequality on the mean and mean square distance the probe sees toward the
        // point: a probe behind a wall from the point sees nearer surfaces than the point.
        vec2  moments = probeSampleAtlas(atlases.y, atlases.z, probeAtlasUv(index, -toProbe, ProbeVisibilityTexels, scale.zw)).rg;
        float mean    = moments.x;
        if (distance > mean)
        {
            float variance  = abs(moments.x * moments.x - moments.y);
            float excess    = distance - mean;
            float chebyshev = variance / (variance + excess * excess);
            weight *= max(chebyshev * chebyshev * chebyshev, 0.0);
        }

        weight = max(weight, 1e-6);

        // Weights below a threshold fall off faster: light leaking through a thin wall is crushed.
        const float crush = 0.2;
        if (weight < crush)
            weight *= weight * weight / (crush * crush);

        vec3 trilinear = mix(1.0 - alpha, alpha, vec3(offset));
        weight *= max(trilinear.x * trilinear.y * trilinear.z, 1e-4);

        // Interpolated in the square root of irradiance, which hides the grid (Majercik et al. 2019).
        vec3 irradiance = probeSampleAtlas(atlases.x, atlases.z, probeAtlasUv(index, normal, ProbeIrradianceTexels, scale.xy)).rgb;
        sum       += sqrt(max(irradiance, vec3(0.0))) * weight;
        weightSum += weight;
    }

    if (weightSum <= 0.0)
        return vec3(0.0);
    vec3 result = sum / weightSum;
    return result * result;
}

// Returns how fully `cascade` covers `position`. An inner cascade covers fully what lies a cell
// inside its outer probes, and less toward them, so that the next cascade takes over smoothly;
// the last one covers fully up to its outer probes, and less over one cell beyond them, where
// the probes it holds still light a point.
float probeCascadeCoverage(uint cascade, vec3 position)
{
    float spacing = probeCascadeSpacing(cascade).x;
    vec3  low     = vec3(probeCascadeOrigin(cascade)) * spacing;
    vec3  high    = low + vec3(probeCounts().xyz - 1u) * spacing;
    vec3  inside  = min(position - low, high - position) / spacing;
    float margin  = cascade + 1u == probeCounts().w ? 1.0 : 0.0;
    return clamp(min(inside.x, min(inside.y, inside.z)) + margin, 0.0, 1.0);
}

vec4 sampleProbeIrradiance(vec3 position, vec3 normal, vec3 view)
{
    uint  cascades  = probeCounts().w;
    vec3  result    = vec3(0.0);
    float remaining = 1.0;
    for (uint cascade = 0u; cascade < cascades && remaining > 0.0; cascade++)
    {
        float coverage = probeCascadeCoverage(cascade, position);
        if (coverage <= 0.0)
            continue;

        float weightSum;
        vec3  irradiance = probeCascadeIrradiance(cascade, position, normal, view, weightSum);
        if (weightSum <= 0.0)
            continue;

        float share = coverage * remaining;
        result    += irradiance * share;
        remaining -= share;
    }

    float covered = 1.0 - remaining;
    return vec4(covered > 0.0 ? result * (probeParams().z / covered) : vec3(0.0), covered);
}

vec4 sampleProbeRadiance(vec3 position, vec3 direction)
{
    vec4 irradiance = sampleProbeIrradiance(position, direction, direction);
    return vec4(irradiance.rgb / ProbePi, irradiance.a);
}

#endif
