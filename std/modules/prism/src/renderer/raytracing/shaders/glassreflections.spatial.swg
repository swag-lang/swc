#global internal
#global namespace Shading

// The push constants of [[filterGlassReflections]].
struct GlassSpatialPush
{
    samples:     u32
    placements:  u32
    destination: u32
    depth:       u32
}

// A workgroup and its one-cell halo. Empty placements need no radiance fetch.
private groupshared var PaneIds:     [100] f32
private groupshared var PaneDepths:  [100] f32
private groupshared var PaneSignals: [100] F32x4

private func loadPane(push: *const GlassSpatialPush, index: s32, size: S32x2)
{
    let pixel = cast(S32x2, Swag.Gpu.workgroupId().xy) * 8 + cast(S32x2, [index % 10, index / 10]) - 1
    PaneIds[index] = 0
    if Swag.vecAny(pixel < 0) or Swag.vecAny(pixel >= size)
    {
        return
    }

    let placement = fetchTexel(push.placements, pixel).x
    if placement <= 0
    {
        return
    }

    let tap = fetchTexel(push.samples, pixel)
    if tap.w >= 0
    {
        return
    }

    let guide = Swag.Gpu.unpackHalf2x16(cast #bit (u32, tap.w))
    PaneIds[index]     = cast(f32, cast #bit (u32, placement) & 0xFF_FFFF)
    PaneDepths[index]  = decodeGuideDepth(guide.x)
    PaneSignals[index] = [tap.x, tap.y, tap.z, -1 - guide.y]
}

// Returns the filtered light of a cell, and its inverse depth in `inverseDepth`, or zeros where its neighbors are not one pane.
private func filterPane(inverseDepth: *f32)->F32x4
{
    let local     = cast(S32x2, Swag.Gpu.localInvocationId().xy)
    let first     = local.y * 10 + local.x
    let placement = PaneIds[first + 11]
    if placement <= 0
    {
        return splat4(0)
    }

    var taps:   [9] F32x4
    var depths: [9] f32
    for i in 9_s32
    {
        let index = first + i % 3 + (i / 3) * 10
        if PaneIds[index] != placement
        {
            return splat4(0)
        }

        depths[i] = PaneDepths[index]
        taps[i]   = PaneSignals[index]
    }

    // On one plane, interpolating the [1 2 1] / 4 convolution reproduces the forward tent. Check inverse depth as well as identity
    // so curved or self-overlapping panes keep their fragment-level depth test. Filter radiance and covered fraction with the same
    // weights.
    let center       = 1 / depths[4]
    let slope: F32x2 = [0.5 * (1 / depths[5] - 1 / depths[3]), 0.5 * (1 / depths[7] - 1 / depths[1])]
    var sum:   F32x4
    for i in 9_s32
    {
        let offset = cast(F32x2, [cast(f32, i % 3 - 1), cast(f32, i / 3 - 1)])
        let error  = Swag.abs(depths[i] * (center + Swag.vecDot(offset, slope)) - 1)
        if not (error <= 0.002)
        {
            return splat4(0)
        }

        let weight = 2 - Swag.abs(offset)
        sum += taps[i] * (weight.x * weight.y * (1 - error / 0.02) / 16)
    }

    deref inverseDepth = center
    return sum
}

// Filters the glossy reflections of the cells whose neighbors all lie on the same pane of glass.
#[Swag.Shader(.Compute), Swag.Workgroup(8, 8)]
func filterGlassReflections(push: GlassSpatialPush)
{
    let cell  = cast(S32x2, Swag.Gpu.globalInvocationId().xy)
    let size  = textureExtent(push.samples)
    let index = cast(s32, Swag.Gpu.localInvocationIndex())
    loadPane(ref push, index, size)
    if index < 36
    {
        loadPane(ref push, index + 64, size)
    }

    Swag.Gpu.workgroupBarrier()
    if Swag.vecAny(cell >= size)
    {
        return
    }

    var inverseDepth = 0.0_f32
    let result       = filterPane(ref inverseDepth)
    Swag.Gpu.store(imageAt!{.Rgba16F}(push.destination), cell, result)
    Swag.Gpu.store(imageAt!{.R32F}(push.depth), cell, splat4(inverseDepth))
}
