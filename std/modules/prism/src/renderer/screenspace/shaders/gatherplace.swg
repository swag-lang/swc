#global #[Swag.StrictSafety]
#global internal
#global namespace Shading

// Places the probes of the final gather: one for each tile of a regular grid, then up to three where the grid cannot light a surface.

private const PlaceLanes = 16_u32
private groupshared var GatherCandidates: [PlaceLanes + 1] GatherPoint     // Those of the tile, then the one of the grid.
private groupshared var GatherSelections: [GatherTileProbes] u32           // Lane of the candidate of each probe, plus one.

// Returns the receiver at a pixel, or one with a negative depth.
private func receiverAt(push: *const GatherPush, view: *const ScreenView, pixel: S32x2)->GatherPoint
{
    let stored = fetchTexel(push.pass.y, pixel).x
    if stored >= 1
    {
        return {depth: -1}
    }

    // Bound the offset by the uncertainty of the stored depth.
    let position = view.worldPosition(texelCenter(pixel, view.viewport.xy), stored)
    let depth    = view.linearDepth(stored)
    let next     = view.linearDepth(cast #bit (f32, cast #bit (u32, stored) + 1))
    return {
        position: position + view.towardCamera(position) * (4 * Swag.max(next - depth, 0) / view.spread(depth)),
        normal: readGBuffer({push.pass.z}, pixel).normal,
        pixel: pixel,
        footprint: Swag.max(2 * view.spread(depth) / (Swag.abs(view.projection.y) * view.viewport.y), 1e-6),
        depth: view.reach(depth)}
}

// Returns whether the probes of the grid light a receiver.
private func isLitByGrid(push: *const GatherPush, view: *const ScreenView, grid: *const GatherGrid, point: *const GatherPoint)->bool
{
    let size  = cast(S32x2, view.viewport.xy)
    let base  = grid.corner(cast(F32x2, point.pixel))
    var total = 0.0_f32
    for i in 4_s32
    {
        let offset: S32x2 = [i & 1, i >> 1]
        let pixel         = grid.pixel(base.tile + offset, size)
        let stored        = fetchTexel(push.pass.y, pixel).x
        if stored < 1
        {
            let other = view.worldPosition(texelCenter(pixel, view.viewport.xy), stored)
            total += base.weight(offset) * planeWeight(point.position, point.normal, other, point.depth, GatherPlaneStrength)
        }
    }

    return total >= GatherLeastWeight
}

// Writes what the other passes need of a probe.
private func storeRecord(push: *const GatherPush, point: *const GatherPoint, slot: u32)
{
    let destination = imageAt!{.Rgba32F}(push.params.x)
    let cell        = recordCell(cast(S32x2, Swag.Shader.workgroupId().xy), slot)
    let position    = point.position
    let normal      = point.normal
    let probes      = push.field().gather({position: position, normal: normal, diffuse: normal, specular: normal, hasDiffuse: true})
    Swag.Shader.store(destination, cell, [position.x, position.y, position.z, 1])
    Swag.Shader.store(destination, recordRow(cell, GatherRecordSurface), [normal.x, normal.y, normal.z, Swag.vecDot(probes.irradiance, Luminance)])
    Swag.Shader.store(destination, recordRow(cell, GatherRecordPixel), [cast(f32, point.pixel.x), cast(f32, point.pixel.y), point.footprint, point.depth])
}

#[Swag.Shader.Compute(PlaceLanes)]
func placeGather(push: GatherPush)
{
    let view   = screenView({push.pass.x})
    let grid   = GatherGrid.of(push.params.y, cast(u32, view.camera.w))
    let size   = cast(S32x2, view.viewport.xy)
    let tile   = cast(S32x2, Swag.Shader.workgroupId().xy)
    let origin = grid.origin(tile)
    let lane   = Swag.Shader.localInvocationId().x
    if lane < 4
    {
        GatherSelections[lane] = 0
    }

    if lane == 0
    {
        let center = receiverAt(ref push, ref view, grid.pixel(tile, size))
        GatherCandidates[PlaceLanes] = center
        GatherSelections[0]          = center.depth > 0 ? PlaceLanes + 1 : 0
    }

    // A tile outside the image still has a probe of the grid, for the pixels before it, but no surface of its own.
    let place: S32x2 = [cast(s32, lane & 3), cast(s32, lane >> 2)]
    let pixel        = origin + place * (grid.spacing / 4) + grid.spacing / 8
    var point:       GatherPoint
    var isMissing    = false
    if Swag.vecAll(pixel >= 0) and Swag.vecAll(pixel < size)
    {
        point     = receiverAt(ref push, ref view, pixel)
        isMissing = point.depth > 0 and not isLitByGrid(ref push, ref view, ref grid, ref point)
        GatherCandidates[lane] = point
    }

    for slot in 1_u32 to 3
    {
        Swag.Shader.workgroupBarrier()
        if isMissing
        {
            // Spread the order of the candidates over the tile.
            discard Swag.Shader.atomicMax(ref GatherSelections[slot], ((((lane * 7) & 15) + 1) << 8) | (lane + 1))
        }

        Swag.Shader.workgroupBarrier()
        let selection = GatherSelections[slot] & 255
        if isMissing and selection != 0
        {
            let other = GatherCandidates[selection - 1]
            let delta = cast(F32x2, other.pixel - point.pixel)
            isMissing = extraProbeWeight(delta, cast(f32, grid.spacing)) * planeWeight(point.position, point.normal, other.position, point.depth, GatherPlaneStrength) < GatherLeastWeight
        }
    }

    Swag.Shader.workgroupBarrier()
    if lane >= 4
    {
        return
    }

    let selection = GatherSelections[lane] & 255
    if selection == 0
    {
        Swag.Shader.store(imageAt!{.Rgba32F}(push.params.x), recordCell(tile, lane), splat4(0))
        return
    }

    let source = GatherCandidates[selection - 1]
    storeRecord(ref push, ref source, lane)
    if push.hasFarProbes()
    {
        let dither = gatherRayPlace([cast(u32, tile.x) * 4 + lane, cast(u32, tile.y)], cast(u32, view.camera.w)).x
        push.farProbes().useAround(source.position, view.camera.xyz, dither)
    }
}
