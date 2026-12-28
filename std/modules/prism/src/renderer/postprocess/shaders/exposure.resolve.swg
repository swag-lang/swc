#global internal
#global namespace Shading

// The push constants of the shader that turns the histogram into an exposure.
struct ExposurePush
{
    tables: U32x4     // Histogram and state buffer entries, then 1 to take the metered value at once.
    range:  F32x4     // Lowest log2 luminance, width of the range, manual exposure scale, compensation.
    limits: F32x4     // Lowest and highest EV100, share of the change applied this frame, low percentile.
    extra:  F32x4     // High percentile.
}

private groupshared var Bins: [64] u32

// Returns the mean log2 luminance of the bins of a histogram between its two percentiles, and the EV100 that it asks for, or `before` and
// `average` for a black frame.
func meteredExposure(push: *const ExposurePush, bins: [64] u32, before, average: f32)->struct {ev, average: f32}
{
    var total = 0.0_f32
    for i in 1_u32 until 64
    {
        total += cast(f32, bins[i])
    }

    if total <= 0
    {
        return {before, average}
    }

    let low       = total * push.limits.w
    let high      = total * push.extra.x
    var seen      = 0.0_f32
    var sumWeight = 0.0_f32
    var sumLog    = 0.0_f32
    for i in 1_u32 until 64
    {
        let count  = cast(f32, bins[i])
        let weight = clamp(seen + count, low, high) - clamp(seen, low, high)
        sumWeight += weight
        sumLog    += weight * (push.range.x + (cast(f32, i) - 0.5) / 63 * push.range.y)
        seen      += count
    }

    // The histogram holds exposed luminance: remove the manual scale, then the saturation based EV100 of the
    // average, log2(L * 100 / 12.5).
    let result = sumWeight > 0 ? sumLog / sumWeight : push.range.x
    let target = clamp(result - Swag.log2(push.range.z) + 3, push.limits.x, push.limits.y) - push.range.w
    return {push.tables.z != 0 ? target : before + (target - before) * push.limits.z, result}
}

// Turns the exposure histogram into the exposure of the frame, then clears the histogram for the next frame.
#[Swag.Shader(.Compute), Swag.Workgroup(64)]
func resolveExposure(push: ExposurePush)
{
    let index     = Swag.Gpu.localInvocationIndex()
    let histogram = writableAt!{u32}(push.tables.x)
    Bins[index]      = histogram[index]
    histogram[index] = 0
    Swag.Gpu.workgroupBarrier()
    if index != 0
    {
        return
    }

    // EV100, factor on exposed radiance, global log average.
    let state   = writableAt!{F32x4}(push.tables.y)
    let before  = state[0]
    let metered = meteredExposure(ref push, Bins, before.x, before.z)
    let scale   = 1 / (1.2 * Swag.exp2(metered.ev))
    state[0] = [metered.ev, scale / push.range.z, metered.average, 0]
}
