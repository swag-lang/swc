//! Format: JPEG XL modular squeeze transform.
//! Role: Restores integer component planes from their averages and residuals.

#global namespace Jxl
#global private

using Swag, Core, Core.Errors

const SqueezePlaneLimit = 64

struct SqueezeStep
{
    first, count:         u32
    horizontal, adjacent: bool
}

struct SqueezePlane
{
    width, height: u32
    horizontalShift, verticalShift: u32
    samples:       Array!{s32}
}

func readSqueezes(input: *BitInput, width, height, channels: u32)->Array!{SqueezeStep} fail
{
    const StepTiers:  [4] Tier = [{0, 0}, {4, 1}, {6, 9}, {8, 41}]
    const RangeTiers: [4] Tier = [{0, 1}, {0, 2}, {0, 3}, {4, 4}]
    let steps = try input.tier(StepTiers)
    if steps > SqueezePlaneLimit - channels
    {
        fail UnsupportedFormatError{"JPEG XL squeeze requires too many planes"}
    }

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
    if channels >= 3
    {
        result.add({1, 2, true, false})
        result.add({1, 2, false, false})
    }

    var w = width
    var h = height
    if w <= h and h > PreviewSide
    {
        result.add({0, channels, false, true})
        h = (h + 1) / 2
    }

    while w > PreviewSide or h > PreviewSide
    {
        if w > PreviewSide
        {
            result.add({0, channels, true, true})
            w = (w + 1) / 2
        }

        if h > PreviewSide
        {
            result.add({0, channels, false, true})
            h = (h + 1) / 2
        }
    }

    return #move result
}

func describeSqueezed(planes: *Array!{SqueezePlane}, steps: [..] const SqueezeStep, width, height, channels: u32) fail
{
    planes.reserve(SqueezePlaneLimit)
    for channels
    {
        // Keep the plane named so Array.add copies its default sample array into a separate slot.
        let plane = SqueezePlane{width, height}
        planes.add(plane)
    }

    for step in steps
    {
        let count = cast(u32, planes.count)
        let end   = step.first + step.count
        if end > count or step.count > SqueezePlaneLimit - count
        {
            fail UnsupportedFormatError{"JPEG XL squeezed plane range exceeds its limit"}
        }

        let offset = step.adjacent ? end : count
        planes.resize(count + step.count)
        var tail = count
        while tail > offset
        {
            tail -= 1
            planes[tail + step.count] = #move planes[tail]
        }

        for i in step.count
        {
            let mean   = ref planes[step.first + i]
            let detail = ref planes[offset + i]
            if not mean.width or not mean.height
            {
                fail InvalidFormatError{"JPEG XL squeeze targets an empty plane"}
            }

            if step.horizontal
            {
                detail.width         = mean.width / 2
                detail.height        = mean.height
                mean.width           -= detail.width
                mean.horizontalShift += 1
            }
            else
            {
                detail.width       = mean.width
                detail.height      = mean.height / 2
                mean.height        -= detail.height
                mean.verticalShift += 1
            }

            detail.horizontalShift = mean.horizontalShift
            detail.verticalShift   = mean.verticalShift
        }
    }
}

#[Swag.Inline]
func squeezeTendency(previous, average, next: s32)->s32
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

func restoreSqueezed(mean: *SqueezePlane, detail: *const SqueezePlane, horizontal: bool) fail
{
    let width  = horizontal ? mean.width + detail.width : mean.width
    let height = horizontal ? mean.height : mean.height + detail.height
    if not detail.width or not detail.height
    {
        mean.horizontalShift -= cast(u32, horizontal)
        mean.verticalShift   -= cast(u32, not horizontal)
        return
    }

    var result: Array!{s32}
    result.reserve(cast(u64, width) * height)
    result.count = cast(u64, width) * height
    let output       = result.storage()
    let averages     = mean.samples.storage()
    let errors       = detail.samples.storage()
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
        let average     = averages + cast(u64, y) * meanStride
        let residual    = errors + cast(u64, y) * errorStride
        let destination = output + cast(u64, y) * packedStride
        var previous    = average[0]
        for x in pairs
        {
            let index      = x * inputStep
            let value      = average[index]
            let next       = x + 1 < available ? average[index + inputStep] : value
            let difference = residual[index] + squeezeTendency(previous, value, next)
            let first      = value + difference / 2
            let second     = first - difference
            if Math.abs(first) > 0x100000 or Math.abs(second) > 0x100000
            {
                fail InvalidFormatError{"JPEG XL inverse squeeze exceeds the sample range"}
            }

            destination[2 * x * outputStep]       = first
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
    mean.horizontalShift -= cast(u32, horizontal)
    mean.verticalShift   -= cast(u32, not horizontal)
}

func readSqueezed(input: *BitInput, plan: *const ResidualPlan, image: *Image, transforms: *const GroupTransforms, width, height: u32, layout: SampleLayout) fail
{
    let steps = transforms.squeezes.toSlice()
    var planes: Array!{SqueezePlane}
    try describeSqueezed(ref planes, steps, width, height, layout.channels)
    var distanceWidth: u32
    for ref plane in planes
    {
        distanceWidth = Math.max(distanceWidth, plane.width)
    }

    let capacity = width * height * layout.channels
    var run      = ResidualRun{state: try beginEntropy(input, ref plan.coding)}
    run.init(ref plan.coding, capacity, distanceWidth)
    for ref plane, channel in planes where plane.width and plane.height
    {
        let samples = cast(u64, plane.width) * plane.height
        plane.samples.reserve(samples)
        plane.samples.count = samples
        var references: [4] maybe [*] const s32
        var before = channel
        var count:      u32
        while before and count < plan.references
        {
            before -= 1
            let source = ref planes[before]
            if source.width == plane.width and
               source.height == plane.height and
               source.horizontalShift == plane.horizontalShift and
               source.verticalShift == plane.verticalShift
            {
                references[count] = source.samples.storage()
                count += 1
            }
        }

        try readPlane(input,
                      plan,
                      ref run,
                      plane.samples.toSlice(),
                      plane.width,
                      plane.height,
                      cast(u32, channel),
                      0,
                      capacity,
                      ref transforms.weights,
                      ref references)
    }

    try finishEntropy(run.state, ref plan.coding)
    try input.align()
    if input.offset >> 3 != input.source.count
    {
        fail InvalidFormatError{"JPEG XL squeezed group has unexpected trailing bytes"}
    }

    var index = steps.count
    while index
    {
        index -= 1
        let step   = steps[index]
        let offset = step.adjacent ? step.first + step.count : cast(u32, planes.count) - step.count
        for i in step.count
        {
            try restoreSqueezed(ref planes[step.first + i], ref planes[offset + i], step.horizontal)
        }

        for i in offset until cast(u32, planes.count) - step.count
        {
            planes[i] = #move planes[i + step.count]
        }

        planes.resize(planes.count - step.count)
    }

    var pixels: [5] Array!{s32}
    for c in layout.channels
    {
        pixels[c] = #move planes[c].samples
    }

    undoColorRange(ref pixels, transforms, 0, transforms.colorCount, width * height)
    clampDisplayPlanes(ref pixels, layout)
    if layout.wide
    {
        try writeGroupPixels!{u16}(image, ref pixels, {}, 0, 0, width, height, layout, [])
    }
    else
    {
        try writeGroupPixels!{u8}(image, ref pixels, {}, 0, 0, width, height, layout, [])
    }
}
