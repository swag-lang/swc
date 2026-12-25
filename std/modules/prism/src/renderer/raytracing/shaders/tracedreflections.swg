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

func reflectionParameters(descriptor: u32)->ReflectionParameters => bufferAt!{ReflectionParameters}(descriptor)[0]

// A ray that the scene has to be asked for.
struct ReflectionMiss
{
    direction: [3] f32
    cell:      u32
}

// What precedes the compact list of the scene rays in its buffer: the arguments of the indirect dispatch, then its count.
struct ReflectionMissHeader
{
    groupsX, groupsY, groupsZ, count: u32
}

// Returns the list of scene rays that follows its header.
func reflectionMisses(descriptor: u32)->[*] ReflectionMiss => writableAt!{ReflectionMiss}(descriptor) + 1

// Smallest GGX alpha traced, so that densities stay within half floats in the resolve.
const TracedMinAlpha = 0.005_f32

// Share of a reflection that the probes must give for its ray to be left out.
const TracedProbeShare = 0.99_f32

// Largest light the half floats of the radiance image hold.
const ReflectionHalfMax = 60000.0_f32

// Offsets of the reused rays, in a disk, before the rotation of each texel.
const ReuseDisk: [8] F32x2 = [[0, 0], [1, 0], [-0.5, 0.87], [-0.5, -0.87], [0, 2], [1.73, -1], [-1.73, -1], [2, 2]]
