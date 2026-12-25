#global internal
#global namespace Shading

// The gather's eight directional bins, keyed by a receiver in world space.
//
// Placement reads the completed cache. A separate dispatch publishes this frame's observations.
private const WorldGatherCapacity = 32768_u32
private const WorldGatherTries    = 4_u32
private const WorldGatherLifetime = 240_u32
private const WorldGatherLocked   = 1_u32
private const WorldGatherReady    = 2_u32
private const WorldGatherCell     = 0.24_f32
private const WorldGatherMinLevel = -10_s32
private const WorldGatherMaxLevel = 12_s32

struct WorldGatherEntry
{
    x, y, z:  u32           // Bits of the coordinates of the cell.
    tag:      u32           // Empty, locked, or ready with the level.
    receiver: F32x4         // World position and number of observations.
    surface:  F32x4         // Receiver normal and frame of the last observation.
    radiance: [8] F32x4     // Cosine-weighted light and weight in each angular sector.
}

private impl WorldGatherEntry
{
    // Returns the coordinates of the cell, read together.
    mtd const cell()->U32x3 => [.x, .y, .z]
}

// Where the cache stands in time.
struct WorldGatherClock
{
    frame:       u32
    lightingAge: u32
}

private impl WorldGatherClock
{
    mtd const isFresh(stamp: f32)->bool => .frame - #wrap cast #bit (u32, stamp) <= Swag.min(WorldGatherLifetime, .lightingAge)
}

// Returns the level of the cells of a receiver.
//
// Keep the native receiver grid while its projected width stays within half to twice a probe tile. This preserves reuse across
// ordinary camera motion. Outside that band, scale with the footprint in the probe atlas.
func worldGatherLod(footprint: f32)->f32
{
    let lod = Swag.log2(Swag.max(footprint, 1e-6) * (16 / WorldGatherCell))
    return clamp(lod - clamp(lod, -1, 1), cast(f32, WorldGatherMinLevel), cast(f32, WorldGatherMaxLevel))
}

private func worldGatherTag(level: s32)->u32 => WorldGatherReady + cast(u32, level - WorldGatherMinLevel)

private func worldGatherHash(cell: S32x3, tag: u32)->u32
{
    var value = (cast #bit (u32, cell.x) * #wrap 73856093) ^
                (cast #bit (u32, cell.y) * #wrap 19349663) ^
                (cast #bit (u32, cell.z) * #wrap 83492791) ^
                ((tag - #wrap worldGatherTag(0)) * #wrap 2654435761)
    value ^= value >> 16
    value = value * #wrap 2246822519
    return value ^ (value >> 13)
}

// Returns how much a stored receiver says about another one.
private func worldGatherSupport(position, normal: F32x3, receiver: F32x4, other: F32x3, inverseCell: f32)->f32
{
    if not isSameChart(normal, other, 0.95)
    {
        return 0
    }

    // Broaden the guide along the surface, never across a wall. Small cells also tighten the plane test for miniature receivers.
    let delta = position - receiver.xyz
    let plane = Swag.max(Swag.abs(Swag.vecDot(delta, normal)), Swag.abs(Swag.vecDot(delta, other)))
    return smoothstep(0.94, 0.995, Swag.vecDot(normal, other)) *
           (1 - smoothstep(0.018, 0.065, plane * Swag.max(1, WorldGatherCell * inverseCell))) *
           (1 - smoothstep(0.375, 1.125, Swag.vecLength(delta) * inverseCell))
}

// An entry of the cache, and how much it says about a receiver.
struct WorldGatherMatch
{
    index:  u32
    weight: f32
}

// Returns the best entry for a receiver among those of a level.
func worldGatherPrior(entries: [*] const WorldGatherEntry, clock: WorldGatherClock, position, normal: F32x3, level: s32)->WorldGatherMatch
{
    let inverseCell = Swag.exp2(-cast(f32, level)) / WorldGatherCell
    let grid        = position * inverseCell
    let cell        = cast(S32x3, Swag.floor(grid))
    let local       = fraction(grid) - 0.5
    let side        = Swag.vecSelect(local >= 0, cast(S32x3, [1, 1, 1]), cast(S32x3, [-1, -1, -1]))
    let tag         = worldGatherTag(level)
    var best: WorldGatherMatch

    // Start in the receiver cell, then visit the seven nearest neighbors. Even in the overlap this bounds the search to sixteen
    // buckets.
    for i in 8_u32
    {
        if best.weight >= 1
        {
            break
        }

        let offset = side * probeCorner(i)
        let delta  = cast(F32x3, offset) - local
        let plane  = Swag.abs(Swag.vecDot(delta, normal)) - Swag.vecDot(Swag.abs(normal), splat3(0.5))
        if plane >= Swag.min(0.065 / WorldGatherCell, 0.065 * inverseCell)
        {
            continue
        }

        let place = cast #bit (U32x3, cell + offset)
        let base  = worldGatherHash(cell + offset, tag)
        for j in WorldGatherTries
        {
            let index = (base + #wrap j) & (WorldGatherCapacity - 1)
            let found = entries[index].tag
            if found == 0
            {
                break
            }

            if found != tag or Swag.vecAny(entries[index].cell() != place)
            {
                continue
            }

            let surface  = entries[index].surface
            let receiver = entries[index].receiver
            if not clock.isFresh(surface.w)
            {
                continue
            }

            let support = worldGatherSupport(position, normal, receiver, surface.xyz, inverseCell) * smoothstep(1, 5, receiver.w)
            if support > best.weight
            {
                best = {index, support}
            }
        }
    }

    return best
}

// The push constants of [[publishGather]].
struct WorldGatherPush
{
    atlas:       u32
    cache:       u32
    frame:       u32
    lightingAge: u32
}

// Adds what the probe whose first texel is `probe` gathered to the entry of its cell.
private func storeObservation(push: *const WorldGatherPush, probe: S32x2, position, normal: F32x3)
{
    // Alternate publications in the overlap rather than doubling writes. Adjacent probes use opposite phases, including on a
    // stationary view.
    let entries     = Swag.Gpu.coherentBuffer!{WorldGatherEntry}(TableSet, BufferTable, push.cache)
    let clock       = WorldGatherClock{push.frame, push.lightingAge}
    let lod         = worldGatherLod(fetchTexel(push.atlas, atlasRow(probe, GatherRowReceiver)).z)
    let phase       = (push.frame + #wrap cast(u32, probe.x + probe.y)) & 1
    let level       = cast(s32, Swag.floor(lod)) + (fraction(lod) > (phase == 0 ? 0.25_f32 : 0.75_f32) ? 1_s32 : 0_s32)
    let inverseCell = Swag.exp2(-cast(f32, level)) / WorldGatherCell
    let coordinate  = cast(S32x3, Swag.floor(position * inverseCell))
    let place       = cast #bit (U32x3, coordinate)
    let tag         = worldGatherTag(level)
    let base        = worldGatherHash(coordinate, tag)
    for i in WorldGatherTries
    {
        // A lane in the same subgroup may own this entry. Drop this contended observation.
        let entry = ref entries[(base + #wrap i) & (WorldGatherCapacity - 1)]
        let state = Swag.Gpu.atomicAdd(ref entry.tag, 0)
        if state == WorldGatherLocked or Swag.Gpu.atomicCompareExchange(ref entry.tag, state, WorldGatherLocked) != state
        {
            return
        }

        var receiver = entry.receiver
        var surface  = entry.surface
        let cell     = entry.cell()
        let isFresh  = state != 0 and clock.isFresh(surface.w)
        let isSame   = state == tag and
                       Swag.vecAll(cell == place) and
                       worldGatherSupport(position, normal, receiver, surface.xyz, inverseCell) > 0.3
        if isFresh and not isSame
        {
            Swag.Gpu.atomicExchange(ref entry.tag, state)
            continue
        }

        let count = isFresh ? Swag.min(receiver.w, 19) : 0.0_f32
        if count < 1
        {
            receiver = [position.x, position.y, position.z, 0]
            surface  = [normal.x, normal.y, normal.z, 0]
        }

        for sector in 8_s32
        {
            var light = fetchTexel(push.atlas, atlasRow(probe, GatherRowSectors + sector))
            if count > 0
            {
                light = mix(light, entry.radiance[sector], count / (count + 1))
            }

            entry.radiance[sector] = light
        }

        entry.x        = place.x
        entry.y        = place.y
        entry.z        = place.z
        entry.receiver = [receiver.x, receiver.y, receiver.z, count + 1]
        entry.surface  = [surface.x, surface.y, surface.z, cast #bit (f32, push.frame)]
        Swag.Gpu.memoryBarrier(.Buffer)
        Swag.Gpu.atomicExchange(ref entry.tag, tag)
        return
    }
}

// Publishes one observation per active receiver, without tracing rays.
#[Swag.Shader(.Compute), Swag.Workgroup(4)]
func publishGather(push: WorldGatherPush)
{
    let probe    = atlasCell(cast(S32x2, Swag.Gpu.workgroupId().xy), Swag.Gpu.localInvocationId().x)
    let receiver = fetchTexel(push.atlas, probe)
    if receiver.w > 0
    {
        storeObservation(ref push, probe, receiver.xyz, fetchTexel(push.atlas, atlasRow(probe, GatherRowSurface)).xyz)
    }
}
