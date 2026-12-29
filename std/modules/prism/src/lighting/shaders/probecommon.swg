#global internal
#global namespace Shading

// What the compute passes of the probe volume share: their push constants, the lists of the probes of a frame, and the ray
// results they exchange.
//
// The schedule pass lists the probes a frame updates in the schedule buffer, in texels of four words:
//
//     0       dispatch of the trace of the probes that trace every ray: rays / 32, probes, 1
//     1       dispatch of the trace of the probes that trace their fixed rays only: 1, probes, 1
//     2       dispatch of the relocation of every listed probe: groups of 32, 1, 1
//     3       dispatch of the blends: one workgroup per probe that traces every ray, 1, 1
//     4       first probe of each sweep of the schedule for the next frame: fresh, changed, others
//     5       probes that trace every ray, probes that trace their fixed rays only
//     6...    the list, four probes per texel: from the first entry, the probes that trace every ray; from the last entry
//             back, the probes that trace their fixed rays only
//
// A slot names a listed probe: the probes that trace every ray first, then the others. The ray results hold two texels per
// traced ray, slot after slot. The first is its radiance, then the distance to its hit, negative for the back of a one-sided
// surface and `ProbeMissDistance` for a miss. The second holds the proxy offset and the RGB share of the radiance that does
// not come from the probes (emission and direct light at a hit, the environment on a miss), or the contact normal for a fixed
// placement ray that starts on a surface. Other fixed rays use that second texel for a packed emitter direction and weighted
// RGB. With the cache and glass, the two result texels are followed by one RGB transmission texel per ray.
struct ProbePush
{
    volume:     u32     // Volume constants (buffer).
    rays:       u32     // Ray results (buffer).
    data:       u32     // Probe data (buffer), written by the relocation pass.
    target:     u32     // Output image, deferred hits buffer, or texel offset of path transmission for cache collection.
    cache:      u32     // Persistent world-space radiance cache.
    maxFull:    u32     // Full trace rows and atlas blend groups.
    maxPartial: u32     // Fixed-ray trace rows.
    maxListed:  u32     // Probe slots covered by the relocation groups.
}

const ProbeMissDistance = 1e27_f32

// The probes of a frame, and the results of their rays.
struct ProbePasses
{
    using field: ProbeField
    results:     u32     // Ray results (buffer).
}

// Returns what a pass reads from its push constants. `isWritten` tells that it writes the data of the probes.
func probePasses(push: *const ProbePush, isWritten = false)->ProbePasses
{
    return {{volume: push.volume, data: push.data, hasDirections: true, isWritten: isWritten}, push.rays}
}

impl ProbePasses
{
    // Returns the probes of this frame that trace every ray, then those that trace their fixed rays only.
    mtd const listed()->U32x2 => .field.scheduled(5).xy

    // Returns the list entry of a slot of this frame's update, out of `probes` entries.
    mtd const entryOf(slot, probes: u32)->u32
    {
        let full = .listed().x
        return slot < full ? slot : probes - 1 - (slot - full)
    }

    // Returns the probe that a slot of this frame's update names.
    mtd const probeOf(slot: u32)->u32
    {
        let counts = .field.counts()
        let entry  = .entryOf(slot, counts.x * counts.y * counts.z * counts.w)
        return bufferAt!{u32}(.field.constants().schedule.x)[ProbeScheduleHeader * 4 + entry]
    }

    // Returns the first ray result of a slot: the probes that trace every ray come first.
    mtd const rayBase(slot: u32)->u32
    {
        let rays = .field.constants().rays
        let full = .listed().x
        return slot < full ? slot * rays.x : full * rays.x + (slot - full) * rays.y
    }

    // Returns the results of the rays of a slot.
    mtd const raysOf(slot: u32)->ProbeRays => {.results, .rayBase(slot)}
}

// The results of the rays of a slot.
struct ProbeRays
{
    results, base: u32
}

impl ProbeRays
{
    // Returns what a ray brought back: the radiance, then the distance of its hit, negative toward a back face.
    mtd const light(ray: u32)->F32x4 => bufferAt!{F32x4}(.results)[(.base + ray) * 2]

    // Returns the geometric error of the proxy, then the radiance that does not come from the probes or the placement contact
    // normal.
    mtd const surface(ray: u32)->F32x4 => bufferAt!{F32x4}(.results)[(.base + ray) * 2 + 1]
}
