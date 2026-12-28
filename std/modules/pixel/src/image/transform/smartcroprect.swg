#global #[Swag.StrictSafety]
using Core

public impl Image
{
    // Selects how [[Pixel.Image.smartCropRect]] positions a cover crop.
    enum SmartCropMode
    {
        Attention     // Centers the crop over the most visually salient region.
        Entropy       // Trims the edges whose luminance histograms carry less information.
        Center        // Centers the crop on the source.
        None          // Keeps the entire source.
    }

    // Returns the largest crop with the supplied width-to-height ratio, in source pixel coordinates.
    //
    // `aspect` must be finite and positive. The source must be valid. The result can have
    // fractional edges, for use when sampling a texture. With `.None`, the result is the source
    // bounds. The analysis uses a reduced working copy and leaves the source pixels unchanged.
    mtd const smartCropRect(aspect: f32, mode = SmartCropMode.Attention)->Math.Rectangle
    {
        Swag.assert(.isValid() and Math.isFinite(aspect) and aspect > 0)
        if mode == .None
        {
            return {0, 0, cast(f32, .width), cast(f32, .height)}
        }
        let window = .smartCropWindow(aspect)
        if not window.needsCrop()
        {
            return {0, 0, window.sourceWidth, window.sourceHeight}
        }

        var center = window.center()
        switch #complete mode
        {
        case .Attention:     center = .attentionCropCenter(window.width / window.sourceWidth, window.height / window.sourceHeight)
        case .Entropy:       center = .entropyCropCenter(window)
        case .Center, .None: break
        }
        return window.place(center)
    }
}

internal const AttentionSide = 32
internal const AttentionCells = AttentionSide * AttentionSide

internal struct AttentionBlurInput
{
    values: [AttentionCells + AttentionSide] f32
    radius: s32
}

private impl Image
{
    // Smooths an edge and color map at the crop scale, then centers the crop on the peak.
    mtd const attentionCropCenter(widthFraction, heightFraction: f32)->Math.Point
    {
        let input = .attentionBlurInput(widthFraction, heightFraction)
        let values = attentionBlurCpu(ref input)
        return .attentionCropPeak(values)
    }

    mtd const entropyCropCenter(window: SmartCropWindow)->Math.Point
    {
        let plan = planEntropyCrop(.width, .height, window)
        if plan.rounds == 0
        {
            return window.center()
        }

        let sample = .resized(plan.width, plan.height, .Bilinear)
        let sampleView = ref sample
        let score = func|sampleView, plan|(trimmed, strip: s32, fromEnd: bool)->f32
        {
            var bins: [256] u32
            let start = fromEnd ? plan.length - trimmed - strip : trimmed
            for line in start until start + strip
            {
                for at in plan.breadth
                {
                    let color = plan.across ? sampleView.pixelColor(line, at) : sampleView.pixelColor(at, line)
                    bins[entropyColorBin(color.argb)] += 1
                }
            }
            return entropyHistogramScore(bins, strip * plan.breadth)
        }
        return window.entropyCenter(plan.across, entropyCropPosition(plan, score))
    }
}

// Keep the products and additions in the original order and round each separately.
#[Swag.StrictFloat]
private func attentionBlurPass(source, weights: [..] const f32, radius: s32, vertical: bool)->[AttentionCells] f32
{
    var result: #returntype
    let stride = vertical ? AttentionSide : 1
    for y in AttentionSide
    {
        for x in AttentionSide
        {
            let axis  = vertical ? y : x
            let index = y * AttentionSide + x
            var value: f32
            // Skip out-of-bounds terms to preserve the original zero padding.
            for offset in Math.max(-radius, -axis) to Math.min(radius, AttentionSide - 1 - axis)
            {
                value += source[index + offset * stride] * weights[Math.abs(offset)]
            }
            result[index] = value
        }
    }
    return result
}

internal func attentionBlurCpu(input: *const AttentionBlurInput)->[AttentionCells] f32
{
    let weights = input.values[AttentionCells to]
    let horizontal = attentionBlurPass(input.values[until AttentionCells], weights, input.radius, false)
    return attentionBlurPass(horizontal, weights, input.radius, true)
}

internal impl Image
{
    // Color conversion and Gaussian weights use the same host arithmetic for both placements.
    mtd const attentionBlurInput(widthFraction, heightFraction: f32)->AttentionBlurInput
    {
        let sample = .resized(AttentionSide, AttentionSide, .Bilinear)
        var luminance, chroma: [AttentionSide, AttentionSide] f32
        for y in AttentionSide
        {
            for x in AttentionSide
            {
                let color   = sample.pixelColor(x, y)
                let opacity = cast(f32, color.a) / 255
                luminance[y, x] = color.relativeLuminance() * opacity
                chroma[y, x]    = cast(f32,
                                       Math.max(color.r, color.g, color.b) -
                                       Math.min(color.r, color.g, color.b)) * opacity / 255
            }
        }

        var input: AttentionBlurInput
        for y in AttentionSide
        {
            let above = Math.max(0, y - 1)
            let below = Math.min(AttentionSide - 1, y + 1)
            for x in AttentionSide
            {
                let left  = Math.max(0, x - 1)
                let right = Math.min(AttentionSide - 1, x + 1)
                let edge  = 4 * luminance[y, x] - luminance[y, left] - luminance[y, right] -
                            luminance[above, x] - luminance[below, x]
                input.values[y * AttentionSide + x] = Math.abs(edge) + chroma[y, x] * 0.2
            }
        }

        let sigma  = Math.sqrt(widthFraction * widthFraction + heightFraction * heightFraction) * AttentionSide / 10
        input.radius = cast(s32, Math.ceil(3 * sigma))
        for offset in 0 to input.radius
        {
            input.values[AttentionCells + offset] = Math.exp(-cast(f32, offset * offset) / (2 * sigma * sigma))
        }
        return input
    }

    mtd const attentionCropPeak(scores: [..] const f32)->Math.Point
    {
        let middle       = cast(f32, AttentionSide - 1) * 0.5
        var score: f32
        var bestDistance = Swag.F32.Max
        var best         = Math.Point{middle, middle}
        for y in AttentionSide
        {
            for x in AttentionSide
            {
                let value    = scores[y * AttentionSide + x]
                let dx       = x - middle
                let dy       = y - middle
                let distance = dx * dx + dy * dy
                let tied     = Math.abs(value - score) <= Math.ConstF32.Epsilon
                if value > score + Math.ConstF32.Epsilon or (tied and distance < bestDistance)
                {
                    score        = value
                    bestDistance = distance
                    best         = {x, y}
                }
            }
        }

        if score <= Math.ConstF32.Epsilon
        {
            best = {x: middle, y: middle}
        }

        return {(best.x + 0.5) * .width / AttentionSide, (best.y + 0.5) * .height / AttentionSide}
    }
}

internal struct SmartCropWindow
{
    sourceWidth, sourceHeight: f32
    width, height:             f32
}

internal impl SmartCropWindow
{
    mtd const needsCrop()->bool => .width != .sourceWidth or .height != .sourceHeight

    mtd const center()->Math.Point => {.sourceWidth * 0.5, .sourceHeight * 0.5}

    mtd const entropyCenter(across: bool, position: f32)->Math.Point
    {
        return {across ? position * .sourceWidth : .sourceWidth * 0.5,
                across ? .sourceHeight * 0.5 : position * .sourceHeight}
    }

    mtd const place(center: Math.Point)->Math.Rectangle
    {
        return {Math.clamp(center.x - .width * 0.5, 0, .sourceWidth - .width),
                Math.clamp(center.y - .height * 0.5, 0, .sourceHeight - .height),
                .width, .height}
    }
}

internal impl Image
{
    mtd const smartCropWindow(aspect: f32)->SmartCropWindow
    {
        let width  = cast(f32, .width)
        let height = cast(f32, .height)
        return {sourceWidth: width, sourceHeight: height, width: Math.min(width, height * aspect), height: Math.min(height, width / aspect)}
    }
}

internal struct EntropyCropPlan
{
    width, height:   s32
    length, breadth: s32
    keep, step:      s32
    rounds, tail:    s32
    across:          bool
}

internal func planEntropyCrop(sourceWidth, sourceHeight: s32, window: SmartCropWindow)->EntropyCropPlan
{
    const MaxSide = 160
    let scale  = Math.min(1.0_f32, cast(f32, MaxSide) / Math.max(sourceWidth, sourceHeight))
    let width  = Math.max(1, Math.roundS32(sourceWidth * scale))
    let height = Math.max(1, Math.roundS32(sourceHeight * scale))
    let widthFraction  = window.width / window.sourceWidth
    let heightFraction = window.height / window.sourceHeight
    let across  = widthFraction < heightFraction
    let length  = across ? width : height
    let breadth = across ? height : width
    let keep    = Math.max(1, Math.roundS32(length * Math.min(widthFraction, heightFraction)))
    let trim    = length - keep
    let step    = (trim + 7) / 8
    let rounds  = step != 0 ? (trim + step - 1) / step : 0
    let tail    = step != 0 ? trim - (rounds - 1) * step : 0
    return {width, height, length, breadth, keep, step, rounds, tail, across}
}

// The exact byte bin is shared with the shader. Color.argb is 0xAARRGGBB.
internal func entropyColorBin(argb: u32)->u32
{
    let red   = (argb >> 16) & 255
    let green = (argb >> 8) & 255
    let blue  = argb & 255
    let alpha = argb >> 24
    let luma  = (77 * red + 150 * green + 29 * blue) / 256
    return luma * alpha / 255
}

internal func entropyHistogramScore(histogram: [..] const u32, length: s32)->f32
{
    let count = cast(f32, length)
    var score: f32
    for frequency in histogram where frequency != 0
    {
        let p = cast(f32, frequency) / count
        score -= p * Math.log2(p)
    }
    return score
}

// Greedy entropy cropping compares equal-sized strips at the two ends of the trim axis.
internal func entropyCropPosition(plan: EntropyCropPlan, score: func||(s32, s32, bool)->f32)->f32
{
    var start = 0
    var end   = plan.length
    while end - start > plan.keep
    {
        let strip = Math.min(plan.step, end - start - plan.keep)
        let first = score(start, strip, false)
        let last  = score(plan.length - end, strip, true)
        if first < last or (first == last and start < plan.length - end)
        {
            start += strip
        }
        else
        {
            end -= strip
        }
    }
    return cast(f32, start + end) * 0.5 / plan.length
}
