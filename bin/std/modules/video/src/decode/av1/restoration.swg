//! Format: AV1 loop restoration.
//! Role: Applies the Wiener and self-guided filters to one stripe of a restoration unit.
//
#global namespace Av1
#global internal

using Core, Core.Math

// A unit spans up to one and a half times 256 samples, and a stripe 64 rows.
private const MaxUnitWidth = 384_u32
private const MaxStripe    = 64_u32

// The padded samples have three more on every side.
private const PaddedStride = MaxUnitWidth + 16

// One stripe of a restoration unit, in native samples addressed as bytes, all at the same column.
//
// The rows outside of the stripe come from before the directional enhancement, except past the first
// and the last row of the frame, which repeat. Those of a third row repeat the second one.
struct RestorationStripe
{
    samples:       maybe [*] const u8         // The first row, after the directional enhancement.
    stride:        u32     // Counts samples.
    above:         [2] maybe [*] const u8     // The row before the stripe, then the one before it.
    below:         [2] maybe [*] const u8     // The row after the stripe, then the next one.
    width:         u32
    height:        u32
    columnsBefore: u32     // Columns to read on the left, the first of which repeats. Those past 3 are ignored.
    columnsAfter:  u32     // The same on the right.
}

// The halves of both symmetric filters, from their outermost tap.
struct WienerFilter
{
    vertical:   [3] s8
    horizontal: [3] s8
}

struct RestorationScratch
{
    padded:  [PaddedStride * (MaxStripe + 6)] u16
    rows:    [MaxUnitWidth * (MaxStripe + 6)] s16
    scales:  [PaddedStride * (MaxStripe + 2)] s32
    offsets: [PaddedStride * (MaxStripe + 2)] s32
    smooth:  [2, MaxUnitWidth * MaxStripe] s32
}

// Copies a stripe with three samples on every side. Returns the first sample of the stripe.
private func padStripe!{T}(stripe: *const RestorationStripe, scratch: *RestorationScratch)->[*] const T
{
    let origin = cast([*] T, scratch.padded.buffer) + 3 * PaddedStride + 3
    let before = min(stripe.columnsBefore, 3_u32)
    let after  = min(stripe.columnsAfter, 3_u32)
    for index in stripe.height + 6
    {
        var source: [*] const T
        if index < 3
        {
            source = cast([*] const T, unwrap stripe.above[index < 2 ? 1 : 0])
        }
        else if index < stripe.height + 3
        {
            source = cast([*] const T, unwrap stripe.samples) + cast(u64, index - 3) * stripe.stride
        }
        else
        {
            source = cast([*] const T, unwrap stripe.below[index > stripe.height + 3 ? 1 : 0])
        }

        let line = origin + index * PaddedStride - 3 * PaddedStride
        Memory.copy(line - before, source - before, (before + stripe.width + after) * #sizeof(T))
        fillSamples!{T}(line - 3, (line - before)[0], 3 - before)
        fillSamples!{T}(line + stripe.width + after, line[stripe.width + after - 1], 3 - after)
    }

    return origin
}

// Restores a stripe with a separable filter. The planes do not overlap.
func restoreWiener!{T}(destination: [*] T, stride: u32, stripe: *const RestorationStripe, filter: WienerFilter, bitDepth: u32, scratch: *RestorationScratch)
{
    #[Swag.Inline]
    func complete(half: *const ([3] s8))->[7] s32
    {
        let a = cast(s32, (deref half)[0])
        let b = cast(s32, (deref half)[1])
        let c = cast(s32, (deref half)[2])
        return [a, b, c, 128 - 2 * (a + b + c), c, b, a]
    }

    let vertical   = complete(ref filter.vertical)
    let horizontal = complete(ref filter.horizontal)
    let first      = firstRound(bitDepth)
    let second     = 14 - first
    let lowest     = -(1_s32 << (bitDepth + 6 - first))
    let highest    = (1_s32 << (bitDepth + 8 - first)) - 1 + lowest
    let maximum    = maximumSample!{T}(bitDepth)
    let samples    = padStripe!{T}(stripe, scratch)
    for row in stripe.height + 6
    {
        let line   = samples + row * PaddedStride - 3 * PaddedStride - 3
        let output = scratch.rows.buffer + row * MaxUnitWidth
        for column in stripe.width
        {
            var sum = 0_s32
            for tap in 7_u32
            {
                sum += line[column + tap] * horizontal[tap]
            }

            output[column] = cast(s16, clamp(roundShift(sum, first), lowest, highest))
        }
    }

    for row in stripe.height
    {
        let input = scratch.rows.buffer + row * MaxUnitWidth
        let line  = destination + cast(u64, row) * stride
        for column in stripe.width
        {
            var sum = 0_s32
            for tap in 7_u32
            {
                sum += input[tap * MaxUnitWidth + column] * vertical[tap]
            }

            line[column] = cast(T, clamp(roundShift(sum, second), 0, maximum))
        }
    }
}

// The radius of the box then its noise level, for both passes of a self-guided filter by set.
private const GuidedSets: [16, 4] u8 = [
    [2, 12, 1, 4], [2, 15, 1, 6], [2, 18, 1, 8], [2, 21, 1, 9],
    [2, 24, 1, 10], [2, 29, 1, 11], [2, 36, 1, 12], [2, 45, 1, 13],
    [2, 56, 1, 14], [2, 68, 1, 15], [0, 0, 1, 5], [0, 0, 1, 8],
    [0, 0, 1, 11], [0, 0, 1, 14], [2, 30, 0, 0], [2, 75, 0, 0]]

// Smooths a padded stripe by the mean of boxes, where their variance is low. The wide box only serves
// every other row.
private func smoothGuided!{T, Wide: bool}(output: [*] s32, samples: [*] const T, width, height, noise, bitDepth: u32, scratch: *RestorationScratch)
{
    const Radius = Wide ? 2_s32 : 1_s32
    const Count  = Wide ? 25_u32 : 9_u32
    const Share  = (4096 + Count / 2) / Count
    let weight = Count * Count * noise
    let scale  = ((1_u32 << 20) + weight / 2) / weight
    let shift  = bitDepth - 8
    for row in 0_u32 until height + 2
    {
        if Wide and row & 1
        {
            continue
        }

        for column in width + 2
        {
            var squares = 0_u32
            var sum     = 0_u32
            for y in -Radius until Radius + 1
            {
                let line = samples + (cast(s64, row) - 1 + y) * PaddedStride + cast(s64, column) - 1
                for x in -Radius until Radius + 1
                {
                    let sample = cast(u32, (line + x)[0])
                    squares += sample * sample
                    sum     += sample
                }
            }

            let flat     = shift ? (sum + (1_u32 << (shift - 1))) >> shift : sum
            let energy   = (shift ? (squares + (1_u32 << (2 * shift - 1))) >> (2 * shift) : squares) * Count
            let variance = energy > flat * flat ? energy - flat * flat : 0_u32
            let level    = cast(u32, min((cast(u64, variance) * scale + (1_u64 << 19)) >> 20, 255_u64))
            let detail   = level == 255 ? 256_u32 : (level ? (level * 256 + level / 2) / (level + 1) : 1_u32)
            let at       = row * PaddedStride + column
            scratch.scales.buffer[at]  = cast(s32, detail)
            scratch.offsets.buffer[at] = cast(s32, ((256 - detail) * sum * Share + 2048) >> 12)
        }
    }

    for row in height
    {
        for column in width
        {
            let at      = row * PaddedStride + column + PaddedStride + 1
            let scales  = scratch.scales.buffer + at
            let offsets = scratch.offsets.buffer + at

            #[Swag.Inline]
            func line(values: [*] const s32, middle, side: s32)->s32 => values[0] * middle + ((values - 1)[0] + values[1]) * side

            var a, b: s32
            var bits = 9_u32
            #static if Wide
            {
                if row & 1
                {
                    a    = line(scales, 6, 5)
                    b    = line(offsets, 6, 5)
                    bits = 8
                }
                else
                {
                    a = line(scales - PaddedStride, 6, 5) + line(scales + PaddedStride, 6, 5)
                    b = line(offsets - PaddedStride, 6, 5) + line(offsets + PaddedStride, 6, 5)
                }
            }
            else
            {
                a = line(scales, 4, 4) + line(scales - PaddedStride, 4, 3) + line(scales + PaddedStride, 4, 3)
                b = line(offsets, 4, 4) + line(offsets - PaddedStride, 4, 3) + line(offsets + PaddedStride, 4, 3)
            }

            output[row * MaxUnitWidth + column] = roundShift(a * samples[row * PaddedStride + column] + b, bits)
        }
    }
}

// Restores a stripe with the self-guided filter `set`, from 0 to 15. The weights are those of the format
// for its two passes. The planes do not overlap.
func restoreGuided!{T}(destination: [*] T, stride: u32, stripe: *const RestorationStripe, set: u32, firstWeight, secondWeight: s32, bitDepth: u32, scratch: *RestorationScratch)
{
    let maximum    = maximumSample!{T}(bitDepth)
    let samples    = padStripe!{T}(stripe, scratch)
    let wide       = scratch.smooth.buffer
    let narrow     = scratch.smooth.buffer + MaxUnitWidth * MaxStripe
    let hasWide    = GuidedSets[set, 0] != 0
    let hasNarrow  = GuidedSets[set, 2] != 0
    let lastWeight = 128 - firstWeight - secondWeight
    if hasWide
    {
        smoothGuided!{T, true}(wide, samples, stripe.width, stripe.height, GuidedSets[set, 1], bitDepth, scratch)
    }

    if hasNarrow
    {
        smoothGuided!{T, false}(narrow, samples, stripe.width, stripe.height, GuidedSets[set, 3], bitDepth, scratch)
    }

    for row in stripe.height
    {
        let line = destination + cast(u64, row) * stride
        for column in stripe.width
        {
            let at     = row * MaxUnitWidth + column
            let sample = cast(s32, samples[row * PaddedStride + column]) << 4
            let sum    = secondWeight * sample + firstWeight * (hasWide ? wide[at] : sample) + lastWeight * (hasNarrow ? narrow[at] : sample)
            line[column] = cast(T, clamp((sum + 1024) >> 11, 0, maximum))
        }
    }
}
