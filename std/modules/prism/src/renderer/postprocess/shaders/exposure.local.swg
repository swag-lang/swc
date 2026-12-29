#global #[Swag.StrictSafety]
#global internal
#global namespace Shading

// The push constants of the shader that maps the local exposure.
struct LocalExposurePush
{
    tables:     U32x4     // Local exposure buffer and source texture.
    sizes:      S32x4     // Source size, then local map size.
    parameters: F32x4     // Local map spacing in source pixels, then range falloff per squared stop.
}

private const Radius    = 4_s32
private const GroupSize = 8_s32
private const TileSize  = GroupSize + 2 * Radius
private groupshared var LuminanceTile: [TileSize] [TileSize] f32

// The weight of a sample by its distance on an axis: a bell that halves at two samples and is 1/16 at the edge.
private const SpatialWeight = #run spatialWeights()

private func spatialWeights()->[Radius + 1] f32
{
    var result: [Radius + 1] f32
    for ref weight, distance in result
    {
        let away = cast(f32, distance)
        deref weight = Swag.exp2(-0.25 * away * away)
    }

    return result
}

private func logLuminance(push: *const LocalExposurePush, texel: S32x2)->f32
{
    return Swag.log2(Swag.max(Swag.vecDot(fetchTexel(push.tables.y, texel).xyz, Luminance), 1e-6))
}

// Returns the log2 luminance at `center`, and the one around it without what lies past an edge.
//
// Whether the samples come from the tile is a constant, so that the loop has no choice to make.
private func filterExposure!{Tiled: bool}(push: *const LocalExposurePush, center, last: S32x2, stepSize: s32, tileCenter: S32x2)->F32x2
{
    let centerLog = Tiled ? LuminanceTile[tileCenter.y][tileCenter.x] : logLuminance(push, center)
    var sum       = 0.0_f32
    var total     = 0.0_f32
    for y in -Radius to Radius
    {
        for x in -Radius to Radius
        {
            let offset:    S32x2 = [x, y]
            var sampleLog: f32
            if Tiled
            {
                let at = tileCenter + offset
                sampleLog = LuminanceTile[at.y][at.x]
            }
            else
            {
                sampleLog = logLuminance(push, clamp(center + offset * stepSize, cast(S32x2, [0, 0]), last))
            }

            let spatial    = SpatialWeight[Swag.abs(x)] * SpatialWeight[Swag.abs(y)]
            let difference = sampleLog - centerLog
            let weight     = spatial * Swag.exp2(-difference * difference * push.parameters.y)
            sum   += sampleLog * weight
            total += weight
        }
    }

    return [centerLog, sum / Swag.max(total, 1e-6)]
}

// Builds a coarse edge-preserving log-luminance map.
//
// The bilateral range term prevents bright and dark regions from averaging across their boundary; the output shader uses
// the stored center luminance again when it upsamples the map.
#[Swag.Shader.Compute(8, 8)]
func mapLocalExposure(push: LocalExposurePush)
{
    const Zero: S32x2 = [0, 0]
    let cell        = cast(S32x2, Swag.Shader.globalInvocationId().xy)
    let local       = cast(S32x2, Swag.Shader.localInvocationId().xy)
    let stepSize    = cast(s32, push.parameters.x)
    let last        = push.sizes.xy - 1
    let groupOrigin = cast(S32x2, Swag.Shader.workgroupId().xy) * GroupSize
    let cells       = Swag.min(push.sizes.zw - groupOrigin, GroupSize)

    // Adjacent cells share their bilateral samples. Small partial groups use direct sampling to avoid loading a halo and
    // synchronizing for just a few active lanes.
    let useTile = cells.x * cells.y >= 32
    if useTile
    {
        let tileOrigin = (groupOrigin - Radius) * stepSize + stepSize / 2
        let tileExtent = cells + 2 * Radius
        var y = local.y
        while y < tileExtent.y
        {
            var x = local.x
            while x < tileExtent.x
            {
                let at: S32x2 = [x, y]
                LuminanceTile[y][x] = logLuminance(ref push, clamp(tileOrigin + at * stepSize, Zero, last))
                x += GroupSize
            }

            y += GroupSize
        }

        Swag.Shader.workgroupBarrier()
    }

    if Swag.vecAny(cell >= push.sizes.zw)
    {
        return
    }

    // When the last cell's center is clipped, its taps are offset from the tile grid.
    let nominalCenter = cell * stepSize + stepSize / 2
    let center        = Swag.min(nominalCenter, last)
    let onGrid        = useTile and Swag.vecAll(center == nominalCenter)
    let exposure      = onGrid
                        ? filterExposure!{true}(ref push, center, last, stepSize, local + Radius)
                        : filterExposure!{false}(ref push, center, last, stepSize, local + Radius)
    writableAt!{F32x4}(push.tables.x)[cell.y * push.sizes.z + cell.x] = [exposure.x, exposure.y, 0, 0]
}
