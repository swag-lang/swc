#global internal
#global namespace Shading

// Chooses the far probes that a frame traces, then shares their light between neighbors. See farprobes.swg.

private const FarCounters = 4_u32

// Lists the tiles to trace: those of every new probe, then those of the probes that have waited the longest. A new probe past the
// budget of the frame takes a single tile, which covers its whole map with one ray for several texels, until its turn comes: its first
// whole trace replaces that light.
#[Swag.Shader.Compute(64)]
func scheduleFarProbes(push: GatherPush)
{
    let slot  = Swag.Shader.globalInvocationId().x
    let far   = push.farProbes()
    let words = far.words()
    if slot < FarCounters
    {
        // The counters of the next frame.
        words[far.counter(slot * 4, far.frame + #wrap 1)] = 0
    }

    let entry = far.entry(slot)
    if slot >= far.slots or words[entry] == 0 or words[entry + 1] != far.frame
    {
        return
    }

    // The probes in use take turns. As many frames go between two traces as the budget needs to go around them.
    discard Swag.Shader.atomicAdd(ref words[far.counter(FarLiveCount, far.frame)], 1)
    let period  = words[far.counter(FarLiveCount, far.frame - #wrap 1)] / Swag.max(far.budget, 1) + 1
    let traced  = words[entry + 2]
    let stamps  = push.stamps()
    let stamp   = (stamps & 0xFF000000) | ((stamps & 0xFF) << 16)
    let changed = words[entry + 3] ^ stamp
    let isNew   = traced == 0
    var count   = isNew or (changed >> 24) != 0 ? 0_u32 : words[entry + 3] & 0xFFFF
    if (changed & 0xFF0000) != 0
    {
        // Something moved: keep the last turn of the rays, and the place of the next ones.
        count = Swag.min(count, GatherCycle + count % GatherCycle)
    }

    if count != 0 and far.frame - #wrap traced < period
    {
        return
    }

    let isWhole = Swag.Shader.atomicAdd(ref words[far.counter(FarWholeCount, far.frame)], 1) < far.budget
    if not isWhole and not isNew
    {
        return
    }

    let tiles = isWhole ? far.mapTiles() : 1_u32
    let at    = Swag.Shader.atomicAdd(ref words[far.counter(FarTileCount, far.frame)], tiles)
    let flags = (count == 0 ? FarFirst : 0) | (isWhole ? 0 : FarCoarse)
    for i in tiles
    {
        words[far.listAt(at + i)] = slot | (i << FarPlaceBits) | flags
    }

    words[entry + 2] = far.frame
    words[entry + 3] = stamp | (count + (isWhole ? 1 : 0) == 0x10000 ? 0x8000_u32 : count + (isWhole ? 1 : 0))
}

private struct FarNeighbor
{
    slot:   u32
    offset: F32x3     // From the probe.
}

// Returns whether a probe sees the start of a ray, `offset` away.
private func seesFrom(far: *const FarProbes, maps: [*] const u32, slot: u32, offset: F32x3)->bool
{
    let away = Swag.sqrt(Swag.max(Swag.vecDot(offset, offset), 1e-12))
    return cast #bit (f32, maps[far.texelAt(2, slot, far.texelOf(offset / away))]) >= away
}

// Mixes the light of the rays of a probe with that of the six around it that see the same places, then with what it held.
#[Swag.Shader.Compute(64)]
func filterFarProbes(push: GatherPush)
{
    let group = Swag.Shader.workgroupId()
    let lane  = Swag.Shader.localInvocationIndex()
    let far   = push.farProbes()
    let eye   = screenView({push.pass.x}).camera.xyz
    let tile  = far.tile(group.y * FarGroups + group.x, eye)
    if tile.slot == FarNone
    {
        return
    }

    let maps  = far.maps()
    let key   = far.words()[far.entry(tile.slot)]
    let level = (key - 1) >> 29
    let cell  = FarProbes.cellOf(key, eye)
    var around: [6] FarNeighbor
    for i in 6_u32
    {
        let step  = cast(s32, i & 1) * 2 - 1
        let axis  = i >> 1
        let shift: S32x3 = [axis == 0 ? step : 0, axis == 1 ? step : 0, axis == 2 ? step : 0]
        around[i] = {far.findLit(FarProbes.keyOf(cell + shift, level)), cast(F32x3, shift) * FarProbes.cellSize(level)}
    }

    let first = far.laneTexel(ref tile, lane)
    for i in tile.step * tile.step
    {
        let at: U32x2 = [first.x + i % tile.step, first.y + i / tile.step]
        let texel     = at.y * far.texels + at.x
        let direction = gatherDirection((cast(F32x2, at) + 0.5) / cast(f32, far.texels))
        let origin    = direction * (2 * tile.start)
        let distance  = cast #bit (f32, maps[far.texelAt(2, tile.slot, texel)])
        var sum       = unpackLight(maps[far.texelAt(0, tile.slot, texel)])
        var total     = 1.0_f32
        for j in 6_u32
        {
            let other = around[j]
            if other.slot == FarNone
            {
                continue
            }

            let met = cast #bit (f32, maps[far.texelAt(2, other.slot, texel)])
            if met < tile.start or
               not seesFrom(ref far, maps, tile.slot, other.offset + origin) or
               not seesFrom(ref far, maps, other.slot, origin - other.offset)
            {
                continue
            }

            let toHit  = other.offset + direction * Swag.min(met, distance)
            let cosine = Swag.vecDot(toHit, direction) / Swag.sqrt(Swag.max(Swag.vecDot(toHit, toHit), 1e-12))
            let angle  = Swag.sqrt(Swag.max(2 - 2 * cosine, 0))
            let weight = 1 - clamp(angle / FarHitAngle, 0, 1)
            sum   += unpackLight(maps[far.texelAt(0, other.slot, texel)]) * weight
            total += weight
        }

        var light = sum / total
        let kept  = far.texelAt(1, tile.slot, texel)
        if not tile.isFirst
        {
            light = mix(unpackLight(maps[kept]), light, far.share(ref tile))
        }

        maps[kept] = packLight(light, unitOf(mixBits(texel + #wrap mixBits(tile.slot + #wrap mixBits(far.frame)))))
    }
}
