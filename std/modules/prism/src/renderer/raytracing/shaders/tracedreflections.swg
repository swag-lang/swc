#global internal
#global namespace Shading

// What the passes of the traced reflections share: their parameters, and the layout of the rays that they exchange.
//
// The trace writes two images at the ray resolution, one ray per texel:
//
//     rays      Rgba32Float   a hit: its world position, then 1; a miss: its direction, then 0;
//                             no ray (the sky, a surface rougher than the traced lobes): -1 in W;
//                             a surface whose reflection the probes give: -2 in W
//     radiance  Rgba16Float   the light the ray brings back from either screen or scene.
//
// The screen pass stores the direction of each pending scene ray here and puts its cell index
// in the compact list. The scene pass reads that direction before replacing the result.

// Parameters of the passes, one record of a storage buffer.
struct ReflectionParameters
{
    raySize:         U32x2     // Texels of the rays.
    scale:           u32       // Full-resolution texels per ray texel along each axis: 1 or 2.
    samples:         u32       // Rays of neighboring texels the resolve reuses, from 1 to 8.
    maxRoughness:    f32       // Roughest perceptual roughness that traces rays.
    screenRoughness: f32       // Roughest that keeps the screen-space hits; negative when the frame has none.
    distance:        f32       // Longest traced ray, in world units.
    screenDistance:  f32       // Longest screen-space ray.
    screenThickness: f32       // Depth behind a surface the screen tracer counts as a hit, relative to its depth.
    roughnessFade:   f32       // Width of the transition to the probe reflection.
    iterations:      u32       // Maximum steps of a screen-space ray.
    minWeight:       f32       // Neighbor weight floor relative to the center sample.
}

func reflectionParameters(parameters: ConstElements!{ReflectionParameters})->ReflectionParameters => parameters[0]

impl ReflectionParameters
{
    // At the hybrid cutoff, hand screen hits to the scene rays while both can still answer.
    mtd const screenShare(roughness: f32)->f32
    {
        const HandoffWidth = 0.1_f32
        if roughness > .screenRoughness
        {
            return 0
        }

        if .screenRoughness <= 0 or .maxRoughness < .screenRoughness
        {
            return 1
        }

        let start = Swag.max(.screenRoughness - HandoffWidth, 0)
        return 1 - smoothstep(start, .screenRoughness, roughness)
    }
}

// Either raster can lose the hit while the other still has a sample. Take their shared coverage
// so a moving hit fades in the raster it leaves, with the same fade for a stationary hit.
func reflectionHistoryCoverage(current, previous: F32x2)->f32
{
    const Margin = 0.05_f32
    return Swag.min(borderFade(current, Margin), borderFade(previous, Margin))
}

// What precedes the compact list of ray cell indices in its buffer: the arguments of the
// indirect dispatch, then its count.
struct ReflectionMissHeader
{
    groupsX, groupsY, groupsZ, count: u32
}

// Offset of the cell indices after the header, in u32 elements.
const ReflectionMissOffset = cast(u32, #sizeof(ReflectionMissHeader) / #sizeof(u32))

const ReflectionSceneGroupSize     = 64_u32
private const ReflectionMaxDispatch = 65535_u32
const ReflectionSingleRowCapacity   = ReflectionSceneGroupSize * ReflectionMaxDispatch

// Reserves `count` consecutive misses. When every possible miss fits in one dispatch row,
// grow that row here so small signals need no grid calculation after compaction.
func reserveReflectionMisses(buffer, count, finalize: u32)->u32
{
    let header = writableAt!{ReflectionMissHeader}(buffer)
    let base   = Swag.Shader.atomicAdd(ref header[0].count, count)
    if finalize == 0
    {
        let groups = (base + count - 1) / ReflectionSceneGroupSize + 1
        discard Swag.Shader.atomicMax(ref header[0].groupsX, groups)
    }

    return base
}

// Finishes the grid from the compacted count, with fewer idle groups than dispatch rows.
func finishReflectionMisses(header: *ReflectionMissHeader)
{
    if header.count == 0
    {
        return
    }

    let groups = (header.count - 1) / ReflectionSceneGroupSize + 1
    let rows = (groups - 1) / ReflectionMaxDispatch + 1
    header.groupsX = (groups - 1) / rows + 1
    header.groupsY = rows
}

// Index in the compact list, flattened across the grid passed to dispatchIndirect.
func reflectionMissLane()->u32
{
    return Swag.Shader.workgroupId().y * Swag.Shader.workgroupCount().x * ReflectionSceneGroupSize + Swag.Shader.globalInvocationId().x
}

// Smallest GGX alpha traced, so that densities stay within half floats in the resolve.
const TracedMinAlpha = 0.005_f32

// Share of a reflection that the probes must give for its ray to be left out.
const TracedProbeShare = 0.99_f32

// Largest light the half floats of the radiance image hold.
const ReflectionHalfMax = 60000.0_f32
