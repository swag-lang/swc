//! Format: AV1 directional enhancement filter.
//! Role: Finds the direction of a block of eight by eight luma samples and removes ringing along it.
//
#global namespace Av1
#global internal

using Core, Core.Math

struct BlockDirection
{
    direction: u32     // From 0 to 7, by steps of 22.5 degrees from the one that rises at 45.
    variance:  u32     // How far this direction stands out, 0 when none does.
}

// The sides of a block whose neighbouring samples belong to the frame.
#[Swag.EnumFlags]
enum BlockSides: u8
{
    Left
    Right
    Top
    Bottom
}

// Measures an eight by eight block of luma.
func findDirection!{T}(samples: [*] const T, stride, bitDepth: u32)->BlockDirection
{
    // 840 divided by the number of samples on a line.
    const Shares: [9] u32 = [0, 840, 420, 280, 210, 168, 140, 120, 105]
    var sums: [8, 15] s32
    for row in 8_u32
    {
        for column in 8_u32
        {
            let value = (cast(s32, samples[cast(u64, row) * stride + column]) >> (bitDepth - 8)) - 128
            sums[0, row + column]         += value
            sums[1, row + column / 2]     += value
            sums[2, row]                  += value
            sums[3, 3 + row - column / 2] += value
            sums[4, 7 + row - column]     += value
            sums[5, 3 + column - row / 2] += value
            sums[6, column]               += value
            sums[7, row / 2 + column]     += value
        }
    }

    #[Swag.Inline]
    func square(value: s32)->u32 => cast(u32, value * value)

    var costs: [8] u32
    for index in 8_u32
    {
        costs[2] += square(sums[2, index]) * Shares[8]
        costs[6] += square(sums[6, index]) * Shares[8]
    }

    for index in 7_u32
    {
        costs[0] += (square(sums[0, index]) + square(sums[0, 14 - index])) * Shares[index + 1]
        costs[4] += (square(sums[4, index]) + square(sums[4, 14 - index])) * Shares[index + 1]
    }

    costs[0] += square(sums[0, 7]) * Shares[8]
    costs[4] += square(sums[4, 7]) * Shares[8]
    for half in 4_u32
    {
        let line = 2 * half + 1
        for index in 5_u32
        {
            costs[line] += square(sums[line, 3 + index]) * Shares[8]
        }

        for index in 3_u32
        {
            costs[line] += (square(sums[line, index]) + square(sums[line, 10 - index])) * Shares[2 * index + 2]
        }
    }

    var best = 0_u32
    for index in 1_u32 until 8
    {
        if costs[index] > costs[best]
        {
            best = index
        }
    }

    return {direction: best, variance: (costs[best] - costs[(best + 4) & 7]) >> 10}
}

// The primary strength of a luma block, which grows with the variance of its direction.
func adjustLumaStrength(strength, variance: u32)->u32
{
    if not variance
    {
        return 0
    }

    let level = variance >> 6
    let steps = level ? min(31 - Swag.leadingZeros(level), 12_u32) : 0_u32
    return (strength * (4 + steps) + 8) >> 4
}

// The direction a chroma block follows for the direction of its luma.
func chromaDirection(direction, subsamplingX, subsamplingY: u32)->u32
{
    const Wide: [8] u8 = [7, 0, 2, 4, 5, 6, 6, 6]
    const Tall: [8] u8 = [1, 2, 2, 2, 3, 4, 6, 0]
    if subsamplingX == subsamplingY
    {
        return direction
    }

    return subsamplingX ? Wide[direction] : Tall[direction]
}

// Filters a block of 4 or 8 samples a side from the unfiltered `source` plane to another one.
//
// `source` addresses the block; two rows and columns around it are read on its known `sides`. The
// strengths are scaled to the bit depth, the primary one by [[adjustLumaStrength]] too for luma, and
// `damping` counts the bits of the depth above 8, less one for chroma. `direction` is 0 without a
// primary strength.
func filterDirectional!{T}(destination: [*] T, stride: u32, source: [*] const T, sourceStride, width, height, primary, secondary, damping, direction: u32, sides: BlockSides, bitDepth: u32)
{
    // The row then the column of both samples along a direction.
    const Steps: [8, 2, 2] s32 = [
        [[-1, 1], [-2, 2]], [[0, 1], [-1, 2]], [[0, 1], [0, 2]], [[0, 1], [1, 2]],
        [[1, 1], [2, 2]], [[1, 0], [2, 1]], [[1, 0], [2, 0]], [[1, 0], [2, -1]]]
    const PrimaryWeights: [2, 2] s32 = [[4, 2], [3, 3]]
    let firstColumn = sides & .Left ? -2_s32 : 0_s32
    let firstRow    = sides & .Top ? -2_s32 : 0_s32
    let endColumn   = cast(s32, width) + (sides & .Right ? 2 : 0)
    let endRow      = cast(s32, height) + (sides & .Bottom ? 2 : 0)
    let weights     = (primary >> (bitDepth - 8)) & 1

    #[Swag.Inline]
    func constrain(difference: s32, strength, damping: u32)->s32
    {
        if not strength
        {
            return 0
        }

        let log       = 31 - Swag.leadingZeros(strength)
        let magnitude = cast(u32, abs(difference))
        let softened  = magnitude >> (damping > log ? damping - log : 0_u32)
        let limited   = cast(s32, min(magnitude, strength > softened ? strength - softened : 0_u32))
        return difference < 0 ? -limited : limited
    }

    for row in cast(s32, height)
    {
        for column in cast(s32, width)
        {
            let center  = cast(s32, source[cast(u32, row) * sourceStride + cast(u32, column)])
            var sum     = 0_s32
            var lowest  = center
            var highest = center
            for step in 2_u32
            {
                for way in 6_u32
                {
                    // Two samples along the direction, then four along those at 45 degrees from it.
                    let line = way < 2 ? direction : (direction + (way < 4 ? 2 : 6)) & 7
                    let sign = way & 1 ? 1_s32 : -1_s32
                    let y    = row + sign * Steps[line, step, 0]
                    let x    = column + sign * Steps[line, step, 1]
                    if y < firstRow or y >= endRow or x < firstColumn or x >= endColumn
                    {
                        continue
                    }

                    let sample = cast(s32, (source + cast(s64, y) * sourceStride + x)[0])
                    sum += way < 2 ? PrimaryWeights[weights, step] * constrain(sample - center, primary, damping) :
                           cast(s32, 2 - step) * constrain(sample - center, secondary, damping)
                    lowest  = min(lowest, sample)
                    highest = max(highest, sample)
                }
            }

            let value = center + ((8 + sum - (sum < 0 ? 1 : 0)) >> 4)
            destination[cast(u32, row) * stride + cast(u32, column)] = cast(T, clamp(value, lowest, highest))
        }
    }
}
