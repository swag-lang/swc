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
    curves:    [3, 256] s32     // The scale of a sample of eight bits, then how much the next one adds in the high half.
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
    let lag     = grain.lag
    let side    = 2 * lag + 1
    let lowest  = -(128_s32 << (bitDepth - 8))
    let current = coefficients + lag * side
    for row in 3_u32 until height
    {
        // The rows above are complete, unlike the noise on the left of a value.
        let line   = template + row * TemplateWidth
        var sums: [TemplateWidth + 14] s32
        var column = 3_u32
        while column < width - 3
        {
            var low, high: Simd.S32x8
            for y in lag
            {
                let source = line + column - (lag - y) * TemplateWidth - lag
                var x      = 0_u32
                while x < side
                {
                    let last    = x + 1 == side
                    let weights = pairLanes(coefficients[y * side + x], last ? 0_s32 : cast(s32, coefficients[y * side + x + 1]))
                    let pair    = mulPairs(Simd.loadWide(source + x), Simd.loadWide(source + x + (last ? 0_u32 : 1_u32)), weights)
                    low  += pair.low
                    high += pair.high
                    x    += 2
                }
            }

            Simd.store(sums.buffer + column - 3, Simd.join(Simd.lowHalf(low), Simd.lowHalf(high)))
            Simd.store(sums.buffer + column + 5, Simd.join(Simd.highHalf(low), Simd.highHalf(high)))
            column += 16
        }

        for index in 3_u32 until width - 3
        {
            var sum = sums[index - 3]
            for x in lag
            {
                sum += cast(s32, line[index - lag + x]) * current[x]
            }

            if chroma and grain.lumaPointCount
            {
                let source = luma + (((row - 3) << subsamplingY) + 3) * TemplateWidth + ((index - 3) << subsamplingX) + 3
                var total  = 0_s32
                for y in subsamplingY + 1
                {
                    for x in subsamplingX + 1
                    {
                        total += source[y * TemplateWidth + x]
                    }
                }

                sum += roundShift(total, subsamplingX + subsamplingY) * current[lag]
            }

            line[index] = cast(s16, clamp(line[index] + roundShift(sum, grain.coefficientShift), lowest, -lowest - 1))
        }
    }
}

private func fillCurve(output: [*] s32, points: [*] const GrainPoint, count: u32)
{
    var curve: [256] u8
    if not count
    {
        Memory.clear(output, 256 * #sizeof(s32))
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

    for value in 256_u32
    {
        output[value] = (cast(s32, curve[min(value + 1, 255_u32)]) - curve[value]) * 65536 + curve[value]
    }
}

// The scales of sixteen samples, which grow with the bits below the top eight ones.
#[Swag.Inline]
private func scaleSamples(curve: [*] const s32, samples: Simd.S16x16, bitDepth: u32)->Simd.S16x16
{
    #[Swag.Inline]
    func scaleHalf(curve: [*] const s32, samples: Simd.S32x8, shift: u32)->Simd.S32x8
    {
        let steps = cast #bit(Simd.S16x16, Simd.gather(curve, cast #bit(Simd.U32x8, samples >> shift)))
        if not shift
        {
            return cast #bit(Simd.S32x8, steps) & 255
        }

        let parts = ((samples & ((1_s32 << shift) - 1)) << 16) | (1_s32 << shift)
        return (Simd.mulAddPairs(steps, cast #bit(Simd.S16x16, parts)) + (1_s32 << (shift - 1))) >> shift
    }

    let shift = bitDepth - 8
    return Simd.join(Simd.packSigned(scaleHalf(curve, Simd.widen(Simd.lowHalf(samples)), shift)), Simd.packSigned(scaleHalf(curve, Simd.widen(Simd.highHalf(samples)), shift)))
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
    // Where the noise of a row of a block starts.
    #[Swag.Inline]
    mtd const place(offsets: GrainOffsets, row: u32)->[*] const s16
    {
        let x = .halfX ? 6 + offsets.x : 9 + 2 * offsets.x
        let y = .halfY ? 6 + offsets.y : 9 + 2 * offsets.y
        return .template + (y + row) * TemplateWidth + x
    }

    // Loads a row of noise, blended with that of the block on its left.
    #[Swag.Inline]
    mtd const loadRow(output: [*] s16, own, beside: GrainOffsets, row: u32)
    {
        let source = .place(own, row)
        Simd.store(output, Simd.loadWide(source))
        Simd.store(output + 16, Simd.loadWide(source + 16))
        if not .overLeft
        {
            return
        }

        let before = .place(beside, row) + (.halfX ? 16_u32 : 32_u32)
        for column in .halfX ? 1_u32 : 2_u32
        {
            let weights = blendWeights(column, .halfX)
            output[column] = cast(s16, clamp((before[column] * weights.before + source[column] * weights.after + 16) >> 5, .lowest, -.lowest - 1))
        }
    }

    // Loads a row of noise, blended with that of the blocks on the left and above.
    mtd const load(output: [*] s16, row: u32)
    {
        .loadRow(output, .current, .left, row)
        if not .overTop or row >= (.halfY ? 1_u32 : 2_u32)
        {
            return
        }

        var before: [32] s16
        .loadRow(before.buffer, .above, .corner, row + (.halfY ? 16_u32 : 32_u32))
        let weights = blendWeights(row, .halfY)
        for half in 2_u32
        {
            let line  = output + half * 16
            let sums  = mulPairs(Simd.loadWide(before.buffer + half * 16), Simd.loadWide(line), pairLanes(weights.before, weights.after))
            let noise = roundLanes(sums.low, sums.high, {16, 5})
            Simd.store(line, max(min(noise, Simd.splatWide(cast(s16, -.lowest - 1))), Simd.splatWide(cast(s16, .lowest))))
        }
    }
}

private struct BlendWeights
{
    before: s32
    after:  s32
}

// The weights of two blocks, out of 32, where they overlap by one or two samples.
#[Swag.Inline]
private func blendWeights(step: u32, half: bool)->BlendWeights
{
    if half
    {
        return {23, 22}
    }

    return step ? BlendWeights{17, 27} : BlendWeights{27, 17}
}

// Loads up to 32 samples of a line as words, repeating the last one beyond.
#[Swag.Inline]
private func loadSome!{T}(output: [*] s16, source: [*] const T, count: u32)
{
    if count >= 32
    {
        Simd.store(output, loadLanes!{T}(source, 16))
        Simd.store(output + 16, loadLanes!{T}(source + 16, 16))
        return
    }

    for index in 32_u32
    {
        output[index] = cast(s16, source[min(index, count - 1)])
    }
}

// The samples of a row of luma that chroma follows, averaged when it has half of them.
#[Swag.Inline]
private func followLuma!{T}(output: [*] s16, source: [*] const T, count: u32, half: bool)
{
    loadSome!{T}(output, source, count)
    if half
    {
        let ones  = Simd.splatWide(1_s16)
        let first = (Simd.mulAddPairs(Simd.loadWide(output), ones) + 1) >> 1
        let last  = (Simd.mulAddPairs(Simd.loadWide(output + 16), ones) + 1) >> 1
        Simd.store(output, Simd.join(Simd.packSigned(first), Simd.packSigned(last)))
    }
}

// The range of the samples of a plane.
private struct GrainRange
{
    lowest:  s32
    highest: s32
}

// Adds the noise of one block to a plane. `luma` holds the first luma sample of the block, with
// `lumaCount` ones in a row, for a plane of chroma whose scales follow it.
private func addBlockNoise!{T, Chroma: bool}(output: [*] T, stride: u32, luma: [*] const T, lumaStride, lumaCount, width, height: u32, block: *const GrainBlock, curve: [*] const s32, grain: *const FilmGrain, chroma: *const GrainChroma, range: GrainRange, bitDepth: u32)
{
    let unit    = 1_s32 << (bitDepth - 8)
    let lowest  = Simd.splatWide(cast(s16, range.lowest))
    let highest = Simd.splatWide(cast(s16, range.highest))
    let largest = Simd.splatWide(cast(s16, 256 * unit - 1))
    let weights = pairLanes(chroma.lumaMultiplier, chroma.multiplier)
    let offset  = Simd.splatWide(cast(s16, chroma.offset * unit))
    var known, noise, followed: [32] s16
    for row in height
    {
        let line = output + cast(u64, row) * stride
        block.load(noise.buffer, row)
        loadSome!{T}(known.buffer, line, width)
        #static if Chroma
        {
            followLuma!{T}(followed.buffer, luma + cast(u64, row) * lumaStride, lumaCount, block.halfX)
        }

        var column = 0_u32
        while column < width
        {
            let sample = Simd.loadWide(known.buffer + column)
            var place  = sample
            #static if Chroma
            {
                place = Simd.loadWide(followed.buffer + column)
                if not grain.chromaFromLuma
                {
                    let sums = mulPairs(place, sample, weights)
                    place = Simd.packSigned(sums.low >> 6, sums.high >> 6)
                    place = max(min(Simd.addSaturating(place, offset), largest), Simd.splatWide(0_s16))
                }
            }

            // Scales hold eight bits, so the shift moves into the factor.
            let scale = scaleSamples(curve, place, bitDepth) << (15 - grain.scalingShift)
            let value = sample + Swag.vecMulRoundQ15(Simd.loadWide(noise.buffer + column), scale)
            storeSome!{T}(line + column, max(min(value, highest), lowest), width - column)
            column += 16
        }
    }

    #static if not Chroma
    {
        discard luma
        discard lumaStride
        discard lumaCount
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
                let line   = cast([*] T, unwrap picture.planes[plane]) + cast(u64, top) * picture.strides[plane] + start
                let stride = picture.strides[plane]
                if not plane
                {
                    addBlockNoise!{T, false}(line, stride, line, stride, width, width, height, ref block, curve, grain, ref grain.chroma[0], {lowest, highestLuma}, bitDepth)
                    continue
                }

                let lumaStride = picture.strides[0] << subY
                let luma       = cast([*] const T, unwrap picture.planes[0]) + cast(u64, top) * lumaStride + group * 32
                addBlockNoise!{T, true}(line, stride, luma, lumaStride, min(32_u32, picture.width - group * 32), width, height, ref block, curve, grain, ref grain.chroma[plane - 1], {lowest, highestChroma}, bitDepth)
            }
        }
    }
}
