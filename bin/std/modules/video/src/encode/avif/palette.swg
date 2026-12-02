#global namespace Avif
#global internal

using Core

struct Palette
{
    samples: [8] u8
    count:   u32
}

// A block with at most eight distinct luma values retains all of them. Otherwise
// use the rounded means of the populated bins in the block's luma range.
func makePalette(block: const [*] u8)->Palette
{
    var histogram: [256] u8
    var present: [4] u64
    for index in 64
    {
        let sample = cast(u32, block[index])
        histogram[sample] += 1
        present[sample >> 6] |= 1_u64 << (sample & 63)
    }

    // A block has at most 64 occupied buckets. Walk just those samples in order
    // for both the exact and quantized palettes.
    var found = 0_u32
    var samples: [64] u8
    for word in 4
    {
        var mask = present[word]
        while mask
        {
            samples[found] = cast(u8, word * 64 + Math.trailingZeros(mask))
            found += 1
            mask &= mask - 1
        }
    }

    var result: Palette
    if found <= 8
    {
        result.count = found
        Memory.copy(result.samples, samples, found)
    }
    else
    {
        var counts: [8] u32
        var sums:   [8] u32
        let first = cast(u32, samples[0])
        let span  = cast(u32, samples[found - 1]) - first + 1
        for index in found
        {
            let value = cast(u32, samples[index])
            let bin   = (value - first) * 8 / span
            let count = cast(u32, histogram[value])
            counts[bin] += count
            sums[bin]   += count * value
        }

        for bin in 8 where counts[bin]
        {
            result.samples[result.count] = cast(u8, ((sums[bin] + counts[bin] / 2) / counts[bin]))
            result.count += 1
        }
    }

    if result.count == 1
    {
        let value = result.samples[0]
        result.samples[0] = value ? value - 1 : 0
        result.samples[1] = value ? value : 1
        result.count      = 2
    }

    return result
}

// Between each adjacent pair, values above the rounded-down midpoint belong
// to the higher group. This preserves the lower sample on ties. The comparison
// mask is 0xff per matching byte, so subtracting it increments that index.
func mapPalette(palette: const *Palette, samples: const [*] u8, indexes: [*] u8)
{
    let samples0 = Math.Simd.load(samples)
    let samples1 = Math.Simd.load(samples + 16)
    let samples2 = Math.Simd.load(samples + 32)
    let samples3 = Math.Simd.load(samples + 48)
    var choices0, choices1, choices2, choices3: Math.Simd.U8x16
    for color in palette.count - 1
    {
        let sum = cast(u32, palette.samples[color]) + palette.samples[color + 1]
        let threshold = Math.Simd.splat(cast(u8, sum / 2))
        choices0 -= samples0 > threshold
        choices1 -= samples1 > threshold
        choices2 -= samples2 > threshold
        choices3 -= samples3 > threshold
    }
    Math.Simd.store(indexes, choices0)
    Math.Simd.store(indexes + 16, choices1)
    Math.Simd.store(indexes + 32, choices2)
    Math.Simd.store(indexes + 48, choices3)
}

func bitWidth(value: u32)->u32 => 32 - Math.leadingZeros(value)

struct PaletteCache
{
    samples: [16] u8
    count:   u32
}

func paletteCache(above, left: const *Palette)->PaletteCache
{
    var result: PaletteCache
    var a, l: u32
    while a < above.count or l < left.count
    {
        let upper = a < above.count ? cast(u32, above.samples[a]) : 256
        let side  = l < left.count ? cast(u32, left.samples[l]) : 256
        let color = Math.min(upper, side)
        a += cast(u32, upper == color)
        l += cast(u32, side == color)
        if result.count == 0 or result.samples[result.count - 1] != color
        {
            result.samples[result.count] = cast(u8, color)
            result.count += 1
        }
    }
    return result
}

struct PaletteOrder
{
    indexes: [8] u8
    context: u8
}

// Index 8 represents a missing edge neighbour. Unused colours follow the
// active palette when tied, so every smaller palette uses a prefix of each order.
private func buildPaletteOrders()->[9][9][9] PaletteOrder
{
    var table: [9][9][9] PaletteOrder
    for left in 9
    {
        for above in 9
        {
            for corner in 9
            {
                table[left][above][corner] = rankPaletteNeighbors(left, above, corner)
            }
        }
    }
    return table
}

private const PaletteOrders: [9][9][9] PaletteOrder = #run buildPaletteOrders()

private func rankPaletteNeighbors(left, above, corner: u64)->PaletteOrder
{
    var scores: [9] u8
    scores[left] += 2
    scores[above] += 2
    scores[corner] += 1
    var result: PaletteOrder
    for index in 8
    {
        result.indexes[index] = cast(u8, index)
    }

    // The highest three scores come first, with ties left in input order.
    for rank in 3
    {
        var best = rank
        for next in rank + 1 until 8 where scores[next] > scores[best]
        {
            best = next
        }
        let score = scores[best]
        let color = result.indexes[best]
        for var next = best; next > rank; next -= 1
        {
            scores[next]         = scores[next - 1]
            result.indexes[next] = result.indexes[next - 1]
        }
        scores[rank]         = score
        result.indexes[rank] = color
    }
    let hash = scores[0] + 2 * scores[1] + 2 * scores[2]
    if PaletteContexts[hash] >= 0
    {
        result.context = cast(u8, PaletteContexts[hash])
    }
    return result
}

func paletteOrder(indexes: const [*] u8, stride, x, y: u32)->const *PaletteOrder
{
    let offset = y * stride + x
    let left   = x ? indexes[offset - 1] : 8
    let above  = y ? indexes[offset - stride] : 8
    let corner = x and y ? indexes[offset - stride - 1] : 8
    return &PaletteOrders[left][above][corner]
}

impl SymbolWriter
{
    mtd writeUniform(value, count: u32)
    {
        let bits   = bitWidth(count - 1)
        let cutoff = (1_u32 << bits) - count
        if value < cutoff
        {
            .writeLiteral(value, bits - 1)
        }
        else
        {
            .writeLiteral(value + cutoff, bits)
        }
    }

    mtd(Chroma: bool = false, Compact: bool = false) writePalette(palette, above, left: const *Palette)
    {
        let cache = paletteCache(above, left)
        var cached: [8] bool
        var included: u32
        for index in cache.count
        {
            if included == palette.count
            {
                break
            }
            var found = false
            for color in palette.count where palette.samples[color] == cache.samples[index]
            {
                cached[color] = true
                included     += 1
                found         = true
                break
            }
            .writeLiteral(cast(u32, found), 1)
        }

        let remaining = palette.count - included
        if remaining == 0
        {
            return
        }

        let bias = Chroma ? 0_u32 : 1_u32
        var bits = 8_u32
        #static if Compact
        {
            let span = cast(u32, palette.samples[palette.count - 1]) - palette.samples[0]
            bits = 5
            if span > 31 + bias
            {
                var largest: u32
                var last: s32 = -1
                for index in palette.count where not cached[index]
                {
                    let sample = cast(s32, palette.samples[index])
                    if last >= 0
                    {
                        largest = Math.max(largest, cast(u32, sample - last) - bias)
                    }
                    last = sample
                }
                bits = Math.max(5_u32, bitWidth(largest))
            }
        }
        var emitted, previous: u32
        for index in palette.count where not cached[index]
        {
            let sample = cast(u32, palette.samples[index])
            if emitted == 0
            {
                .writeLiteral(sample, 8)
                if remaining > 1
                {
                    .writeLiteral(bits - 5, 2)
                }
            }
            else
            {
                .writeLiteral(sample - previous - bias, bits)
                let margin = 256 - sample - bias
                bits = Math.min(bits, margin > 1 ? bitWidth(margin - 1) : 0)
            }

            previous = sample
            emitted += 1
        }
    }

    mtd(Chroma: bool, Adaptive: bool) writePaletteMap(indexes: const [*] u8, count: u32, models: *[5] AdaptiveCdf)
    {
        .writeUniform(indexes[0], count)
        for diagonal in 1 until 15
        {
            let d     = cast(s32, diagonal)
            let first = Math.min(d, 7)
            let last  = Math.max(0, d - 7)
            for var x = first; x >= last; x -= 1
            {
                let offset  = (d - x) * 8 + x
                let order   = paletteOrder(indexes, 8, cast(u32, x), cast(u32, d - x))
                let row     = Chroma ? PaletteChromaColorCdf[count - 2][order.context] : PaletteColorCdf[count - 2][order.context]
                let sample  = indexes[offset]
                var symbol: u32
                while order.indexes[symbol] != sample
                {
                    symbol += 1
                }

                #static if Adaptive
                {
                    .writeAdaptiveMap(symbol, &models[][order.context])
                }
                else
                {
                    .writeSymbol(symbol, row[0 until count])
                }
            }
        }
    }
}
