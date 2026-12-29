#global #[Swag.StrictSafety]
#global internal
#global namespace Shading

// The push constants of [[filterGather]].
struct GatherFilterPush
{
    view:        ConstElements!{ScreenView}
    depth:       Sampled
    normals:     Sampled
    atlas:       Sampled
    destination: Texels!{.Rgba16F}
    scale:       u32
}

private const FilterLanes = 32_u32
private groupshared var FilteredSectors: [FilterLanes] F32x4
private groupshared var FilterNeighbors: [FilterLanes] S32x2
private groupshared var FilterSupports:  [FilterLanes] F32x4     // Offset to the neighbor, then its weight.
private groupshared var FilterPositions: [4] F32x4
private groupshared var FilterSurfaces:  [4] F32x4
private groupshared var FilterReceivers: [4] F32x4

// A probe next to another one.
private struct GatherNeighbor
{
    cell:    S32x2
    support: F32x4
}

// Returns the probe of the tile `q` that says the most about `place`, for a share `shares` of the probes that move on screen.
private func closestProbe(push: *const GatherFilterPush, place: *const GatherPlace, q: S32x2, isClose: bool, shares: f32)->GatherNeighbor
{
    var result: GatherNeighbor
    if Swag.vecAny(q < 0) or Swag.vecAny(q >= cast(S32x2, Swag.Shader.workgroupCount().xy))
    {
        return result
    }

    for slot in GatherTileProbes
    {
        let cell     = atlasCell(q, cast(u32, slot))
        let position = push.atlas.fetch(cell)
        if position.w <= 0
        {
            break
        }

        let surface = push.atlas.fetch(atlasRow(cell, GatherRowSurface))
        var weight  = 0.0_f32
        if shares < 1 and isClose
        {
            weight = 0.25 * (1 - shares) * probeSupport(place, position.xyz, surface, 12)
        }

        if shares > 0
        {
            weight += shares * sharedSupport(place, position.xyz, surface)
        }

        if weight > result.support.w
        {
            let away = position.xyz - place.position
            result = {cell, [away.x, away.y, away.z, weight]}
        }
    }

    return result
}

// Returns a sector of a probe, filtered with those of its neighbors.
private func filteredSector(push: *const GatherFilterPush, cell: S32x2, slot, sector: u32)->F32x4
{
    // The cone axes lie at the centroids in cosine-squared space.
    let hits      = GatherRowHits + cast(s32, sector >> 2)
    let row       = GatherRowSectors + cast(s32, sector)
    let hit       = push.atlas.fetch(atlasRow(cell, hits))[sector & 3]
    let z2        = sector < 4 ? 2.0_f32 / 3 : 1.0_f32 / 3
    let across    = Swag.sqrt((1 - z2) * 0.5)
    let frame     = TangentFrame.of(FilterSurfaces[slot].xyz)
    let direction = frame.toWorld([(sector & 1) == 0 ? across : -across, (sector & 2) == 0 ? across : -across, Swag.sqrt(z2)])
    var sum       = push.atlas.fetch(atlasRow(cell, row))
    var total     = 1.0_f32
    for i in slot * 8 until slot * 8 + 8
    {
        let support = FilterSupports[i]
        if support.w < 0.0025
        {
            continue
        }

        let other    = FilterNeighbors[i]
        let otherHit = push.atlas.fetch(atlasRow(other, hits))[sector & 3]
        let weight   = support.w * sectorSupport(direction, support.xyz, hit, otherHit)
        sum   += push.atlas.fetch(atlasRow(other, row)) * weight
        total += weight
    }

    return sum / total
}

// Returns the light of a pixel, from the probes of its tile on its plane.
//
// A pixel with a probe on its plane takes the whole of the gathered light, whose hits hold every bounce; the others are left to
// the world volume. The temporal pass performs the cross-tile filter and premultiplication.
private func resolvePixel(push: *const GatherFilterPush, view: *const ScreenView, pixel: S32x2)->F32x4
{
    let depth = push.depth.fetch(pixel).x
    if depth >= 1
    {
        return splat4(0)
    }

    let world  = view.worldPosition(texelCenter(pixel, view.viewport.xy), depth)
    let normal = readGBuffer(push.normals, pixel).normal
    var light  = splat3(0)
    var total  = 0.0_f32
    for i in 4_u32
    {
        if FilterPositions[i].w <= 0
        {
            break
        }

        let offset  = cast(F32x2, pixel) - FilterReceivers[i].xy
        let support = planeSupport(world, normal, FilterPositions[i].xyz, FilterSurfaces[i].xyz, FilterReceivers[i].z)
        let weight  = support / (1 + Swag.vecDot(offset, offset) / 36)
        light += FilteredSectors[i * 8].xyz * weight
        total += weight
    }

    // Use the same interpolation weights for radiance and coverage. Fade back to the volume when no probe has meaningful support.
    light = Swag.min(Swag.max(light / Swag.max(total, 1e-6), 0.0_f32), 65504.0_f32)
    return [light.x, light.y, light.z, total / Swag.max(total, 0.1)]
}

// Filters the sectors of the probes of a tile with those of the tiles around it, then lights the pixels of the tile.
//
// A separate dispatch makes every tile's temporally filtered sectors visible before spatial filtering. Do not feed spatial blur
// back into next frame's history.
#[Swag.Shader.Compute(FilterLanes)]
func filterGather(push: GatherFilterPush)
{
    let view   = screenView(push.view)
    let scale  = cast(s32, push.scale)
    let span   = 16 / scale
    let size   = (cast(S32x2, view.viewport.xy) + scale - 1) / scale
    let tile   = cast(S32x2, Swag.Shader.workgroupId().xy)
    let origin = tile * span - cast(S32x2, sampleNoise([0, 0], cast(u32, view.camera.w), 0) * cast(f32, span))
    if Swag.vecAny(origin >= size)
    {
        return
    }

    let lane     = Swag.Shader.localInvocationId().x
    let slot     = lane / 8
    let sector   = lane & 7
    let cell     = atlasCell(tile, slot)
    let position = push.atlas.fetch(cell)
    if sector == 0
    {
        FilterPositions[slot] = position
    }

    if position.w > 0
    {
        let surface  = push.atlas.fetch(atlasRow(cell, GatherRowSurface))
        let receiver = push.atlas.fetch(atlasRow(cell, GatherRowReceiver))
        if sector == 0
        {
            FilterSurfaces[slot]  = surface
            FilterReceivers[slot] = receiver
        }

        // Find the closest compatible adaptive probe in each adjacent tile once. Each sector then checks its own hit parallax. At
        // rest, the history averages the noise: four close neighbors do, and more would blur. On screen, a move needs all eight.
        let shares = receiver.w
        var closest: GatherNeighbor
        if sector < 4 or shares > 0
        {
            // The four tiles that share an edge, then the corners.
            let side: S32x2 = [(sector & 1) == 0 ? 1 : -1, (sector & 2) == 0 ? 1 : -1]
            let edge: S32x2 = [sector < 2 ? side.x : 0, sector < 2 ? 0 : side.x]
            let place       = GatherPlace{position.xyz, surface, receiver.z}
            closest = closestProbe(ref push, ref place, tile + (sector < 4 ? edge : side), sector < 4, shares)
        }

        FilterNeighbors[lane] = closest.cell
        FilterSupports[lane]  = closest.support
    }

    Swag.Shader.workgroupBarrier()
    var sum: F32x4
    if position.w > 0
    {
        sum = filteredSector(ref push, cell, slot, sector)
    }

    FilteredSectors[lane] = sum
    Swag.Shader.workgroupBarrier()
    if sector == 0 and position.w > 0
    {
        var integrated: F32x4
        for i in 8_u32
        {
            integrated += FilteredSectors[lane + i]
        }

        let light = integrated.xyz / Swag.max(integrated.w, 1e-6)
        FilteredSectors[lane] = [light.x, light.y, light.z, 1]
    }

    Swag.Shader.workgroupBarrier()
    let destination = push.destination.image()
    var i = cast(s32, lane)
    while i < span * span
    {
        let at: S32x2 = origin + cast(S32x2, [i % span, i / span])
        i += cast(s32, FilterLanes)
        if Swag.vecAny(at < 0) or Swag.vecAny(at >= size)
        {
            continue
        }

        let pixel = view.signalPixel(at, push.scale, view.signalOffset(push.scale))
        Swag.Shader.store(destination, at, resolvePixel(ref push, ref view, pixel))
    }
}
