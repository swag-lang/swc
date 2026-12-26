//! Format: JPEG XL modular squeeze transform.
//! Role: Restores integer component planes from their averages and residuals.

#global #[Swag.StrictSafety]
#global namespace Jxl
#global private

using Swag, Core, Core.Errors

internal struct SqueezeStep
{
    first, count:         u32
    horizontal, adjacent: bool
}

// Reads explicit steps, or derives the default ones for `count` planes starting at `first`.
internal func readSqueezes(input: *BitInput, width, height, first, count: u32, pairsChroma: bool)->Array!{SqueezeStep} fail
{
    const StepTiers:  [4] Tier = [{0, 0}, {4, 1}, {6, 9}, {8, 41}]
    const RangeTiers: [4] Tier = [{0, 1}, {0, 2}, {0, 3}, {4, 4}]
    let steps = try input.tier(StepTiers)
    var result: Array!{SqueezeStep}
    if steps
    {
        result.reserve(steps)
        for steps
        {
            let horizontal = try input.read(1) != 0
            let adjacent   = try input.read(1) != 0
            result.add({try input.tier(ChannelTiers), try input.tier(RangeTiers), horizontal, adjacent})
        }

        return #move result
    }

    const PreviewSide = 8_u32
    if pairsChroma
    {
        result.add({first + 1, 2, true, false})
        result.add({first + 1, 2, false, false})
    }

    var w = width
    var h = height
    if w <= h and h > PreviewSide
    {
        result.add({first, count, false, true})
        h = (h + 1) / 2
    }

    while w > PreviewSide or h > PreviewSide
    {
        if w > PreviewSide
        {
            result.add({first, count, true, true})
            w = (w + 1) / 2
        }

        if h > PreviewSide
        {
            result.add({first, count, false, true})
            h = (h + 1) / 2
        }
    }

    return #move result
}

#[Swag.Inline]
func squeezeTendency!{T}(previous, average, next: T)->T
{
    let head = previous - average
    let tail = average - next
    if head and tail and (head ^ tail) < 0
    {
        return 0
    }

    let a = Math.abs(head)
    let b = Math.abs(tail)
    var prediction = (4 * a + 3 * b + 6) / 12
    if prediction - (prediction & 1) > 2 * a
    {
        prediction = 2 * a + 1
    }

    if prediction + (prediction & 1) > 2 * b
    {
        prediction = 2 * b
    }

    return previous < next ? -prediction : prediction
}

internal func restoreSqueezed!{T}(mean: *ModularPlane, detail: *const ModularPlane, horizontal: bool) fail
    where ends mean.samples
{
    let width  = horizontal ? mean.width + detail.width : mean.width
    let height = horizontal ? mean.height : mean.height + detail.height
    if not detail.width or not detail.height
    {
        mean.horizontalShift -= cast(s32, horizontal)
        mean.verticalShift   -= cast(s32, not horizontal)
        return
    }

    var result: Array!{s32}
    result.reserve(cast(u64, width) * height)
    result.resizeUninitialized(cast(u64, width) * height)
    let output       = result.toSlice()
    let averages     = mean.samples.toSlice()
    let errors       = detail.samples.toSlice()
    let rows         = horizontal ? height : width
    let inputStep    = horizontal ? 1_u32 : width
    let outputStep   = inputStep
    let meanStride   = horizontal ? mean.width : 1_u32
    let errorStride  = horizontal ? detail.width : 1_u32
    let packedStride = horizontal ? width : 1_u32
    let pairs        = horizontal ? detail.width : detail.height
    let available    = horizontal ? mean.width : mean.height
    for y in rows
    {
        let average     = averages[cast(u64, y) * meanStride to]
        let residual    = errors[cast(u64, y) * errorStride to]
        let destination = output[cast(u64, y) * packedStride to]
        var previous    = cast(T, average[0])
        for x in pairs
        {
            let index      = x * inputStep
            let value      = cast(T, average[index])
            let next       = x + 1 < available ? cast(T, average[index + inputStep]) : value
            let difference = residual[index] + squeezeTendency!{T}(previous, value, next)
            let first      = value + difference / 2
            let second     = try checkedSample!{T}(first - difference)
            destination[2 * x * outputStep]       = try checkedSample!{T}(first)
            destination[(2 * x + 1) * outputStep] = second
            previous = second
        }

        if available > pairs
        {
            destination[2 * pairs * outputStep] = average[pairs * inputStep]
        }
    }

    mean.samples         = #move result
    mean.width           = width
    mean.height          = height
    mean.horizontalShift -= cast(s32, horizontal)
    mean.verticalShift   -= cast(s32, not horizontal)
}
