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
    for index in 64
    {
        histogram[block[index]] += 1
    }

    var result: Palette
    var found = 0_u32
    var first, last: u32
    for value in 256 where histogram[value]
    {
        if found == 0
        {
            first = cast(u32, value)
        }
        if found < 8
        {
            result.samples[found] = cast(u8, value)
        }

        last   = cast(u32, value)
        found += 1
    }

    if found <= 8
    {
        result.count = found
    }
    else
    {
        var counts: [8] u32
        var sums:   [8] u32
        let span = last - first + 1
        for value in first until last + 1 where histogram[value]
        {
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

func paletteIndex(palette: const *Palette, sample: u8)->u8
{
    var best: u8
    var distance = 256_s32
    for index in palette.count
    {
        let delta = Math.abs(cast(s32, sample) - palette.samples[index])
        if delta < distance
        {
            best     = cast(u8, index)
            distance = delta
        }
    }

    return best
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

    mtd writePalette(palette, above, left: const *Palette)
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

        var emitted, previous: u32
        var bits = 8_u32
        for index in palette.count where not cached[index]
        {
            let sample = cast(u32, palette.samples[index])
            if emitted == 0
            {
                .writeLiteral(sample, 8)
                if remaining > 1
                {
                    .writeLiteral(3, 2) // Start with 8 bits per delta.
                }
            }
            else
            {
                .writeLiteral(sample - previous - 1, bits)
                let margin = 255 - sample
                bits = Math.min(bits, margin > 1 ? bitWidth(margin - 1) : 0)
            }

            previous = sample
            emitted += 1
        }
    }

    mtd writePaletteMap(indexes: const [*] u8, count: u32)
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
                let row     = PaletteColorCdf[count - 2][order.context]
                let sample  = indexes[offset]
                var symbol: u32
                while order.indexes[symbol] != sample
                {
                    symbol += 1
                }

                .writeSymbol(symbol, row[0 until count])
            }
        }
    }
}
