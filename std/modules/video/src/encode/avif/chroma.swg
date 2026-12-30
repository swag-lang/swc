#global #[Swag.StrictSafety]
#global namespace Avif
#global internal

using Core, Core.Errors, Core.Math

struct ChromaPalette
{
    u: Palette
    v: [8] u8
}

// Split the occupied two-channel range along its longest axis. A split
// always leaves at least one sample on either side. Each leaf contributes
// its rounded mean, and at most eight leaves fit the coded palette.
private func splitChroma(samples: [..] u16, depth: u32, result: [..] u16, count: *u32)
{
    var minBlue, minRed = 255_u32
    var maxBlue, maxRed, sumBlue, sumRed: u32
    for pair in samples
    {
        let blue = cast(u32, pair >> 8)
        let red  = cast(u32, pair & 255)
        minBlue = Math.min(minBlue, blue)
        minRed  = Math.min(minRed, red)
        maxBlue = Math.max(maxBlue, blue)
        maxRed  = Math.max(maxRed, red)
        sumBlue += blue
        sumRed  += red
    }

    let blueRange = maxBlue - minBlue
    let redRange  = maxRed - minRed
    if not depth or not (blueRange | redRange)
    {
        let length = cast(u32, samples.count)
        let blue   = (sumBlue + length / 2) / length
        let red    = (sumRed + length / 2) / length
        result[deref count] = cast(u16, (blue << 8) | red)
        deref count         += 1
        return
    }

    let blueAxis  = blueRange >= redRange
    let threshold = blueAxis ? (minBlue + maxBlue) / 2 : (minRed + maxRed) / 2
    var split: u32
    for index in samples.count
    {
        let value = samples[index]
        if (blueAxis ? value >> 8 : value & 255) <= threshold
        {
            samples[index] = samples[split]
            samples[split] = value
            split += 1
        }
    }

    splitChroma(samples[0 until split], depth - 1, result, count)
    splitChroma(samples[split until samples.count], depth - 1, result, count)
}

#[Swag.Inline]
func nearestChroma(first, second: Math.Simd.S16x8, target: u16)->u8
{
    using Math.Simd
    const SwapPairs  = cast(U8x16, [4_u8, 5, 6, 7, 0, 1, 2, 3, 12, 13, 14, 15, 8, 9, 10, 11])
    const SwapHalves = cast(U8x16, [8_u8, 9, 10, 11, 12, 13, 14, 15, 0, 1, 2, 3, 4, 5, 6, 7])
    let pair    = cast(u32, target >> 8) | (cast(u32, target & 255) << 16)
    let lanes   = cast #bit(S16x8, splat(pair))
    let diff0   = first - lanes
    let diff1   = second - lanes
    let low     = mulAddPairs(diff0, diff0)
    let high    = mulAddPairs(diff1, diff1)
    let byLane  = Math.min(low, high)
    let byPair  = Math.min(byLane, cast #bit(S32x4, shuffle(cast #bit(U8x16, byLane), SwapPairs)))
    let closest = Math.min(byPair, cast #bit(S32x4, shuffle(cast #bit(U8x16, byPair), SwapHalves)))
    let mask    = bitmask(cast #bit(U32x4, low == closest)) | (bitmask(cast #bit(U32x4, high == closest)) << 4)
    return cast(u8, Math.trailingZeros(mask))
}

func makeChromaPalette(input: [..] const u16, indexes: [..] u8)->ChromaPalette
{
    var pairs:     [8] u16
    var count:     u32
    var quantized: bool
    for index in 64
    {
        let pair = input[index]
        var color: u32
        while color < count and pairs[color] < pair
        {
            color += 1
        }

        if color < count and pairs[color] == pair
        {
            continue
        }

        if count == 8
        {
            quantized = true
            break
        }

        for var write = count; write > color; write -= 1
        {
            pairs[write] = pairs[write - 1]
        }

        pairs[color] = pair
        count        += 1
    }

    if quantized
    {
        var occupied: [64] u16
        Slice.copy(occupied[until], input[until occupied.count])
        count = 0
        splitChroma(occupied[0 until 64], 3, pairs, ref count)
        for index in 1 until count
        {
            let pair   = pairs[index]
            var target = index
            while target > 0 and pairs[target - 1] > pair
            {
                pairs[target] = pairs[target - 1]
                target        -= 1
            }

            pairs[target] = pair
        }
    }

    if count == 1
    {
        let first = pairs[0]
        let other = first ^ 1_u16
        pairs[1] = Math.max(other, first)
        pairs[0] = Math.min(other, first)
        count    = 2
    }

    var result: ChromaPalette
    result.u.count = count
    for color in count
    {
        result.u.samples[color] = cast(u8, pairs[color] >> 8)
        result.v[color]         = cast(u8, pairs[color] & 255)
    }

    if quantized
    {
        var centers: [16] s16
        for index in 8_u32
        {
            let pair = pairs[Math.min(index, count - 1)]
            centers[2 * index]     = cast(s16, pair >> 8)
            centers[2 * index + 1] = cast(s16, pair & 255)
        }

        let first  = Slice.loadAt!{Simd.S16x8}(centers)
        let second = Slice.loadAt!{Simd.S16x8}(centers, 8)
        for index in 64
        {
            indexes[index] = nearestChroma(first, second, input[index])
        }
    }
    else
    {
        for index in 64
        {
            var best: u32
            while pairs[best] != input[index]
            {
                best += 1
            }

            indexes[index] = cast(u8, best)
        }
    }

    return result
}

impl TileWriterFor
{
    mtd writeChromaPalette!{Adaptive: bool}(palette: ChromaPalette, x, y, slot, blocksPerRow: u32)
        where ends .writer.pending
    {
        .writer.writeModel!{Adaptive}(1, PaletteChromaModeCdf, ref .models.chromaPaletteMode)
        .writer.writeModel!{Adaptive}(palette.u.count - 2, PaletteChromaSizeCdf[0], ref .models.chromaSize[0])
        var above, left: Palette
        if y % 64
        {
            above = .chroma[slot - blocksPerRow]
        }

        if x
        {
            left = .chroma[slot - 1]
        }

        .writer.writePalette!{true, true}(ref palette.u, ref above, ref left)
        .writer.writeRedPalette(palette.v[until palette.u.count])
        .chroma[slot] = palette.u
    }
}

impl SymbolWriter
{
    mtd writeRedPalette(values: [..] const u8)
        where ends .pending
        where .pending apart from values
    {
        let count = cast(u32, values.count)
        var deltas: [8] s32
        var largest, nonzero: u32
        for index in 1 until count
        {
            let distance = cast(s32, values[index]) - cast(s32, values[index - 1])

            // V deltas wrap across the 8-bit sample range.
            let delta = ((distance + 128) & 255) - 128
            deltas[index] = delta
            largest       = Math.max(largest, cast(u32, Math.abs(delta)))
            nonzero       += cast(u32, delta != 0)
        }

        let bits = Math.max(4_u32, bitWidth(largest))
        if bits <= 7 and 2 + 8 + (count - 1) * bits + nonzero < count * 8
        {
            .writeLiteral(1, 1)
            .writeLiteral(bits - 4, 2)
            .writeLiteral(values[0], 8)
            for index in 1 until count
            {
                let delta = deltas[index]
                .writeLiteral(cast(u32, Math.abs(delta)), bits)
                if delta
                {
                    .writeLiteral(cast(u32, delta < 0), 1)
                }
            }
        }
        else
        {
            .writeLiteral(0, 1)
            for index in count
            {
                .writeLiteral(values[index], 8)
            }
        }
    }
}
