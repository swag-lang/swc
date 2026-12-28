#global internal
#global namespace Shading

// Fixed-capacity hash table shared by the probe trace and cache update passes. Each entry is two texels: signed world-cell
// coordinates plus a publication state, then fixed-point radiance sums plus a sample count.

private const CacheCapacity = 4096_u32
private const CacheEmpty    = 0_u32
private const CacheLocked   = 1_u32
private const CacheReady    = 2_u32     // Plus the last publication frame.
private const CacheLifetime = 64_u32
private const CacheSamples  = 4096_u32
private const CacheReach    = 16_u32     // Entries that a search looks at.
private const CacheScale    = 256.0_f32
private const CacheLanes    = 64_u32     // Invocations of a workgroup that writes.

// The light that an invocation adds to the cache.
struct CacheObservation
{
    isHit: bool
    cell:  S32x3
    light: F32x3
}

func radianceCacheCell(position: F32x3)->S32x3 => cast(S32x3, Swag.floor(position * 2))

func radianceCacheHash(cell: S32x3)->u32
{
    let value = cast #bit (U32x3, cell)
    var h     = (value.x * #wrap 73856093) ^ (value.y * #wrap 19349663) ^ (value.z * #wrap 83492791)
    h = (h ^ (h >> 16)) * #wrap 2246822519
    return h ^ (h >> 13)
}

// Returns the first state of an entry that still holds.
private func cacheFirst(field: *const ProbeField)->u32
{
    let edited = Swag.max(field.constants().schedule.y, field.lightingEdit())
    let frame  = field.constants().rays.w
    return CacheReady + Swag.max(edited, frame - Swag.min(frame, CacheLifetime))
}

// Returns the light of a cell, then one when the cache holds it.
func radianceCacheLookup(field: *const ProbeField, table: u32, cell: S32x3)->F32x4
{
    let texels = Swag.Shader.coherentBuffer!{U32x4}(TableSet, BufferTable, table)
    let first  = cacheFirst(field)
    let base   = radianceCacheHash(cell)
    for offset in CacheReach
    {
        let place   = ((base + #wrap offset) & (CacheCapacity - 1)) * 2
        let address = texels[place]
        if address.w == CacheEmpty
        {
            break
        }

        if address.w >= first and Swag.vecAll(cast #bit (S32x3, address.xyz) == cell)
        {
            let value = texels[place + 1]
            if value.w == 0
            {
                break
            }

            let light = cast(F32x3, value.xyz) / (CacheScale * cast(f32, value.w))
            return [light.x, light.y, light.z, 1]
        }
    }

    return splat4(0)
}

// Adds an observation to the entry of a cell.
//
// Claim a matching entry, an empty slot or the oldest entry in a full window. Never spin on a writer that may be executing in
// the same wave.
private func cacheUpdate(field: *const ProbeField, table: u32, cell: S32x3, observation: U32x4)
{
    let texels    = Swag.Shader.coherentBuffer!{CacheTexel}(TableSet, BufferTable, table)
    let stamp     = CacheReady + field.constants().rays.w
    let first     = cacheFirst(field)
    let base      = radianceCacheHash(cell)
    let key       = cast #bit (U32x3, cell)
    var candidate = 0_u32
    var previous  = stamp
    var isMatched = false
    for offset in CacheReach
    {
        let place = ((base + #wrap offset) & (CacheCapacity - 1)) * 2
        let state = Swag.Shader.atomicAdd(ref texels[place].w, 0)
        if state == CacheLocked
        {
            return
        }

        if state >= first and Swag.vecAll(texels[place].xyz() == key)
        {
            isMatched = true
            candidate = place
            previous  = state
            break
        }

        if state < previous
        {
            candidate = place
            previous  = state
        }

        if state == CacheEmpty
        {
            break
        }
    }

    if not isMatched and previous == stamp or Swag.Shader.atomicCompareExchange(ref texels[candidate].w, previous, CacheLocked) != previous
    {
        return
    }

    var value: U32x4
    if isMatched
    {
        value = texels[candidate + 1].words()
        if value.w >= CacheSamples
        {
            value = value >> 1
        }
    }
    else
    {
        texels[candidate].x = key.x
        texels[candidate].y = key.y
        texels[candidate].z = key.z
    }

    texels[candidate + 1].fill(value + observation)
    Swag.Shader.memoryBarrier(.Buffer)
    Swag.Shader.atomicExchange(ref texels[candidate].w, stamp)
}

// A texel whose words are written apart.
private struct CacheTexel
{
    x, y, z, w: u32
}

private impl CacheTexel
{
    mtd const xyz()->U32x3   => [.x, .y, .z]
    mtd const words()->U32x4 => [.x, .y, .z, .w]

    mtd fill(value: U32x4)
    {
        .x = value.x
        .y = value.y
        .z = value.z
        .w = value.w
    }
}

private groupshared var CacheOwners: [CacheLanes] u32
private groupshared var CacheKeys:   [CacheLanes] S32x3
private groupshared var CacheSums:   [CacheLanes] CacheTexel

// Adds the observations of the 64 invocations of a workgroup to the cache, those of one cell together.
//
// Even an invocation that hit nothing must call it, for its barriers. A local hash collision between distinct keys falls back
// to a separate update.
func radianceCachePublish(field: *const ProbeField, table: u32, seen: CacheObservation)
{
    let lane = Swag.Shader.localInvocationIndex()
    let bin  = radianceCacheHash(seen.cell) & (CacheLanes - 1)
    CacheOwners[lane] = CacheLanes
    CacheKeys[lane]   = seen.cell
    CacheSums[lane]   = {}
    Swag.Shader.workgroupBarrier()
    if seen.isHit
    {
        Swag.Shader.atomicMin(ref CacheOwners[bin], lane)
    }

    Swag.Shader.workgroupBarrier()

    // A dim sample rounds up as often as its fraction asks, so that its mean survives the sums.
    let owner  = CacheOwners[bin]
    let at     = Swag.Shader.globalInvocationId()
    let seed   = radianceCacheHash(cast #bit (S32x3, cast(U32x3, [at.x, at.y, field.constants().rays.w])))
    let dither = cast(F32x3, cast(U32x3, [seed, seed >> 10, seed >> 20]) & 1023) / 1024
    let light  = cast(U32x3, clamp(seen.light, splat3(0), splat3(64)) * CacheScale + dither)
    let joins  = seen.isHit and Swag.vecAll(CacheKeys[Swag.min(owner, CacheLanes - 1)] == seen.cell)
    if joins
    {
        Swag.Shader.atomicAdd(ref CacheSums[bin].x, light.x)
        Swag.Shader.atomicAdd(ref CacheSums[bin].y, light.y)
        Swag.Shader.atomicAdd(ref CacheSums[bin].z, light.z)
        Swag.Shader.atomicAdd(ref CacheSums[bin].w, 1)
    }

    Swag.Shader.workgroupBarrier()
    if seen.isHit and (not joins or owner == lane)
    {
        cacheUpdate(field, table, seen.cell, joins ? CacheSums[bin].words() : [light.x, light.y, light.z, 1])
    }
}
