//! Format: AV1 film grain.
//! Role: Synthesizes the noise a stream describes and adds it to a copy of the frame to show.
//
#global namespace Av1
#global internal

using Core, Core.Math

// One point of a scaling curve, in samples of eight bits.
struct GrainPoint
{
    value:   u8
    scaling: u8
}

// How a chroma plane without a curve of luma finds its place on its own one.
struct GrainChroma
{
    points:         [10] GrainPoint
    pointCount:     u32
    coefficients:   [25] s8     // Less 128. The one of luma comes last, right after those the lag uses.
    lumaMultiplier: s32         // Less 128.
    multiplier:     s32         // Less 128.
    offset:         s32         // Less 256.
}

// The parameters of a frame. Fields named after a coded value hold it with its bias removed.
struct FilmGrain
{
    seed:             u16
    lumaPoints:       [14] GrainPoint     // By increasing value.
    lumaPointCount:   u32
    chroma:           [2] GrainChroma     // The blue difference, then the red one.
    lumaCoefficients: [24] s8             // Less 128.
    lag:              u32                 // From 0 to 3.
    coefficientShift: u32                 // From 6 to 9.
    grainShift:       u32                 // From 0 to 3.
    scalingShift:     u32                 // From 8 to 11.
    chromaFromLuma:   bool                // Chroma follows the curve and the samples of luma.
    overlap:          bool
    restrictedRange:  bool
    identityMatrix:   bool     // The matrix of the sequence is the identity, so chroma has the range of luma.
}

// The planes of the picture to change, in native samples addressed as bytes. A monochrome one has no chroma.
struct GrainPicture
{
    planes:       [3] maybe [*] u8
    strides:      [3] u32     // Count samples.
    width:        u32
    height:       u32
    subsamplingX: u32
    subsamplingY: u32
    bitDepth:     u32
}

private const TemplateWidth  = 82_u32
private const TemplateHeight = 73_u32

struct GrainScratch
{
    templates: [3, TemplateWidth * TemplateHeight] s16
    curves:    [3, 256] u8
}

private struct GrainRandom
{
    state: u32
}

private impl GrainRandom
{
    #[Swag.Inline]
    mtd next(bits: u32)->u32
    {
        let bit = (.state ^ (.state >> 1) ^ (.state >> 3) ^ (.state >> 12)) & 1
        .state = (.state >> 1) | (bit << 15)
        return .state >> (16 - bits)
    }
}

private func fillNoise(template: [*] s16, width, height, seed, shift: u32)
{
    var random = GrainRandom{seed}
    for row in height
    {
        for column in width
        {
            template[row * TemplateWidth + column] = cast(s16, roundShift(GaussianNoise[random.next(11)], shift))
        }
    }
}

// Correlates the noise of a plane with its neighbours, and chroma with luma.
private func correlateNoise(template, luma: [*] s16, chroma: bool, grain: *const FilmGrain, coefficients: [*] const s8, width, height, subsamplingX, subsamplingY, bitDepth: u32)
{
    let lag    = cast(s32, grain.lag)
    let lowest = -(128_s32 << (bitDepth - 8))
    for row in 3_u32 until height
    {
        for column in 3_u32 until width - 3
        {
            let output = template + row * TemplateWidth + column
            var sum    = 0_s32
            var index  = 0_u32
            for y in -lag until 1
            {
                for x in -lag until lag + 1
                {
                    if not y and not x
                    {
                        break
                    }

                    sum   += cast(s32, (output + y * cast(s32, TemplateWidth) + x)[0]) * coefficients[index]
                    index += 1
                }
            }

            if chroma and grain.lumaPointCount
            {
                let source = luma + (((row - 3) << subsamplingY) + 3) * TemplateWidth + ((column - 3) << subsamplingX) + 3
                var total  = 0_s32
                for y in subsamplingY + 1
                {
                    for x in subsamplingX + 1
                    {
                        total += source[y * TemplateWidth + x]
                    }
                }

                sum += roundShift(total, subsamplingX + subsamplingY) * coefficients[index]
            }

            output[0] = cast(s16, clamp(output[0] + roundShift(sum, grain.coefficientShift), lowest, -lowest - 1))
        }
    }
}

private func fillCurve(curve: [*] u8, points: [*] const GrainPoint, count: u32)
{
    if not count
    {
        Memory.clear(curve, 256)
        return
    }

    for value in points[0].value
    {
        curve[value] = points[0].scaling
    }

    for index in 1_u32 until count
    {
        // Points that do not grow, which only corrupt streams have, span nothing.
        let first = points[index - 1]
        let last  = points[index]
        if last.value <= first.value
        {
            continue
        }

        let span  = cast(s32, last.value - first.value)
        let slope = (cast(s32, last.scaling) - first.scaling) * ((65536 + (span >> 1)) / span)
        for step in span
        {
            curve[first.value + cast(u32, step)] = cast(u8, first.scaling + ((step * slope + 32768) >> 16))
        }
    }

    for value in cast(u32, points[count - 1].value) until 256
    {
        curve[value] = points[count - 1].scaling
    }
}

#[Swag.Inline]
private func scaleNoise(curve: [*] const u8, sample, bitDepth: u32)->s32
{
    let shift = bitDepth - 8
    let index = sample >> shift
    let first = cast(s32, curve[index])
    if not shift or index == 255
    {
        return first
    }

    return first + roundShift((cast(s32, curve[index + 1]) - first) * cast(s32, sample & ((1_u32 << shift) - 1)), shift)
}

// Where a block of 32 luma samples a side takes its noise in the templates, from 0 to 15.
private struct GrainOffsets
{
    x: u32
    y: u32
}

// The noise of one block of a plane, with that of the blocks before it where they overlap.
private struct GrainBlock
{
    template: [*] const s16
    current:  GrainOffsets
    left:     GrainOffsets
    above:    GrainOffsets
    corner:   GrainOffsets
    overLeft: bool
    overTop:  bool
    halfX:    bool
    halfY:    bool
    lowest:   s32
}

private impl GrainBlock
{
    #[Swag.Inline]
    mtd const read(offsets: GrainOffsets, column, row: u32)->s32
    {
        let x = .halfX ? 6 + offsets.x : 9 + 2 * offsets.x
        let y = .halfY ? 6 + offsets.y : 9 + 2 * offsets.y
        return .template[(y + row) * TemplateWidth + x + column]
    }

    #[Swag.Inline]
    mtd const mix(before, after: s32, step: u32, half: bool)->s32
    {
        var sum: s32
        if half
        {
            sum = before * 23 + after * 22
        }
        else
        {
            sum = step ? before * 17 + after * 27 : before * 27 + after * 17
        }

        return clamp((sum + 16) >> 5, .lowest, -.lowest - 1)
    }

    // The noise of a row of the block, blended with the block on its left.
    #[Swag.Inline]
    mtd const across(own, beside: GrainOffsets, column, row: u32)->s32
    {
        let noise = .read(own, column, row)
        if not .overLeft or column >= (.halfX ? 1_u32 : 2_u32)
        {
            return noise
        }

        return .mix(.read(beside, column + (.halfX ? 16_u32 : 32_u32), row), noise, column, .halfX)
    }

    mtd const at(column, row: u32)->s32
    {
        let noise = .across(.current, .left, column, row)
        if not .overTop or row >= (.halfY ? 1_u32 : 2_u32)
        {
            return noise
        }

        return .mix(.across(.above, .corner, column, row + (.halfY ? 16_u32 : 32_u32)), noise, row, .halfY)
    }
}

// Adds the grain of a frame to `picture` in place, which must not be a reference any more.
func applyFilmGrain!{T}(picture: *const GrainPicture, grain: *const FilmGrain, scratch: *GrainScratch)
{
    let bitDepth  = picture.bitDepth
    let unit      = 1_s32 << (bitDepth - 8)
    let hasChroma = picture.planes[1] != null and picture.planes[2] != null
    let templates = scratch.templates.buffer
    let curves    = scratch.curves.buffer
    let noise     = 12 - bitDepth + grain.grainShift

    // Draw the templates and the scaling curves.
    var active: [3] bool
    active[0] = grain.lumaPointCount != 0
    if active[0]
    {
        fillNoise(templates, TemplateWidth, TemplateHeight, grain.seed, noise)
        correlateNoise(templates, templates, false, grain, grain.lumaCoefficients.buffer, TemplateWidth, TemplateHeight, 0, 0, bitDepth)
        fillCurve(curves, grain.lumaPoints.buffer, grain.lumaPointCount)
    }

    if hasChroma
    {
        const Seeds: [2] u32 = [0xB524, 0x49D8]
        let width  = picture.subsamplingX ? 44_u32 : TemplateWidth
        let height = picture.subsamplingY ? 38_u32 : TemplateHeight
        for plane in 2_u32
        {
            let chroma   = ref grain.chroma[plane]
            let template = templates + (plane + 1) * TemplateWidth * TemplateHeight
            let points   = grain.chromaFromLuma ? grain.lumaPointCount : chroma.pointCount
            active[plane + 1] = grain.chromaFromLuma or points != 0
            if active[plane + 1]
            {
                fillNoise(template, width, height, grain.seed ^ Seeds[plane], noise)
                correlateNoise(template, templates, true, grain, chroma.coefficients.buffer, width, height, picture.subsamplingX, picture.subsamplingY, bitDepth)
                fillCurve(curves + (plane + 1) * 256, grain.chromaFromLuma ? grain.lumaPoints.buffer : chroma.points.buffer, points)
            }
        }
    }

    let lowest        = grain.restrictedRange ? 16 * unit : 0_s32
    let highestLuma   = grain.restrictedRange ? 235 * unit : 256 * unit - 1
    let highestChroma = grain.restrictedRange and not grain.identityMatrix ? 240 * unit : highestLuma

    #[Swag.Inline]
    func startStripe(seed: u16, stripe: u32)->GrainRandom
    {
        return {seed ^ (((stripe * 37 + 178) & 255) << 8) ^ ((stripe * 173 + 105) & 255)}
    }

    #[Swag.Inline]
    func nextOffsets(random: *GrainRandom)->GrainOffsets
    {
        let value = random.next(8)
        return {x: value >> 4, y: value & 15}
    }

    // Chroma goes first in each block, as it follows the luma samples without noise.
    for stripe in (picture.height + 31) / 32
    {
        var random = startStripe(grain.seed, stripe)
        var before = startStripe(grain.seed, stripe ? stripe - 1 : 0_u32)
        var current, left, above, corner: GrainOffsets
        for group in (picture.width + 31) / 32
        {
            left    = current
            corner  = above
            current = nextOffsets(ref random)
            above   = nextOffsets(ref before)
            for order in 3_u32
            {
                let plane = 2 - order
                if not active[plane]
                {
                    continue
                }

                let subX   = plane ? picture.subsamplingX : 0_u32
                let subY   = plane ? picture.subsamplingY : 0_u32
                let start  = (group * 32) >> subX
                let top    = (stripe * 32) >> subY
                let width  = min(32 >> subX, ((picture.width + subX) >> subX) - start)
                let height = min(32 >> subY, ((picture.height + subY) >> subY) - top)
                let curve  = curves + plane * 256
                let block  = GrainBlock{
                    template: templates + plane * TemplateWidth * TemplateHeight, current: current, left: left, above: above, corner: corner,
                    overLeft: grain.overlap and group > 0, overTop: grain.overlap and stripe > 0, halfX: subX != 0, halfY: subY != 0, lowest: -128 * unit}
                for row in height
                {
                    let line = cast([*] T, unwrap picture.planes[plane]) + cast(u64, top + row) * picture.strides[plane] + start
                    let luma = cast([*] const T, unwrap picture.planes[0]) + (cast(u64, top + row) << subY) * picture.strides[0]
                    for column in width
                    {
                        let sample = cast(s32, line[column])
                        var place  = cast(u32, sample)
                        if plane
                        {
                            let at    = (start + column) << subX
                            let other = subX ? (cast(u32, luma[at]) + luma[min(at + 1, picture.width - 1)] + 1) >> 1 : cast(u32, luma[at])
                            place = other
                            if not grain.chromaFromLuma
                            {
                                let chroma   = ref grain.chroma[plane - 1]
                                let combined = cast(s32, other) * chroma.lumaMultiplier + sample * chroma.multiplier
                                place = cast(u32, clamp((combined >> 6) + chroma.offset * unit, 0, 256 * unit - 1))
                            }
                        }

                        let value = roundShift(scaleNoise(curve, place, bitDepth) * block.at(column, row), grain.scalingShift)
                        line[column] = cast(T, clamp(sample + value, lowest, plane ? highestChroma : highestLuma))
                    }
                }
            }
        }
    }
}
