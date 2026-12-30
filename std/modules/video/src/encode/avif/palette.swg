#global namespace Avif
#global internal
#global #[Swag.StrictSafety]

using Core, Core.Math

struct SamplePalette!{Sample}
{
    samples: [8] Sample
    count:   u32
}

alias Palette = SamplePalette!{u8}

// A block with at most eight distinct luma values retains all of them. Otherwise
// use the rounded means of the populated bins in the block's luma range.
func makePalette!{Depth: u32 = 8, Sample = u8}(block: [..] const Sample)->SamplePalette!{Sample}
{
    var histogram: [1 << Depth] u8
    var present:   [(1 << Depth) / 64] u64
    for index in 64
    {
        let sample = cast(u32, block[index])
        histogram[sample]    += 1
        present[sample >> 6] |= 1_u64 << (sample & 63)
    }

    // A block has at most 64 occupied buckets. Walk just those samples in order
    // for both the exact and quantized palettes.
    var found = 0_u32
    var samples: [64] Sample
    for word in cast(u32, present.count)
    {
        var mask = present[word]
        while mask
        {
            samples[found] = cast(Sample, word * 64 + Math.trailingZeros(mask))
            found += 1
            mask  &= mask - 1
        }
    }

    var result: SamplePalette!{Sample}
    if found <= 8
    {
        result.count = found
        Slice.copy(result.samples[until found], samples[until found])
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
            result.samples[result.count] = cast(Sample, ((sums[bin] + counts[bin] / 2) / counts[bin]))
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
func mapPalette(palette: *const Palette, samples: [..] const u8, indexes: [..] u8)
{
    let samples0 = Slice.loadAt!{Math.Simd.U8x16}(samples)
    let samples1 = Slice.loadAt!{Math.Simd.U8x16}(samples, 16)
    let samples2 = Slice.loadAt!{Math.Simd.U8x16}(samples, 32)
    let samples3 = Slice.loadAt!{Math.Simd.U8x16}(samples, 48)
    var choices0, choices1, choices2, choices3: Math.Simd.U8x16
    for color in palette.count - 1
    {
        let sum       = cast(u32, palette.samples[color]) + palette.samples[color + 1]
        let threshold = Math.Simd.splat(cast(u8, sum / 2))
        choices0 -= samples0 > threshold
        choices1 -= samples1 > threshold
        choices2 -= samples2 > threshold
        choices3 -= samples3 > threshold
    }

    Slice.storeAt(indexes, 0, choices0)
    Slice.storeAt(indexes, 16, choices1)
    Slice.storeAt(indexes, 32, choices2)
    Slice.storeAt(indexes, 48, choices3)
}

func mapGrayHighPalette!{Depth: u32}(palette: *const SamplePalette!{u16}, samples: [..] const u16, indexes: [..] u8)
{
    using Math.Simd
    var source, choices: [8] U16x8
    for i in 8
    {
        source[i] = Slice.loadAt!{U16x8}(samples, i * 8)
    }

    for color in palette.count - 1
    {
        let sum       = cast(u32, palette.samples[color]) + palette.samples[color + 1]
        let threshold = splat(cast(u16, sum / 2))
        for i in 8
        {
            choices[i] -= source[i] > threshold
        }
    }

    for i in 4
    {
        let packed = packUnsigned(cast #bit(S16x8, choices[2 * i]), cast #bit(S16x8, choices[2 * i + 1]))
        Slice.storeAt(indexes, i * 16, packed)
    }
}

func bitWidth(value: u32)->u32 => 32 - Math.leadingZeros(value)

struct PaletteCache!{Sample}
{
    samples: [16] Sample
    count:   u32
}

func paletteCache!{Sample}(above, left: *const SamplePalette!{Sample})->PaletteCache!{Sample}
{
    var result: PaletteCache!{Sample}
    const Missing = #sizeof(Sample) == 1 ? 256_u32 : 65536_u32
    var a, l: u32
    while a < above.count or l < left.count
    {
        let upper = a < above.count ? cast(u32, above.samples[a]) : Missing
        let side  = l < left.count ? cast(u32, left.samples[l]) : Missing
        let color = Math.min(upper, side)
        a += cast(u32, upper == color)
        l += cast(u32, side == color)
        if result.count == 0 or result.samples[result.count - 1] != color
        {
            result.samples[result.count] = cast(Sample, color)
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
private func buildPaletteOrders!{Encode: bool}()->[9][9][9] PaletteOrder
{
    var table: [9][9][9] PaletteOrder
    for left in 9
    {
        for above in 9
        {
            for corner in 9
            {
                let order = rankPaletteNeighbors(left, above, corner)
                #static if Encode
                {
                    var inverse = PaletteOrder{context: order.context}
                    for rank in 8
                    {
                        inverse.indexes[order.indexes[rank]] = cast(u8, rank)
                    }

                    table[left][above][corner] = inverse
                }
                else
                {
                    table[left][above][corner] = order
                }
            }
        }
    }

    return table
}

private const PaletteOrders = #run buildPaletteOrders!{false}()
private const PaletteRanks  = #run buildPaletteOrders!{true}()

private func rankPaletteNeighbors(left, above, corner: u64)->PaletteOrder
{
    var scores: [9] u8
    scores[left]   += 2
    scores[above]  += 2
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

func paletteOrder(indexes: [..] const u8, stride, x, y: u32)->*const PaletteOrder
{
    let offset = y * stride + x
    let left   = x ? indexes[offset - 1] : 8
    let above  = y ? indexes[offset - stride] : 8
    let corner = x and y ? indexes[offset - stride - 1] : 8
    return ref PaletteOrders[left][above][corner]
}

private struct MapPosition
{
    target, left, above, corner: u8
}

// AV1's zig-zag order for the full 8×8 block, with slot 64 for missing neighbours.
private func fullPalettePositions()->[63] MapPosition
{
    var locations: [63] MapPosition
    var index:     u32
    for diagonal in 1 until 15
    {
        let start = Math.min(cast(s32, diagonal), 7)
        let stop  = Math.max(cast(s32, diagonal) - 7, 0)
        for var x = start; x >= stop; x -= 1
        {
            let y      = cast(s32, diagonal) - x
            let target = cast(u8, y * 8 + x)
            locations[index] = MapPosition{target: target, left: x ? target - 1 : 64,
                                           above: y ? target - 8 : 64, corner: x and y ? target - 9 : 64}
            index += 1
        }
    }

    return locations
}

private const FullPalettePositions = #run fullPalettePositions()

impl SymbolWriter
{
    mtd writeUniform(value, count: u32)
        where ends .pending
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

    mtd writePalette!{Chroma: bool = false, Compact: bool = false, Sample = u8, Depth: u32 = 8}(palette, above, left: *const SamplePalette!{Sample})
        where ends .pending
    {
        let cache = paletteCache(above, left)
        var cached:   [8] bool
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
                included      += 1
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

        const MinimumBits = Depth - 3
        const Range       = 1_u32 << Depth
        let bias = Chroma ? 0_u32 : 1_u32
        var bits = Depth
        #static if Compact
        {
            let span = cast(u32, palette.samples[palette.count - 1]) - palette.samples[0]
            bits = MinimumBits
            if span > (1_u32 << MinimumBits) - 1 + bias
            {
                var largest: u32
                var last:    s32 = -1
                for index in palette.count where not cached[index]
                {
                    let sample = cast(s32, palette.samples[index])
                    if last >= 0
                    {
                        largest = Math.max(largest, cast(u32, sample - last) - bias)
                    }

                    last = sample
                }

                bits = Math.max(MinimumBits, bitWidth(largest))
            }
        }

        var emitted, previous: u32
        for index in palette.count where not cached[index]
        {
            let sample = cast(u32, palette.samples[index])
            if emitted == 0
            {
                .writeLiteral(sample, Depth)
                if remaining > 1
                {
                    .writeLiteral(bits - MinimumBits, 2)
                }
            }
            else
            {
                .writeLiteral(sample - previous - bias, bits)
                let margin = Range - sample - bias
                bits = Math.min(bits, margin > 1 ? bitWidth(margin - 1) : 0)
            }

            previous = sample
            emitted  += 1
        }
    }

    mtd writePaletteMap!{Chroma: bool, Adaptive: bool}(indexes: [..] const u8, count: u32, models: *[5] AdaptiveCdf)
        where ends .pending
    {
        .writeUniform(indexes[0], count)
        for i in 63
        {
            let at     = ref FullPalettePositions[i]
            let order  = ref PaletteRanks[indexes[at.left]][indexes[at.above]][indexes[at.corner]]
            let row    = Chroma ? PaletteChromaColorCdf[count - 2][order.context] : PaletteColorCdf[count - 2][order.context]
            let sample = indexes[at.target]
            let symbol = cast(u32, order.indexes[sample])

            #static if Adaptive
            {
                .writeAdaptiveMap(symbol, ref (deref models)[order.context])
            }
            else
            {
                .writeSymbol(symbol, row[0 until count])
            }
        }
    }
}
