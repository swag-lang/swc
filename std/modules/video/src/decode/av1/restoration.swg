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
    sums:    [PaddedStride + 16] s32
    squares: [PaddedStride + 16] s32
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
        fillSamples!{T}(Swag.makeSlice(line - 3, 3 - before), (line - before)[0])
        fillSamples!{T}(Swag.makeSlice(line + stripe.width + after, 3 - after), line[stripe.width + after - 1])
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
    let lowest     = Simd.splatWide(cast(s16, -(1_s32 << (bitDepth + 6 - first))))
    let highest    = Simd.splatWide(cast(s16, (3_s32 << (bitDepth + 6 - first)) - 1))
    let maximum    = maximumSample!{T}(bitDepth)
    let samples    = padStripe!{T}(stripe, scratch)

    // The filter is symmetric, and two samples fit a word.
    let outer = pairLanes(horizontal[0], horizontal[1])
    let inner = pairLanes(horizontal[2], horizontal[3])
    for row in stripe.height + 6
    {
        let line   = samples + row * PaddedStride - 3 * PaddedStride - 3
        let output = scratch.rows.buffer + row * MaxUnitWidth
        var column = 0_u32
        while column < stripe.width
        {
            #[Swag.Inline]
            func load(source: [*] const T)->Simd.S16x16 => loadLanes!{T}(source, 16)

            let input = line + column
            let sums  = mulPairs(load(input) + load(input + 6), load(input + 1) + load(input + 5), outer)
            let rest  = mulPairs(load(input + 2) + load(input + 4), load(input + 3), inner)
            let value = roundLanes(sums.low + rest.low, sums.high + rest.high, {1_s32 << (first - 1), first})
            Simd.store(output + column, max(min(value, highest), lowest))
            column += 16
        }
    }

    let rounding = Rounding{1_s32 << (second - 1), second}
    #static if T == u8
    {
        let far  = pairLanes(vertical[0], vertical[1])
        let near = pairLanes(vertical[2], vertical[3])
    }
    else
    {
        let far    = pairLanes(vertical[0], vertical[1])
        let near   = pairLanes(vertical[2], vertical[3])
        let after  = pairLanes(vertical[4], vertical[5])
        let beyond = pairLanes(vertical[6], 0)
    }

    for row in stripe.height
    {
        let line   = destination + cast(u64, row) * stride
        var column = 0_u32
        while column < stripe.width
        {
            #[Swag.Inline]
            func load(source: [*] const s16, row: u32)->Simd.S16x16 => Simd.loadWide(source + row * MaxUnitWidth)

            let input = scratch.rows.buffer + row * MaxUnitWidth + column
            var low, high: Simd.S32x8
            #static if T == u8
            {
                let sums = mulPairs(load(input, 0) + load(input, 6), load(input, 1) + load(input, 5), far)
                let rest = mulPairs(load(input, 2) + load(input, 4), load(input, 3), near)
                low  = sums.low + rest.low
                high = sums.high + rest.high
            }
            else
            {
                // Two rows of deep samples exceed a word.
                let one   = mulPairs(load(input, 0), load(input, 1), far)
                let two   = mulPairs(load(input, 2), load(input, 3), near)
                let three = mulPairs(load(input, 4), load(input, 5), after)
                let four  = mulPairs(load(input, 6), Simd.splatWide(0_s16), beyond)
                low  = one.low + two.low + three.low + four.low
                high = one.high + two.high + three.high + four.high
            }

            storeSome!{T}(line + column, limitLanes!{T}(roundLanes(low, high, rounding), maximum), stripe.width - column)
            column += 16
        }
    }
}

// The radius of the box then its noise level, for both passes of a self-guided filter by set.
private const GuidedSets: [16, 4] u8 = [
    [2, 12, 1, 4], [2, 15, 1, 6], [2, 18, 1, 8], [2, 21, 1, 9],
    [2, 24, 1, 10], [2, 29, 1, 11], [2, 36, 1, 12], [2, 45, 1, 13],
    [2, 56, 1, 14], [2, 68, 1, 15], [0, 0, 1, 5], [0, 0, 1, 8],
    [0, 0, 1, 11], [0, 0, 1, 14], [2, 30, 0, 0], [2, 75, 0, 0]]

// How much of a sample stays, out of 256, by the variance of its box over the noise.
private func buildGuidedShares()->[256] s32
{
    var result: [256] s32
    for level in 256_s32
    {
        result[level] = level == 255 ? 256 : (level ? (level * 256 + level / 2) / (level + 1) : 1)
    }

    return result
}

private const GuidedShares: [256] s32 = #run buildGuidedShares()

// Smooths a padded stripe by the mean of boxes, where their variance is low. The wide box only serves
// every other row.
private func smoothGuided!{T, Wide: bool}(output: [*] s32, samples: [*] const T, width, height, noise, bitDepth: u32, scratch: *RestorationScratch)
{
    const Radius = Wide ? 2_u32 : 1_u32
    const Side   = 2 * Radius + 1
    const Count  = Side * Side
    const Share  = (4096 + Count / 2) / Count
    let weight = Count * Count * noise
    let scale  = ((1_u32 << 20) + weight / 2) / weight
    let shift  = bitDepth - 8
    var row    = 0_u32
    while row < height + 2
    {
        // The sums of each column of the boxes of this row, then those of whole boxes.
        let top    = samples + (cast(s64, row) - 1 - cast(s64, Radius)) * PaddedStride - 1 - Radius
        var column = 0_u32
        while column < width + 2 + 2 * Radius
        {
            #[Swag.Inline]
            func load(source: [*] const T, row: u32)->Simd.S16x16 => loadLanes!{T}(source + row * PaddedStride, 16)

            #[Swag.Inline]
            func square(first, second: Simd.S16x16)->SumLanes
            {
                let one  = cast #bit(Simd.U16x16, first)
                let two  = cast #bit(Simd.U16x16, second)
                let low  = cast #bit(Simd.S16x16, Simd.interleaveLow(one, two))
                let high = cast #bit(Simd.S16x16, Simd.interleaveHigh(one, two))
                return {Simd.mulAddPairs(low, low), Simd.mulAddPairs(high, high)}
            }

            let zero  = load(top + column, 0)
            let one   = load(top + column, 1)
            let two   = load(top + column, 2)
            let first = square(zero, one)
            var total = zero + one + two
            var low, high: Simd.S32x8
            #static if Wide
            {
                let three  = load(top + column, 3)
                let four   = load(top + column, 4)
                let second = square(two, three)
                let third  = square(four, Simd.splatWide(0_s16))
                total += three + four
                low   = first.low + second.low + third.low
                high  = first.high + second.high + third.high
            }
            else
            {
                let second = square(two, Simd.splatWide(0_s16))
                low  = first.low + second.low
                high = first.high + second.high
            }

            // The halves of both sums hold lanes 0 to 3 with 8 to 11, then 4 to 7 with 12 to 15.
            let sums    = scratch.sums.buffer + column
            let squares = scratch.squares.buffer + column
            Simd.store(sums, Simd.widen(Simd.lowHalf(total)))
            Simd.store(sums + 8, Simd.widen(Simd.highHalf(total)))
            Simd.store(squares, Simd.join(Simd.lowHalf(low), Simd.lowHalf(high)))
            Simd.store(squares + 8, Simd.join(Simd.highHalf(low), Simd.highHalf(high)))
            column += 16
        }

        column = 0
        while column < width + 2
        {
            #[Swag.Inline]
            func add(values: [*] const s32)->Simd.U32x8
            {
                var sum = Simd.loadWide(values) + Simd.loadWide(values + 1) + Simd.loadWide(values + 2)
                #static if Wide
                {
                    sum += Simd.loadWide(values + 3) + Simd.loadWide(values + 4)
                }

                return cast #bit(Simd.U32x8, sum)
            }

            let sum  = add(scratch.sums.buffer + column)
            var flat = sum
            var mean = add(scratch.squares.buffer + column)
            if shift
            {
                flat = (flat + (1_u32 << (shift - 1))) >> shift
                mean = (mean + (1_u32 << (2 * shift - 1))) >> (2 * shift)
            }

            let energy   = mean * Count
            let square   = flat * flat
            let variance = max(energy, square) - square
            let level    = min((variance * scale + (1_u32 << 19)) >> 20, Simd.splatWide(255_u32))
            let share    = Simd.gather(GuidedShares.buffer, level)
            let rest     = cast #bit(Simd.U32x8, Simd.splatWide(256_s32) - share)
            let at       = row * PaddedStride + column
            Simd.store(scratch.scales.buffer + at, share)
            Simd.store(scratch.offsets.buffer + at, cast #bit(Simd.S32x8, (rest * sum * Share + 2048) >> 12))
            column += 8
        }

        row += Wide ? 2 : 1
    }

    for row in height
    {
        var column = 0_u32
        while column < width
        {
            // Weighs a row of values: the middle one, then those beside it.
            #[Swag.Inline]
            func sides(values: [*] const s32)->Simd.S32x8 => Simd.loadWide(values - 1) + Simd.loadWide(values + 1)

            #[Swag.Inline]
            func gather(values: [*] const s32, odd: bool)->Simd.S32x8
            {
                #static if Wide
                {
                    if odd
                    {
                        return Simd.loadWide(values) * 6 + sides(values) * 5
                    }

                    let above = values - PaddedStride
                    let below = values + PaddedStride
                    return (Simd.loadWide(above) + Simd.loadWide(below)) * 6 + (sides(above) + sides(below)) * 5
                }
                else
                {
                    discard odd
                    let above   = values - PaddedStride
                    let below   = values + PaddedStride
                    let corners = sides(above) + sides(below)
                    let cross   = sides(values) + Simd.loadWide(values) + Simd.loadWide(above) + Simd.loadWide(below)
                    return ((corners + cross) << 2) - corners
                }
            }

            let odd    = Wide and (row & 1) != 0
            let at     = row * PaddedStride + column + PaddedStride + 1
            let bits   = odd ? 8_u32 : 9_u32
            let sample = Simd.widen(Simd.lowHalf(loadLanes!{T}(samples + row * PaddedStride + column, 8)))
            let value  = gather(scratch.scales.buffer + at, odd) * sample + gather(scratch.offsets.buffer + at, odd)
            Simd.store(output + row * MaxUnitWidth + column, (value + (1_s32 << (bits - 1))) >> bits)
            column += 8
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

    #[Swag.Inline]
    func weigh(samples: Simd.S32x8, wide, narrow: [*] const s32, hasWide, hasNarrow: bool, firstWeight, secondWeight, lastWeight: s32)->Simd.S32x8
    {
        let sample = samples << 4
        let first  = hasWide ? Simd.loadWide(wide) : sample
        let last   = hasNarrow ? Simd.loadWide(narrow) : sample
        return (sample * secondWeight + first * firstWeight + last * lastWeight + 1024) >> 11
    }

    for row in stripe.height
    {
        let line   = destination + cast(u64, row) * stride
        var column = 0_u32
        while column < stripe.width
        {
            let at    = row * MaxUnitWidth + column
            let known = loadLanes!{T}(samples + row * PaddedStride + column, 16)
            let low   = weigh(Simd.widen(Simd.lowHalf(known)), wide + at, narrow + at, hasWide, hasNarrow, firstWeight, secondWeight, lastWeight)
            let high  = weigh(Simd.widen(Simd.highHalf(known)), wide + at + 8, narrow + at + 8, hasWide, hasNarrow, firstWeight, secondWeight, lastWeight)
            storeSome!{T}(line + column, limitLanes!{T}(Simd.join(Simd.packSigned(low), Simd.packSigned(high)), maximum), stripe.width - column)
            column += 16
        }
    }
}
