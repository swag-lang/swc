//! Format: VP9 inter prediction.
//! Role: Interpolates blocks out of the reference frames, at their own scale or resampled.
//
#global namespace Vp9
#global internal

using Core, Core.Math

// Eight taps for each sixteenth of a sample, by filter in the order of [[Interpolation]].
private const Kernels: [4, 16, 8] s16 = [
    [
        [0, 0, 0, 128, 0, 0, 0, 0], [0, 1, -5, 126, 8, -3, 1, 0],
        [-1, 3, -10, 122, 18, -6, 2, 0], [-1, 4, -13, 118, 27, -9, 3, -1],
        [-1, 4, -16, 112, 37, -11, 4, -1], [-1, 5, -18, 105, 48, -14, 4, -1],
        [-1, 5, -19, 97, 58, -16, 5, -1], [-1, 6, -19, 88, 68, -18, 5, -1],
        [-1, 6, -19, 78, 78, -19, 6, -1], [-1, 5, -18, 68, 88, -19, 6, -1],
        [-1, 5, -16, 58, 97, -19, 5, -1], [-1, 4, -14, 48, 105, -18, 5, -1],
        [-1, 4, -11, 37, 112, -16, 4, -1], [-1, 3, -9, 27, 118, -13, 4, -1],
        [0, 2, -6, 18, 122, -10, 3, -1], [0, 1, -3, 8, 126, -5, 1, 0]],
    [
        [0, 0, 0, 128, 0, 0, 0, 0], [-3, -1, 32, 64, 38, 1, -3, 0],
        [-2, -2, 29, 63, 41, 2, -3, 0], [-2, -2, 26, 63, 43, 4, -4, 0],
        [-2, -3, 24, 62, 46, 5, -4, 0], [-2, -3, 21, 60, 49, 7, -4, 0],
        [-1, -4, 18, 59, 51, 9, -4, 0], [-1, -4, 16, 57, 53, 12, -4, -1],
        [-1, -4, 14, 55, 55, 14, -4, -1], [-1, -4, 12, 53, 57, 16, -4, -1],
        [0, -4, 9, 51, 59, 18, -4, -1], [0, -4, 7, 49, 60, 21, -3, -2],
        [0, -4, 5, 46, 62, 24, -3, -2], [0, -4, 4, 43, 63, 26, -2, -2],
        [0, -3, 2, 41, 63, 29, -2, -2], [0, -3, 1, 38, 64, 32, -1, -3]],
    [
        [0, 0, 0, 128, 0, 0, 0, 0], [-1, 3, -7, 127, 8, -3, 1, 0],
        [-2, 5, -13, 125, 17, -6, 3, -1], [-3, 7, -17, 121, 27, -10, 5, -2],
        [-4, 9, -20, 115, 37, -13, 6, -2], [-4, 10, -23, 108, 48, -16, 8, -3],
        [-4, 10, -24, 100, 59, -19, 9, -3], [-4, 11, -24, 90, 70, -21, 10, -4],
        [-4, 11, -23, 80, 80, -23, 11, -4], [-4, 10, -21, 70, 90, -24, 11, -4],
        [-3, 9, -19, 59, 100, -24, 10, -4], [-3, 8, -16, 48, 108, -23, 10, -4],
        [-2, 6, -13, 37, 115, -20, 9, -4], [-2, 5, -10, 27, 121, -17, 7, -3],
        [-1, 3, -6, 17, 125, -13, 5, -2], [0, 1, -3, 8, 127, -7, 3, -1]],
    [
        [0, 0, 0, 128, 0, 0, 0, 0], [0, 0, 0, 120, 8, 0, 0, 0],
        [0, 0, 0, 112, 16, 0, 0, 0], [0, 0, 0, 104, 24, 0, 0, 0],
        [0, 0, 0, 96, 32, 0, 0, 0], [0, 0, 0, 88, 40, 0, 0, 0],
        [0, 0, 0, 80, 48, 0, 0, 0], [0, 0, 0, 72, 56, 0, 0, 0],
        [0, 0, 0, 64, 64, 0, 0, 0], [0, 0, 0, 56, 72, 0, 0, 0],
        [0, 0, 0, 48, 80, 0, 0, 0], [0, 0, 0, 40, 88, 0, 0, 0],
        [0, 0, 0, 32, 96, 0, 0, 0], [0, 0, 0, 24, 104, 0, 0, 0],
        [0, 0, 0, 16, 112, 0, 0, 0], [0, 0, 0, 8, 120, 0, 0, 0]]]

// One plane of a reference frame. Samples outside the frame repeat its nearest edge sample.
struct ReferencePlane
{
    samples:  maybe [*] const u8     // Native samples, whose strides count samples.
    stride:   u32
    width:    s32
    height:   s32
    bitDepth: u32
}

// The longest side of a prediction and of the samples it reads around itself.
private const MaxBlock  = 64_u32
private const MaxWindow = MaxBlock + 7

// The buffers hold words for deep samples and bytes otherwise.
struct PredictionScratch
{
    window:  [MaxWindow * 80] u16     // A reference block completed with repeated edge samples.
    columns: [MaxBlock * (2 * MaxBlock + 8)] u16     // Horizontal results the vertical filter reads.
}

private const WindowStride = 80_u32

// The four pairs of taps, each repeated over a vector.
private struct TapPairs
{
    first:  Simd.S8x16
    second: Simd.S8x16
    third:  Simd.S8x16
    fourth: Simd.S8x16
}

private func tapPairs(kernel: [*] const s16)->TapPairs
{
    #[Swag.Inline]
    func pair(low, high: s16)->Simd.S8x16
    {
        return cast #bit(Simd.S8x16, Simd.splat(cast(u16, (cast #wrap(u32, low) & 0xFF) | ((cast #wrap(u32, high) & 0xFF) << 8))))
    }

    return {pair(kernel[0], kernel[1]), pair(kernel[2], kernel[3]), pair(kernel[4], kernel[5]), pair(kernel[6], kernel[7])}
}

// Rounds the sum of the four products to samples.
//
// The complete sum spans from -13515 to 46155, more than a signed lane holds. Biased by 16384 it fits
// an unsigned one, whatever the order of the wrapping additions.
#[Swag.Inline]
private func roundSamples(first, second, third, fourth: Simd.S16x8)->Simd.S16x8
{
    const Bias: u16 = 16384 + 64
    let sum = cast #bit(Simd.U16x8, first) + cast #bit(Simd.U16x8, second) + cast #bit(Simd.U16x8, third) + cast #bit(Simd.U16x8, fourth)
    return cast #bit(Simd.S16x8, (sum + Simd.splat(Bias)) >> 7) - 128
}

// Filters eight samples from the sixteen that start three before the first.
#[Swag.Inline]
private func filterEight(source: Simd.U8x16, taps: *const TapPairs)->Simd.S16x8
{
    const First:  Simd.U8x16 = [0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6, 7, 7, 8]
    const Second: Simd.U8x16 = [2, 3, 3, 4, 4, 5, 5, 6, 6, 7, 7, 8, 8, 9, 9, 10]
    const Third:  Simd.U8x16 = [4, 5, 5, 6, 6, 7, 7, 8, 8, 9, 9, 10, 10, 11, 11, 12]
    const Fourth: Simd.U8x16 = [6, 7, 7, 8, 8, 9, 9, 10, 10, 11, 11, 12, 12, 13, 13, 14]
    return roundSamples(Simd.mulAddPairs(Simd.shuffle(source, First), taps.first),
                        Simd.mulAddPairs(Simd.shuffle(source, Second), taps.second),
                        Simd.mulAddPairs(Simd.shuffle(source, Third), taps.third),
                        Simd.mulAddPairs(Simd.shuffle(source, Fourth), taps.fourth))
}

#[Swag.Inline]
private func storeSamples!{Count: u32, Average: bool}(destination: [*] u8, samples: Simd.U8x16)
{
    #static if Count == 16
    {
        Simd.store(destination, Average ? Simd.average(Simd.load(destination), samples) : samples)
    }
    else if Count == 8
    {
        let before = cast #bit(Simd.U8x16, Simd.splat(cast([*] const u64, destination)[0]))
        Simd.storeLow8(destination, Average ? Simd.average(before, samples) : samples)
    }
    else
    {
        let before = cast #bit(Simd.U8x16, Simd.splat(cast([*] const u32, destination)[0]))
        Simd.storeLow4(destination, Average ? Simd.average(before, samples) : samples)
    }
}

private func copyBlock!{Average: bool}(destination: [*] u8, stride: u32, source: [*] const u8, sourceStride, width, height: u32)
{
    for row in height
    {
        let output = destination + cast(u64, row) * stride
        let input  = source + cast(u64, row) * sourceStride
        if width >= 16
        {
            for group in width / 16
            {
                storeSamples!{16, Average}(output + group * 16, Simd.load(input + group * 16))
            }
        }
        else if width == 8
        {
            storeSamples!{8, Average}(output, cast #bit(Simd.U8x16, Simd.splat(cast([*] const u64, input)[0])))
        }
        else
        {
            storeSamples!{4, Average}(output, cast #bit(Simd.U8x16, Simd.splat(cast([*] const u32, input)[0])))
        }
    }
}

private func filterRows!{Average: bool}(destination: [*] u8, stride: u32, source: [*] const u8, sourceStride, width, height: u32, kernel: [*] const s16)
{
    let taps = tapPairs(kernel)
    for row in height
    {
        let output = destination + cast(u64, row) * stride
        let input  = source + cast(u64, row) * sourceStride - 3
        if width >= 16
        {
            for group in width / 16
            {
                let start = input + group * 16
                let low   = filterEight(Simd.load(start), ref taps)
                let high  = filterEight(Simd.load(start + 8), ref taps)
                storeSamples!{16, Average}(output + group * 16, Simd.packUnsigned(low, high))
            }

            continue
        }

        let samples = filterEight(Simd.load(input), ref taps)
        let packed  = Simd.packUnsigned(samples, samples)
        if width == 8
        {
            storeSamples!{8, Average}(output, packed)
        }
        else
        {
            storeSamples!{4, Average}(output, packed)
        }
    }
}

private func filterColumns!{Average: bool}(destination: [*] u8, stride: u32, source: [*] const u8, sourceStride, width, height: u32, kernel: [*] const s16)
{
    let taps = tapPairs(kernel)
    if width >= 16
    {
        for group in width / 16
        {
            // Consecutive rows share seven of their eight inputs, so the rows slide through the loop.
            var line = source + group * 16 - 3 * cast(s64, sourceStride)
            var rows: [8] Simd.U8x16
            for index in 7_u32
            {
                rows[index] = Simd.load(line)
                line        += sourceStride
            }

            var output = destination + group * 16
            for _ in height
            {
                rows[7] = Simd.load(line)
                line    += sourceStride
                let low = roundSamples(Simd.mulAddPairs(Simd.interleaveLow(rows[0], rows[1]), taps.first),
                                       Simd.mulAddPairs(Simd.interleaveLow(rows[2], rows[3]), taps.second),
                                       Simd.mulAddPairs(Simd.interleaveLow(rows[4], rows[5]), taps.third),
                                       Simd.mulAddPairs(Simd.interleaveLow(rows[6], rows[7]), taps.fourth))
                let high = roundSamples(Simd.mulAddPairs(Simd.interleaveHigh(rows[0], rows[1]), taps.first),
                                        Simd.mulAddPairs(Simd.interleaveHigh(rows[2], rows[3]), taps.second),
                                        Simd.mulAddPairs(Simd.interleaveHigh(rows[4], rows[5]), taps.third),
                                        Simd.mulAddPairs(Simd.interleaveHigh(rows[6], rows[7]), taps.fourth))
                storeSamples!{16, Average}(output, Simd.packUnsigned(low, high))
                output += stride
                for index in 7_u32
                {
                    rows[index] = rows[index + 1]
                }
            }
        }

        return
    }

    #[Swag.Inline]
    func loadRow(line: [*] const u8, width: u32)->Simd.U8x16
    {
        // A narrow row reads no further than its own samples: the block may end its plane.
        return width == 8 ? cast #bit(Simd.U8x16, Simd.splat(cast([*] const u64, line)[0])) :
               cast #bit(Simd.U8x16, Simd.splat(cast([*] const u32, line)[0]))
    }

    var line = source - 3 * cast(s64, sourceStride)
    var rows: [8] Simd.U8x16
    for index in 7_u32
    {
        rows[index] = loadRow(line, width)
        line        += sourceStride
    }

    var output = destination
    for _ in height
    {
        rows[7] = loadRow(line, width)
        line    += sourceStride
        let samples = roundSamples(Simd.mulAddPairs(Simd.interleaveLow(rows[0], rows[1]), taps.first),
                                   Simd.mulAddPairs(Simd.interleaveLow(rows[2], rows[3]), taps.second),
                                   Simd.mulAddPairs(Simd.interleaveLow(rows[4], rows[5]), taps.third),
                                   Simd.mulAddPairs(Simd.interleaveLow(rows[6], rows[7]), taps.fourth))
        let packed = Simd.packUnsigned(samples, samples)
        if width == 8
        {
            storeSamples!{8, Average}(output, packed)
        }
        else
        {
            storeSamples!{4, Average}(output, packed)
        }

        output += stride
        for index in 7_u32
        {
            rows[index] = rows[index + 1]
        }
    }
}

// Copies a block of words.
private func copyDeepBlock!{Average: bool}(destination: [*] u16, stride: u32, source: [*] const u16, sourceStride, width, height: u32)
{
    for row in height
    {
        let output = destination + cast(u64, row) * stride
        let input  = source + cast(u64, row) * sourceStride
        if width == 4
        {
            storeDeepSamples!{4, Average}(output, cast #bit(Simd.U16x8, Simd.splat(cast([*] const u64, input)[0])))
            continue
        }

        for group in width / 8
        {
            storeDeepSamples!{8, Average}(output + group * 8, Simd.load(input + group * 8))
        }
    }
}

#[Swag.Inline]
private func storeDeepSamples!{Count: u32, Average: bool}(destination: [*] u16, samples: Simd.U16x8)
{
    #static if Count == 8
    {
        Simd.store(destination, Average ? Simd.average(Simd.load(destination), samples) : samples)
    }
    else
    {
        let before = cast #bit(Simd.U16x8, Simd.splat(cast([*] const u64, destination)[0]))
        Simd.storeLow8(cast([*] u8, destination), cast #bit(Simd.U8x16, Average ? Simd.average(before, samples) : samples))
    }
}

// Filters a block of words. `source` addresses the first weighted sample and `step` leads to the next one,
// along the row or down the column.
private func filterDeepBlock!{Average: bool}(destination: [*] u16, stride: u32, source: [*] const u16, sourceStride, step, width, height: u32, kernel: [*] const s16, bitDepth: u32)
{
    let maximum = Simd.splat(cast(s16, maximumSample!{u16}(bitDepth)))
    var taps: [4] Simd.S16x8
    for ref pair, index in taps
    {
        deref pair = cast #bit(Simd.S16x8,
                               Simd.interleaveLow(cast #bit(Simd.U16x8, Simd.splat(kernel[2 * index])),
                                                  cast #bit(Simd.U16x8, Simd.splat(kernel[2 * index + 1]))))
    }

    for row in height
    {
        let output = destination + cast(u64, row) * stride
        let input  = source + cast(u64, row) * sourceStride

        // A block of four computes eight samples and keeps the first half.
        for group in (width + 7) / 8
        {
            var low  = Simd.splat(64_s32)
            var high = low
            for pair in 4_u32
            {
                let start  = input + group * 8 + cast(u64, 2 * pair) * step
                let first  = Simd.load(start)
                let second = Simd.load(start + step)
                low  += Simd.mulAddPairs(cast #bit(Simd.S16x8, Simd.interleaveLow(first, second)), taps[pair])
                high += Simd.mulAddPairs(cast #bit(Simd.S16x8, Simd.interleaveHigh(first, second)), taps[pair])
            }

            let samples = max(min(Simd.packSigned(low >> 7, high >> 7), maximum), Simd.splat(0_s16))
            if width == 4
            {
                storeDeepSamples!{4, Average}(output, cast #bit(Simd.U16x8, samples))
            }
            else
            {
                storeDeepSamples!{8, Average}(output + group * 8, cast #bit(Simd.U16x8, samples))
            }
        }
    }
}

#[Swag.Inline]
private func copySamples!{T, Average: bool}(destination: [*] T, stride: u32, source: [*] const T, sourceStride, width, height: u32)
{
    #static if T == u8
    {
        copyBlock!{Average}(destination, stride, source, sourceStride, width, height)
    }
    else
    {
        copyDeepBlock!{Average}(destination, stride, source, sourceStride, width, height)
    }
}

#[Swag.Inline]
private func filterAlongRows!{T, Average: bool}(destination: [*] T, stride: u32, source: [*] const T, sourceStride, width, height: u32, kernel: [*] const s16, bitDepth: u32)
{
    #static if T == u8
    {
        filterRows!{Average}(destination, stride, source, sourceStride, width, height, kernel)
    }
    else
    {
        filterDeepBlock!{Average}(destination, stride, source - 3, sourceStride, 1, width, height, kernel, bitDepth)
    }
}

#[Swag.Inline]
private func filterAlongColumns!{T, Average: bool}(destination: [*] T, stride: u32, source: [*] const T, sourceStride, width, height: u32, kernel: [*] const s16, bitDepth: u32)
{
    #static if T == u8
    {
        filterColumns!{Average}(destination, stride, source, sourceStride, width, height, kernel)
    }
    else
    {
        filterDeepBlock!{Average}(destination, stride, source - 3 * cast(s64, sourceStride), sourceStride, sourceStride, width, height, kernel, bitDepth)
    }
}

// Copies a window of the reference whose position may leave the frame on any side.
private func buildWindow!{T}(window: [*] T, reference: *const ReferencePlane, column, row: s32, width, height: u32)
{
    let last = reference.width - 1
    for index in height
    {
        let y      = clamp(row + cast(s32, index), 0, reference.height - 1)
        let source = cast([*] const T, unwrap reference.samples) + cast(u64, y) * reference.stride
        let output = window + index * WindowStride
        let before = cast(u32, clamp(-column, 0, cast(s32, width)))
        let inside = cast(u32, clamp(last + 1 - column, 0, cast(s32, width)))
        if before
        {
            fillSamples!{T}(output, source[0], before)
        }

        if inside > before
        {
            Memory.copy(output + before, source + (column + cast(s32, before)), (inside - before) * #sizeof(T))
        }

        if inside < width
        {
            // A window wholly left of the frame never gets here: all its samples are inside.
            fillSamples!{T}(output + max(inside, before), source[last], width - max(inside, before))
        }
    }
}

// Predicts a block from a reference of its own size. The position is in sixteenths of a sample, and
// `Average` blends the result with the first prediction of a compound block.
func predictUnscaled!{T, Average: bool}(destination: [*] T, stride: u32, reference: *const ReferencePlane, x, y: s32, width, height: u32, filter: Interpolation, scratch: *PredictionScratch)
{
    let fractionX    = cast(u32, x & 15)
    let fractionY    = cast(u32, y & 15)
    let column       = x >> 4
    let row          = y >> 4
    let bitDepth     = reference.bitDepth
    var source       = cast([*] const T, unwrap reference.samples)
    var sourceStride = reference.stride

    // The narrowest filters load the samples of an eight wide block.
    let reach = cast(s32, max(width, 8_u32))
    if column < 3 or
       row < 3 or
       column + reach + 4 > reference.width or
       row + cast(s32, height) + 4 > reference.height
    {
        let window = cast([*] T, scratch.window.buffer)
        buildWindow!{T}(window, reference, column - 3, row - 3, cast(u32, reach) + 7, height + 7)
        source       = window + 3 * WindowStride + 3
        sourceStride = WindowStride
    }
    else
    {
        source += cast(s64, row) * sourceStride + column
    }

    let kernels = cast([*] const s16, Kernels.buffer) + cast(u32, filter) * 128
    if not fractionX and not fractionY
    {
        copySamples!{T, Average}(destination, stride, source, sourceStride, width, height)
    }
    else if not fractionY
    {
        filterAlongRows!{T, Average}(destination, stride, source, sourceStride, width, height, kernels + fractionX * 8, bitDepth)
    }
    else if not fractionX
    {
        filterAlongColumns!{T, Average}(destination, stride, source, sourceStride, width, height, kernels + fractionY * 8, bitDepth)
    }
    else
    {
        let columns = cast([*] T, scratch.columns.buffer)
        filterAlongRows!{T, false}(columns, MaxBlock, source - 3 * cast(s64, sourceStride), sourceStride, width, height + 7, kernels + fractionX * 8, bitDepth)
        filterAlongColumns!{T, Average}(destination, stride, columns + 3 * MaxBlock, MaxBlock, width, height, kernels + fractionY * 8, bitDepth)
    }
}

// Predicts a block from a reference of another size. The position and the distance between two
// predicted samples are in sixteenths of a reference sample.
func predictScaled!{T, Average: bool}(destination: [*] T, stride: u32, reference: *const ReferencePlane, x, y: s64, stepX, stepY: s32, width, height: u32, filter: Interpolation, scratch: *PredictionScratch)
{
    let kernels = cast([*] const s16, Kernels.buffer) + cast(u32, filter) * 128

    #[Swag.Inline]
    func filterSample(samples: *const ([8] T), kernel: [*] const s16, maximum: s32)->T
    {
        var sum = 64_s32
        for index in 8_u32
        {
            sum += cast(s32, (deref samples)[index]) * kernel[index]
        }

        return cast(T, clamp(sum >> 7, 0, maximum))
    }

    let maximum = maximumSample!{T}(reference.bitDepth)

    // Steps never exceed two samples, which bounds the rows the vertical filter reads.
    let fractionY = cast(s32, y & 15)
    let rows      = cast(u32, (cast(s32, height - 1) * stepY + fractionY) >> 4) + 8
    let columns   = cast([*] T, scratch.columns.buffer)
    let lastX     = cast(s64, reference.width - 1)
    let lastY     = cast(s64, reference.height - 1)
    var taps: [8] T
    for row in rows
    {
        let line   = cast([*] const T, unwrap reference.samples) + cast(u64, clamp((y >> 4) - 3 + cast(s64, row), 0, lastY)) * reference.stride
        var at     = (x & 15)
        let origin = (x >> 4) - 3
        for column in width
        {
            let first = origin + (at >> 4)
            for index in 8_u32
            {
                taps[index] = line[cast(u64, clamp(first + cast(s64, index), 0, lastX))]
            }

            columns[row * MaxBlock + column] = filterSample(ref taps, kernels + cast(u32, at & 15) * 8, maximum)
            at += stepX
        }
    }

    for column in width
    {
        var at = fractionY
        for row in height
        {
            let first = columns + cast(u32, at >> 4) * MaxBlock + column
            for index in 8_u32
            {
                taps[index] = first[index * MaxBlock]
            }

            let sample = filterSample(ref taps, kernels + cast(u32, at & 15) * 8, maximum)
            let output = destination + cast(u64, row) * stride + column
            output[0] = Average ? cast(T, (cast(u32, output[0]) + sample + 1) >> 1) : sample
            at        += stepY
        }
    }
}
