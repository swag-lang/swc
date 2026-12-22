//! Format: AV1 inter prediction.
//! Role: Interpolates blocks out of the reference frames, at their own scale or resampled.
//
#global namespace Av1
#global internal

using Core, Core.Math

// Numbered as in the format.
enum Interpolation: u8
{
    Regular
    Smooth
    Sharp
    Bilinear
}

// One plane of a reference frame. Samples outside of it repeat its nearest edge sample.
struct ReferencePlane
{
    samples:    maybe [*] const u8     // Native samples, whose strides count samples.
    stride:     u32
    lastColumn: s32
    lastRow:    s32
}

// The size of a reference over the one of the frame, in units of 1 / 16384.
struct ReferenceScale
{
    x: s32
    y: s32
}

// Where a block starts in a reference and the distance between two of its samples, in units of 1 / 1024
// of a sample.
struct ReferencePosition
{
    x:     s32
    y:     s32
    stepX: s32
    stepY: s32
}

const MaxBlock = 128_u32

// A block spans at most twice its sides in the reference, and the filters read some samples more.
private const WindowStride = 2 * MaxBlock + 32
private const WindowRows   = 2 * MaxBlock + 8

struct InterScratch
{
    window: [WindowStride * WindowRows] u16     // A part of the reference completed with repeated edge samples.
    rows:   [MaxBlock * WindowRows] s16         // Horizontal results the vertical filter reads.
}

// Scales a reference to the frame, both in luma samples. The reference width is the upscaled one.
//
// Returns zeros for a reference larger than twice the frame or smaller than its sixteenth, which the
// format forbids and no prediction accepts.
func referenceScale(referenceWidth, referenceHeight, width, height: u32)->ReferenceScale
{
    if 2 * width < referenceWidth or
       2 * height < referenceHeight or
       width > 16 * referenceWidth or
       height > 16 * referenceHeight
    {
        return {0, 0}
    }

    return {cast(s32, ((cast(u64, referenceWidth) << 14) + width / 2) / width), cast(s32, ((cast(u64, referenceHeight) << 14) + height / 2) / height)}
}

// Places the block at `column` and `row` of a plane in a reference, moved by a vector in eighths of a
// luma sample.
func referencePosition(scale: ReferenceScale, column, row: u32, vectorRow, vectorColumn: s32, subsamplingX, subsamplingY: u32)->ReferencePosition
{
    #[Swag.Inline]
    func start(at: u32, vector: s32, subsampling: u32, scale: s32)->s32
    {
        let center = (cast(s64, at) << 4) + ((2 * vector) >> cast(u8, subsampling)) + 8
        return cast(s32, roundShiftSymmetric(center * scale - (8_s64 << 14), 8)) + 32
    }

    return {x: start(column, vectorColumn, subsamplingX, scale.x), y: start(row, vectorRow, subsamplingY, scale.y),
            stepX: (scale.x + 8) >> 4, stepY: (scale.y + 8) >> 4}
}

private func subpixelKernel(filter: Interpolation, side: u32, position: s32)->[*] const s16
{
    var index = cast(u32, filter)
    if side <= 4 and filter != .Bilinear
    {
        index = filter == .Smooth ? 5 : 4
    }

    return cast([*] const s16, SubpixelKernels.buffer) + index * 128 + cast(u32, (position >> 6) & 15) * 8
}

// The taps of a kernel that weigh something, two by two, each pair repeated over a vector.
private struct TapPairs
{
    bytes: [4] Simd.S8x32     // Halves of the taps, which are all even.
    words: [4] Simd.S16x16
    first: u32     // The first tap in use.
    count: u32     // Three pairs unless the kernel uses its outer taps.
}

private func tapPairs(kernel: [*] const s16)->TapPairs
{
    var result: TapPairs
    result.count = kernel[0] or kernel[7] ? 4 : 3
    result.first = 4 - result.count
    for index in result.count
    {
        let low  = kernel[result.first + 2 * index]
        let high = kernel[result.first + 2 * index + 1]
        result.bytes[index] = cast #bit(Simd.S8x32, Simd.splatWide((cast #wrap(u16, low >> 1) & 0xFF) | (cast #wrap(u16, high >> 1) << 8)))
        result.words[index] = cast #bit(Simd.S16x16, Simd.splatWide(cast #wrap(u32, low) & 0xFFFF | (cast #wrap(u32, high) << 16)))
    }

    return result
}

// Half the sums of the products of sixteen lines of taps along a row.
#[Swag.Inline]
private func filterRowBytes!{Count: u32}(source: [*] const u8, taps: *const TapPairs)->Simd.S16x16
{
    const Places: [4] Simd.U8x16 = [
        [0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6, 7, 7, 8],
        [2, 3, 3, 4, 4, 5, 5, 6, 6, 7, 7, 8, 8, 9, 9, 10],
        [4, 5, 5, 6, 6, 7, 7, 8, 8, 9, 9, 10, 10, 11, 11, 12],
        [6, 7, 7, 8, 8, 9, 9, 10, 10, 11, 11, 12, 12, 13, 13, 14]]
    let samples = Simd.join(Simd.load(source), Simd.load(source + 8))
    var sum     = Simd.mulAddPairs(Simd.shuffle(samples, Simd.join(Places[0], Places[0])), taps.bytes[0]) +
                  Simd.mulAddPairs(Simd.shuffle(samples, Simd.join(Places[1], Places[1])), taps.bytes[1]) +
                  Simd.mulAddPairs(Simd.shuffle(samples, Simd.join(Places[2], Places[2])), taps.bytes[2])
    #static if Count == 4
    {
        sum += Simd.mulAddPairs(Simd.shuffle(samples, Simd.join(Places[3], Places[3])), taps.bytes[3])
    }

    return sum
}

// Filters sixteen words along a row.
#[Swag.Inline]
private func filterRowWords!{Count: u32}(source: [*] const u16, taps: *const TapPairs, rounding: Rounding)->Simd.S16x16
{
    var low, high: Simd.S32x8
    for pair in Count
    {
        let first  = Simd.loadWide(source + 2 * pair)
        let second = Simd.loadWide(source + 2 * pair + 1)
        low  += Simd.mulAddPairs(cast #bit(Simd.S16x16, Simd.interleaveLow(first, second)), taps.words[pair])
        high += Simd.mulAddPairs(cast #bit(Simd.S16x16, Simd.interleaveHigh(first, second)), taps.words[pair])
    }

    return roundLanes(low, high, rounding)
}

// Filters rows to parts of `firstRound` bits less, or to samples when `Final`.
private func filterRows!{T, D, Final: bool, Count: u32}(destination: [*] D, stride: u32, source: [*] const T, sourceStride, width, height: u32, taps: *const TapPairs, bias: s16, bitDepth: u32)
{
    let first    = firstRound(bitDepth)
    let rest     = 7 - first
    let maximum  = maximumSample!{T}(bitDepth)
    let rounding = Rounding{1_s32 << (first - 1), first}
    for row in height
    {
        let input  = source + cast(u64, row) * sourceStride + taps.first
        let output = destination + cast(u64, row) * stride
        var column = 0_u32
        while column < width
        {
            var lanes: Simd.S16x16
            #static if T == u8
            {
                lanes = (filterRowBytes!{Count}(input + column, taps) + 2) >> 2
            }
            else
            {
                lanes = filterRowWords!{Count}(input + column, taps, rounding)
            }

            #static if Final
            {
                lanes = limitLanes!{D}((lanes + Simd.splatWide(cast(s16, 1_s32 << (rest - 1)))) >> rest, maximum)
            }
            else if T == u16
            {
                lanes -= Simd.splatWide(bias)
            }

            storeLanes!{D}(output + column, lanes, min(width, 16_u32))
            column += 16
        }
    }
}

// Filters bytes down columns of sixteen. `source` addresses the row of the first tap in use.
private func filterColumnBytes!{D, Final: bool, Count: u32}(destination: [*] D, stride: u32, source: [*] const u8, sourceStride, width, height: u32, taps: *const TapPairs)
{
    #[Swag.Inline]
    func weave(first, second: Simd.U8x16)->Simd.U8x32 => Simd.join(Simd.interleaveLow(first, second), Simd.interleaveHigh(first, second))

    #[Swag.Inline]
    func finish(pairs: *const ([4] Simd.U8x32), taps: *const TapPairs)->Simd.S16x16
    {
        var sum = Simd.mulAddPairs((deref pairs)[0], taps.bytes[0]) + Simd.mulAddPairs((deref pairs)[1], taps.bytes[1]) + Simd.mulAddPairs((deref pairs)[2], taps.bytes[2])
        #static if Count == 4
        {
            sum += Simd.mulAddPairs((deref pairs)[3], taps.bytes[3])
        }

        return Final ? (sum + 32) >> 6 : (sum + 2) >> 2
    }

    var column = 0_u32
    while column < width
    {
        // Rows come two by two: each parity keeps its own pairs, which move on by one.
        var line = source + column
        var last = Simd.load(line)
        var even, odd: [4] Simd.U8x32
        for pair in Count - 1
        {
            let first  = Simd.load(line + sourceStride)
            let second = Simd.load(line + 2 * sourceStride)
            even[pair] = weave(last, first)
            odd[pair]  = weave(first, second)
            last       = second
            line       += 2 * sourceStride
        }

        var output = destination + column
        for height / 2
        {
            let first  = Simd.load(line + sourceStride)
            let second = Simd.load(line + 2 * sourceStride)
            even[Count - 1] = weave(last, first)
            odd[Count - 1]  = weave(first, second)
            last            = second
            line            += 2 * sourceStride
            storeLanes!{D}(output, finish(ref even, taps), min(width, 16_u32))
            storeLanes!{D}(output + stride, finish(ref odd, taps), min(width, 16_u32))
            output += 2 * stride
            for pair in Count - 1
            {
                even[pair] = even[pair + 1]
                odd[pair]  = odd[pair + 1]
            }
        }

        column += 16
    }
}

private struct WovenWords
{
    low:  Simd.S16x16
    high: Simd.S16x16
}

// Filters words down columns of sixteen, like [[filterColumnBytes]].
private func filterColumnWords!{D, Count: u32}(destination: [*] D, stride: u32, source: [*] const s16, sourceStride, width, height: u32, taps: *const TapPairs, rounding: Rounding, maximum: s32)
{
    #[Swag.Inline]
    func weave(first, second: Simd.S16x16)->WovenWords
    {
        return {cast #bit(Simd.S16x16, Simd.interleaveLow(cast #bit(Simd.U16x16, first), cast #bit(Simd.U16x16, second))),
                cast #bit(Simd.S16x16, Simd.interleaveHigh(cast #bit(Simd.U16x16, first), cast #bit(Simd.U16x16, second)))}
    }

    #[Swag.Inline]
    func finish(pairs: *const ([4] WovenWords), taps: *const TapPairs, rounding: Rounding)->Simd.S16x16
    {
        var low, high: Simd.S32x8
        for pair in Count
        {
            low  += Simd.mulAddPairs((deref pairs)[pair].low, taps.words[pair])
            high += Simd.mulAddPairs((deref pairs)[pair].high, taps.words[pair])
        }

        return roundLanes(low, high, rounding)
    }

    var column = 0_u32
    while column < width
    {
        var line = source + column
        var last = Simd.loadWide(line)
        var even, odd: [4] WovenWords
        for pair in Count - 1
        {
            let first  = Simd.loadWide(line + sourceStride)
            let second = Simd.loadWide(line + 2 * sourceStride)
            even[pair] = weave(last, first)
            odd[pair]  = weave(first, second)
            last       = second
            line       += 2 * sourceStride
        }

        var output = destination + column
        for height / 2
        {
            let first  = Simd.loadWide(line + sourceStride)
            let second = Simd.loadWide(line + 2 * sourceStride)
            even[Count - 1] = weave(last, first)
            odd[Count - 1]  = weave(first, second)
            last            = second
            line            += 2 * sourceStride
            storeLanes!{D}(output, limitLanes!{D}(finish(ref even, taps, rounding), maximum), min(width, 16_u32))
            storeLanes!{D}(output + stride, limitLanes!{D}(finish(ref odd, taps, rounding), maximum), min(width, 16_u32))
            output += 2 * stride
            for pair in Count - 1
            {
                even[pair] = even[pair + 1]
                odd[pair]  = odd[pair + 1]
            }
        }

        column += 16
    }
}

// Copies a window of the reference whose position may leave the plane on any side.
private func buildWindow!{T}(window: [*] T, reference: *const ReferencePlane, column, row: s32, width, height: u32)
{
    let samples = cast([*] const T, unwrap reference.samples)
    let before  = cast(u32, clamp(-column, 0, cast(s32, width)))
    let inside  = cast(u32, clamp(reference.lastColumn + 1 - column, 0, cast(s32, width)))
    for index in height
    {
        let source = samples + cast(u64, clamp(row + cast(s32, index), 0, reference.lastRow)) * reference.stride
        let output = window + index * WindowStride
        fillSamples!{T}(output, source[0], min(before, inside))
        if inside > before
        {
            Memory.copy(output + before, source + (column + cast(s32, before)), (inside - before) * #sizeof(T))
        }

        fillSamples!{T}(output + inside, source[reference.lastColumn], width - inside)
    }
}

// Copies a block, or raises it to the precision of the parts.
private func copyBlock!{T, D, Final: bool}(destination: [*] D, stride: u32, source: [*] const T, sourceStride, width, height: u32, bias: s16, bitDepth: u32)
{
    let shift = 7 - firstRound(bitDepth)
    for row in height
    {
        let input  = source + cast(u64, row) * sourceStride
        let output = destination + cast(u64, row) * stride
        var column = 0_u32
        while column < width
        {
            var lanes: Simd.S16x16
            #static if T == u8
            {
                lanes = cast #bit(Simd.S16x16, Simd.widen(Simd.load(input + column)))
            }
            else
            {
                lanes = cast #bit(Simd.S16x16, Simd.loadWide(input + column))
            }

            #static if not Final
            {
                lanes = (lanes << shift) - Simd.splatWide(bias)
            }

            storeLanes!{D}(output + column, lanes, min(width, 16_u32))
            column += 16
        }
    }
}

// Resamples a block whose samples are not one sample of the reference apart.
private func resample!{T, D}(destination: [*] D, stride: u32, source: [*] const T, sourceStride: u32, position: ReferencePosition, width, height: u32, horizontal, vertical: Interpolation, rounding: Rounding, bitDepth: u32, scratch: *InterScratch)
{
    let first = firstRound(bitDepth)
    let last  = cast(u32, ((position.y & 1023) + cast(s32, height - 1) * position.stepY) >> 10) + 8
    for row in last
    {
        let input  = source + cast(u64, row) * sourceStride
        let output = scratch.rows.buffer + row * MaxBlock
        var at     = position.x & 1023
        for column in width
        {
            let start = input + cast(u32, at >> 10)
            var samples: Simd.S16x8
            #static if T == u8
            {
                samples = cast #bit(Simd.S16x8, Simd.widenLow(cast #bit(Simd.U8x16, Simd.splat(cast([*] const u64, start)[0]))))
            }
            else
            {
                samples = cast #bit(Simd.S16x8, Simd.load(start))
            }

            let sum = Simd.sum(Simd.mulAddPairs(samples, Simd.load(subpixelKernel(horizontal, width, at))))
            output[column] = cast(s16, roundShift(sum, first))
            at += position.stepX
        }
    }

    let maximum = maximumSample!{T}(bitDepth)
    var at      = position.y & 1023
    for row in height
    {
        let taps   = tapPairs(subpixelKernel(vertical, height, at))
        let input  = scratch.rows.buffer + (cast(u32, at >> 10) + taps.first) * MaxBlock
        var column = 0_u32
        while column < width
        {
            var low, high: Simd.S32x8
            for pair in taps.count
            {
                let upper = cast #bit(Simd.U16x16, Simd.loadWide(input + 2 * pair * MaxBlock + column))
                let lower = cast #bit(Simd.U16x16, Simd.loadWide(input + (2 * pair + 1) * MaxBlock + column))
                low  += Simd.mulAddPairs(cast #bit(Simd.S16x16, Simd.interleaveLow(upper, lower)), taps.words[pair])
                high += Simd.mulAddPairs(cast #bit(Simd.S16x16, Simd.interleaveHigh(upper, lower)), taps.words[pair])
            }

            storeLanes!{D}(destination + cast(u64, row) * stride + column, limitLanes!{D}(roundLanes(low, high, rounding), maximum), min(width, 16_u32))
            column += 16
        }

        at += position.stepY
    }
}

private func interpolate!{T, Compound: bool, D}(destination: [*] D, stride: u32, reference: *const ReferencePlane, position: ReferencePosition, width, height: u32, horizontal, vertical: Interpolation, bitDepth: u32, scratch: *InterScratch)
{
    let scaled  = position.stepX != 1024 or position.stepY != 1024
    let maximum = maximumSample!{T}(bitDepth)
    let first   = firstRound(bitDepth)
    let bias    = Compound ? compoundBias!{T}() : 0_s32
    let shift   = Compound ? 7_u32 : 14 - first
    let final   = Rounding{(1_s32 << (shift - 1)) - (bias << shift), shift}

    // The filters read from three samples before the block, sixteen at a time.
    var columns = max(width, 16_u32) + 9
    var rows    = height + 8
    if scaled
    {
        columns = cast(u32, ((position.x & 1023) + cast(s32, width - 1) * position.stepX) >> 10) + 8
        rows    = cast(u32, ((position.y & 1023) + cast(s32, height - 1) * position.stepY) >> 10) + 8
    }

    let column       = (position.x >> 10) - 3
    let row          = (position.y >> 10) - 3
    var source       = cast([*] const T, scratch.window.buffer)
    var sourceStride = WindowStride
    if column >= 0 and
       row >= 0 and
       column + cast(s32, columns) <= reference.lastColumn + 1 and
       row + cast(s32, rows) <= reference.lastRow + 1
    {
        sourceStride = reference.stride
        source       = cast([*] const T, unwrap reference.samples) + cast(u64, row) * sourceStride + cast(u32, column)
    }
    else
    {
        buildWindow!{T}(cast([*] T, scratch.window.buffer), reference, column, row, columns, rows)
    }

    if scaled
    {
        resample!{T, D}(destination, stride, source, sourceStride, position, width, height, horizontal, vertical, final, bitDepth, scratch)
        return
    }

    let along = (position.x >> 6) & 15
    let down  = (position.y >> 6) & 15
    if not along and not down
    {
        copyBlock!{T, D, not Compound}(destination, stride, source + 3 * sourceStride + 3, sourceStride, width, height, cast(s16, bias), bitDepth)
        return
    }

    let across = tapPairs(subpixelKernel(horizontal, width, position.x))
    if not down
    {
        let start = source + 3 * sourceStride
        if across.count == 3
        {
            filterRows!{T, D, not Compound, 3}(destination, stride, start, sourceStride, width, height, ref across, cast(s16, bias), bitDepth)
        }
        else
        {
            filterRows!{T, D, not Compound, 4}(destination, stride, start, sourceStride, width, height, ref across, cast(s16, bias), bitDepth)
        }

        return
    }

    let taps  = tapPairs(subpixelKernel(vertical, height, position.y))
    let start = source + taps.first * sourceStride
    if not along
    {
        #static if T == u8
        {
            if taps.count == 3
            {
                filterColumnBytes!{D, not Compound, 3}(destination, stride, start + 3, sourceStride, width, height, ref taps)
            }
            else
            {
                filterColumnBytes!{D, not Compound, 4}(destination, stride, start + 3, sourceStride, width, height, ref taps)
            }
        }
        else
        {
            // The horizontal pass would only scale the samples.
            let drop     = Compound ? first : 7_u32
            let rounding = Rounding{(1_s32 << (drop - 1)) - (bias << drop), drop}
            let samples  = cast([*] const s16, start + 3)
            if taps.count == 3
            {
                filterColumnWords!{D, 3}(destination, stride, samples, sourceStride, width, height, ref taps, rounding, maximum)
            }
            else
            {
                filterColumnWords!{D, 4}(destination, stride, samples, sourceStride, width, height, ref taps, rounding, maximum)
            }
        }

        return
    }

    let passed = height + 2 * taps.count - 1
    if across.count == 3
    {
        filterRows!{T, s16, false, 3}(scratch.rows.buffer, MaxBlock, start, sourceStride, width, passed, ref across, 0, bitDepth)
    }
    else
    {
        filterRows!{T, s16, false, 4}(scratch.rows.buffer, MaxBlock, start, sourceStride, width, passed, ref across, 0, bitDepth)
    }

    if taps.count == 3
    {
        filterColumnWords!{D, 3}(destination, stride, scratch.rows.buffer, MaxBlock, width, height, ref taps, final, maximum)
    }
    else
    {
        filterColumnWords!{D, 4}(destination, stride, scratch.rows.buffer, MaxBlock, width, height, ref taps, final, maximum)
    }
}

// Predicts a block of 2 to 128 samples a side from one reference.
//
// For an intra block copy, `reference` is the plane being decoded, extended to its whole coding units,
// and both filters are `Bilinear`.
func predictBlock!{T}(destination: [*] T, stride: u32, reference: *const ReferencePlane, position: ReferencePosition, width, height: u32, horizontal, vertical: Interpolation, bitDepth: u32, scratch: *InterScratch)
{
    interpolate!{T, false, T}(destination, stride, reference, position, width, height, horizontal, vertical, bitDepth, scratch)
}

// Predicts one part of a compound block, `width` values a row, for the functions that blend two of them.
func predictPart!{T}(part: [*] s16, reference: *const ReferencePlane, position: ReferencePosition, width, height: u32, horizontal, vertical: Interpolation, bitDepth: u32, scratch: *InterScratch)
{
    interpolate!{T, true, s16}(part, width, reference, position, width, height, horizontal, vertical, bitDepth, scratch)
}

// Weighs the eight words that start at each of eight places, `step` apart, by the kernels of positions
// `change` apart.
#[Swag.Inline]
private func warpEight(source: [*] const s16, step: u32, position, change: s32)->Simd.S32x8
{
    #[Swag.Inline]
    func sumPlace(source: [*] const s16, step: u32, position, change: s32, place: u32)->Simd.S32x8
    {
        let kernels = cast([*] const s8, WarpKernels.buffer) + 64 * 8
        let at      = position + cast(s32, place) * change + 512
        let near    = cast([*] const u64, kernels + (at >> 10) * 8)[0]
        let far     = cast([*] const u64, kernels + ((at + 4 * change) >> 10) * 8)[0]
        let taps: Simd.U64x2 = [near, far]
        return Simd.mulAddPairs(Simd.join(Simd.load(source + place * step), Simd.load(source + (place + 4) * step)), Simd.widen(cast #bit(Simd.S8x16, taps)))
    }

    #[Swag.Inline]
    func addTurned(first, second: Simd.S32x8)->Simd.S32x8
    {
        let one = cast #bit(Simd.U32x8, first)
        let two = cast #bit(Simd.U32x8, second)
        return cast #bit(Simd.S32x8, Simd.interleaveLow(one, two)) + cast #bit(Simd.S32x8, Simd.interleaveHigh(one, two))
    }

    let even = cast #bit(Simd.U64x4, addTurned(sumPlace(source, step, position, change, 0), sumPlace(source, step, position, change, 1)))
    let odd  = cast #bit(Simd.U64x4, addTurned(sumPlace(source, step, position, change, 2), sumPlace(source, step, position, change, 3)))
    return cast #bit(Simd.S32x8, Simd.interleaveLow(even, odd)) + cast #bit(Simd.S32x8, Simd.interleaveHigh(even, odd))
}

private func warp!{T, Compound: bool, D}(destination: [*] D, stride: u32, reference: *const ReferencePlane, model: *const WarpModel, column, row, width, height, subsamplingX, subsamplingY, bitDepth: u32)
{
    let maximum = maximumSample!{T}(bitDepth)
    let first   = firstRound(bitDepth)
    let second  = Compound ? 7_u32 : 14 - first
    let bias    = Compound ? compoundBias!{T}() : 0_s32
    let half    = 1_s32 << (first - 1)
    let addend  = (1_s32 << (second - 1)) - (bias << second)
    let samples = cast([*] const T, unwrap reference.samples)
    for blockRow in height / 8
    {
        for blockColumn in width / 8
        {
            // The model moves the center of each block of eight samples a side, in luma samples.
            let sourceX = cast(s64, (column + blockColumn * 8 + 4) << subsamplingX)
            let sourceY = cast(s64, (row + blockRow * 8 + 4) << subsamplingY)
            let targetX = (model.values[2] * sourceX + model.values[3] * sourceY + model.values[0]) >> cast(u8, subsamplingX)
            let targetY = (model.values[4] * sourceX + model.values[5] * sourceY + model.values[1]) >> cast(u8, subsamplingY)
            let left    = cast(s32, targetX >> 16) - 7
            let top     = cast(s32, targetY >> 16) - 7
            let startX  = cast(s32, targetX & 0xFFFF) - 4 * model.alpha - 7 * model.beta
            let startY  = cast(s32, targetY & 0xFFFF) - 4 * model.gamma - 4 * model.delta
            let inside  = left >= 0 and left + 15 <= reference.lastColumn

            // The rows turn into columns of sixteen words, so that both passes weigh words in a row.
            var rows: [16] Simd.U16x8
            for y in 15_s32
            {
                let line = samples + cast(u64, clamp(top + y, 0, reference.lastRow)) * reference.stride
                var words: [16] s16
                if inside
                {
                    Simd.store(words.buffer, loadLanes!{T}(line + left, 16))
                }
                else
                {
                    for index in 16_s32
                    {
                        words[index] = cast(s16, line[clamp(left + index, 0, reference.lastColumn)])
                    }
                }

                let sums = warpEight(words.buffer, 1, startX + y * model.beta, model.alpha)
                rows[y] = cast #bit(Simd.U16x8, Simd.packSigned((sums + half) >> first))
            }

            Simd.transpose8x8(cast(*[8] Simd.U16x8, rows.buffer))
            Simd.transpose8x8(cast(*[8] Simd.U16x8, rows.buffer + 8))
            var columns: [16] Simd.U16x8
            for index in 8_u32
            {
                columns[2 * index]     = rows[index]
                columns[2 * index + 1] = rows[8 + index]
            }

            for y in 8_u32
            {
                let sums   = warpEight(cast([*] const s16, columns.buffer) + y, 16, startY + cast(s32, y) * model.delta, model.gamma)
                let values = Simd.packSigned((sums + addend) >> second)
                let output = destination + cast(u64, blockRow * 8 + y) * stride + blockColumn * 8
                storeLanes!{D}(output, limitLanes!{D}(Simd.join(values, values), maximum), 8)
            }
        }
    }
}

// Predicts a block of 8 to 128 samples a side through a warp model, which must be `valid`.
//
// `column` and `row` place the block in the plane.
func warpBlock!{T}(destination: [*] T, stride: u32, reference: *const ReferencePlane, model: *const WarpModel, column, row, width, height, subsamplingX, subsamplingY, bitDepth: u32)
{
    warp!{T, false, T}(destination, stride, reference, model, column, row, width, height, subsamplingX, subsamplingY, bitDepth)
}

// Predicts one part of a compound block through a warp model, like [[predictPart]].
func warpPart!{T}(part: [*] s16, reference: *const ReferencePlane, model: *const WarpModel, column, row, width, height, subsamplingX, subsamplingY, bitDepth: u32)
{
    warp!{T, true, s16}(part, width, reference, model, column, row, width, height, subsamplingX, subsamplingY, bitDepth)
}
