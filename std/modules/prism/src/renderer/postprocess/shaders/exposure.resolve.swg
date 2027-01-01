#global #[Swag.StrictSafety]
#global internal
#global namespace Shading

// The push constants of the shader that turns the histogram into an exposure.
struct ExposurePush
{
    tables: U32x4     // Histogram, state, 1 for instant metering, and the number of histogram stripes.
    range:  F32x4     // Lowest log2 luminance, width of the range, manual exposure scale, compensation.
    limits: F32x4     // Lowest and highest EV100, share of the change applied this frame, low percentile.
    extra:  F32x2     // High percentile and inverse fixed-point sub-bin scale.
    cut:    Sampled   // The existing one-texel camera cut flag, when available.
    gray:   f32       // EV100 of a luminance of one for the middle gray of the meter.
}

private const BinCount = 64_u32
private groupshared var Bins, Moments: [BinCount] u32

// Returns the mean log2 luminance of the bins of a histogram between its two percentiles, and the EV100 that it asks for, or `before` and
// `average` for a black frame.
func meteredExposure(push: *const ExposurePush, bins, moments: [BinCount] u32, before, average: f32, cut = false)->struct {ev, average: f32}
{
    var total = 0.0_f32
    for i in 1_u32 until BinCount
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
    for i in 1_u32 until BinCount
    {
        let count  = cast(f32, bins[i])
        let weight = clamp(seen + count, low, high) - clamp(seen, low, high)
        let offset = push.extra.y > 0 ? cast(f32, moments[i]) * push.extra.y / Swag.max(count, 1) : 0.5
        sumWeight += weight
        sumLog    += weight * (push.range.x + (cast(f32, i - 1) + offset) / 63 * push.range.y)
        seen      += count
    }

    // The histogram holds exposed luminance: remove the manual scale, then the saturation based EV100 that
    // exposes the average as the middle gray.
    let result = sumWeight > 0 ? sumLog / sumWeight : push.range.x
    let target = clamp(result - Swag.log2(push.range.z) + push.gray, push.limits.x, push.limits.y) - push.range.w
    return {push.tables.z != 0 or cut ? target : before + (target - before) * push.limits.z, result}
}

// Turns the exposure histogram into the exposure of the frame, then clears the histogram for the next frame.
#[Swag.Shader.Compute(64)]
func resolveExposure(push: ExposurePush)
{
    let index     = Swag.Shader.localInvocationIndex()
    let histogram = writableAt!{u32}(push.tables.x)
    var count, moment: u32
    for stripe in push.tables.w
    {
        let first = stripe * BinCount * 2 + index
        count  += histogram[first]
        moment += histogram[first + BinCount]
        histogram[first]            = 0
        histogram[first + BinCount] = 0
    }

    Bins[index]    = count
    Moments[index] = moment
    Swag.Shader.workgroupBarrier()
    if index != 0
    {
        return
    }

    // EV100, factor on exposed radiance, global log average, and log2 of this factor without the compensation.
    let state   = writableAt!{F32x4}(push.tables.y)
    let before  = state[0]
    let cut     = push.cut.exists() and push.cut.fetch([0, 0]).x > 0.5
    let metered = meteredExposure(ref push, Bins, Moments, before.x, before.z, cut)
    let scale   = 1 / (1.2 * Swag.exp2(metered.ev))
    let factor  = scale / push.range.z
    state[0] = [metered.ev, factor, metered.average, Swag.log2(factor) - push.range.w]
}
