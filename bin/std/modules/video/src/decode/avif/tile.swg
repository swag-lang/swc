#global namespace Avif
#global internal

using Core, Core.Errors

// Invert and truncate the normative cumulative frequencies once. The vector
// reader shifts the factors seven more bits for unsigned high-half multiply.
private func buildPaletteFactors!{Shift: u32, Chroma: bool = false}()->[7][5][8] u16
{
    var result: [7][5][8] u16
    for colors in 7
    {
        for context in 5
        {
            for symbol in colors + 2
            {
                let cumulative = Chroma ? PaletteChromaColorCdf[colors][context][symbol] : PaletteColorCdf[colors][context][symbol]
                result[colors][context][symbol] = cast(u16, ((32768 - cast(u32, cumulative)) >> 6) << Shift)
            }
        }
    }

    return result
}

private const PaletteFactors       = #run buildPaletteFactors!{0}()
private const PaletteVectorFactors = #run buildPaletteFactors!{7}()
private const ChromaFactors        = #run buildPaletteFactors!{0, true}()
private const ChromaVectorFactors  = #run buildPaletteFactors!{7, true}()

private func buildPaletteOffsets()->[7][8] u16
{
    var result: [7][8] u16
    for colors in 7
    {
        for symbol in colors + 2
        {
            result[colors][symbol] = cast(u16, (colors + 1 - symbol) * 4)
        }
    }

    return result
}

private const PaletteOffsets: [7][8] u16 = #run buildPaletteOffsets()

struct DecodedBlock!{Sample}
{
    palette: SamplePalette!{Sample}
    size:    u32
    skip:    bool
}

struct TileReader!{Sample, Depth: u32}
{
    reader:        SymbolReader
    models:        TileCdfs
    pixels:        [..] u8
    blocks:        Array!{DecodedBlock!{Sample}}
    chroma:        Array!{Palette}
    chromaIndexes: [64 * 64] u8
    indexes:       [64 * 64] u8
    width:         u32
    height:        u32
    paddedWidth:   u32
    paddedHeight:  u32
    bottomUp:      bool
}

impl SymbolReader
{
    mtd readPalette!{Sample, Chroma: bool = false, Depth: u32 = 8}(count: u32, above, left: *const SamplePalette!{Sample})->SamplePalette!{Sample} fail
    {
        const Range = 1_u32 << Depth
        let cache  = paletteCache(above, left)
        var result = SamplePalette!{Sample}{count: count}
        var position: u32
        for index in cache.count
        {
            if position == count
            {
                break
            }

            if try .readLiteral(1)
            {
                result.samples[position] = cache.samples[index]
                position += 1
            }
        }

        if position < count
        {
            var previous = try .readLiteral(Depth)
            result.samples[position] = cast(Sample, previous)
            position += 1
            if position < count
            {
                var bits = Depth - 3 + (try .readLiteral(2))
                for index in position until count
                {
                    let bias = Chroma ? 0_u32 : 1_u32
                    previous = Math.min(Range - 1, previous + bias + (try .readLiteral(bits)))
                    result.samples[index] = cast(Sample, previous)
                    let margin = Range - previous - bias
                    bits = Math.min(bits, margin > 1 ? bitWidth(margin - 1) : 0)
                }
            }
        }

        for index in 1 until count
        {
            let sample = result.samples[index]
            var target = index
            while target > 0 and result.samples[target - 1] > sample
            {
                result.samples[target] = result.samples[target - 1]
                target -= 1
            }

            result.samples[target] = sample
        }

        return result
    }

    mtd readPaletteMap!{Vector: bool, Chroma: bool, Adaptive: bool}(indexes: [*] u8, columns, rows, count: u32, models: *[5] AdaptiveCdf) fail
    {
        indexes[0] = cast(u8, (try .readUniform(count)))
        for diagonal in 1 until columns + rows - 1
        {
            let d     = cast(s32, diagonal)
            let first = Math.min(d, cast(s32, columns - 1))
            let last  = Math.max(0, d - cast(s32, rows - 1))
            for var x = first; x >= last; x -= 1
            {
                let col   = cast(u32, x)
                let row   = cast(u32, d - x)
                let order = paletteOrder(indexes, columns, col, row)
                var paletteSymbol: u32
                #static if Adaptive
                {
                    paletteSymbol = try .readAdaptiveMap(ref (deref models)[order.context], ref PaletteOffsets[count - 2])
                }
                else if Vector
                {
                    let factors = Chroma ? ref ChromaVectorFactors[count - 2][order.context] : ref PaletteVectorFactors[count - 2][order.context]
                    paletteSymbol = try .readPaletteSymbol(factors, ref PaletteOffsets[count - 2])
                }
                else
                {
                    let factors = Chroma ? ChromaFactors[count - 2][order.context] : PaletteFactors[count - 2][order.context]
                    paletteSymbol = try .readSymbol!{true}(factors[0 until count])
                }

                indexes[row * columns + col] = order.indexes[paletteSymbol]
            }
        }
    }
}

impl TileReader
{
    mtd blocksPerRow()->u32       => .paddedWidth / 8
    mtd blockSlot(x, y: u32)->u32 => (y / 8) * .blocksPerRow() + x / 8

    mtd readBlock!{Color: bool, Adaptive: bool}(x, y, size: u32) fail
    {
        let slot      = .blockSlot(x, y)
        let aboveSkip = y > 0 and .blocks[slot - .blocksPerRow()].skip
        let leftSkip  = x > 0 and .blocks[slot - 1].skip
        let skipCtx   = cast(u32, aboveSkip) + cast(u32, leftSkip)
        let skip      = try .reader.readModel!{Adaptive}(SkipCdf[skipCtx], ref .models.skip[skipCtx]) != 0
        if try .reader.readModel!{Adaptive}(DcModeCdf, ref .models.lumaMode)
        {
            fail UnsupportedFormatError{"AVIF palette decoding requires palette intra prediction"}
        }

        #static if Color
        {
            if try .reader.readModel!{Adaptive}(DcChromaModeCdf, ref .models.chromaMode)
            {
                fail UnsupportedFormatError{"AVIF High palette decoding requires DC chroma prediction"}
            }
        }

        let context = cast(u32, x > 0) + cast(u32, y > 0)

        let sizeContext = 2 * (bitWidth(size) - 4)
        if (try .reader.readModel!{Adaptive}(PaletteModeCdf[sizeContext][context], ref .models.lumaPaletteMode[sizeContext][context])) != 1
        {
            fail UnsupportedFormatError{"AVIF block does not use a palette"}
        }

        let count = (try .reader.readModel!{Adaptive}(PaletteSizeCdf[sizeContext], ref .models.lumaSize[sizeContext])) + 2
        var above, left: SamplePalette!{Sample}
        if y % 64
        {
            above = .blocks[slot - .blocksPerRow()].palette
        }

        if x
        {
            left = .blocks[slot - 1].palette
        }

        let palette = try .reader.readPalette!{Sample, false, Depth}(count, ref above, ref left)
        var chromaPalette: ChromaPalette
        #static if Color
        {
            chromaPalette = try .readChromaPalette!{Adaptive}(x, y, slot, sizeContext)
        }

        let columns = Math.min(size, .paddedWidth - x)
        let rows    = Math.min(size, .paddedHeight - y)
        if palette.count >= 5
        {
            try .reader.readPaletteMap!{true, false, Adaptive}(.indexes, columns, rows, palette.count, ref .models.lumaMap[palette.count - 2])
        }
        else
        {
            try .reader.readPaletteMap!{false, false, Adaptive}(.indexes, columns, rows, palette.count, ref .models.lumaMap[palette.count - 2])
        }

        #static if Color
        {
            if chromaPalette.u.count >= 5
            {
                try .reader.readPaletteMap!{true, true, Adaptive}(.chromaIndexes, columns, rows, chromaPalette.u.count, ref .models.chromaMap[chromaPalette.u.count - 2])
            }
            else
            {
                try .reader.readPaletteMap!{false, true, Adaptive}(.chromaIndexes, columns, rows, chromaPalette.u.count, ref .models.chromaMap[chromaPalette.u.count - 2])
            }
        }

        if not skip
        {
            // Lossless mode uses 4×4 transforms. The supported blocks are larger,
            // and accepting only zero coefficients keeps both neighbouring levels zero.
            for (columns / 4) * (rows / 4)
            {
                if (try .reader.readModel!{Adaptive}(LumaZeroCdf, ref .models.lumaZero)) != 1
                {
                    fail UnsupportedFormatError{"AVIF palette decoding does not support nonzero transform residuals"}
                }
            }
        }

        #static if Color
        {
            if not skip
            {
                for 2 * (columns / 4) * (rows / 4)
                {
                    if (try .reader.readModel!{Adaptive}(ChromaZeroCdf, ref .models.chromaZero)) != 1
                    {
                        fail UnsupportedFormatError{"AVIF High palette decoding does not support nonzero chroma residuals"}
                    }
                }
            }
        }

        // A coded palette can reuse each sample throughout the block.
        var normalized: [8] u16
        #static if not Color and #sizeof(Sample) == 2
        {
            for index in palette.count
            {
                const Maximum = (1_u32 << Depth) - 1
                normalized[index] = cast(u16, (cast(u32, palette.samples[index]) * 65535 + Maximum / 2) / Maximum)
            }
        }

        for row in Math.min(size, .height - y)
        {
            let visible = y + cast(u32, row)
            let target  = (.bottomUp ? .height - 1 - visible : visible) * .width + x
            for bit in Math.min(size, .width - x)
            {
                let luma = palette.samples[.indexes[row * columns + bit]]
                #static if Color
                {
                    let index = .chromaIndexes[row * columns + bit]
                    .pixels[(target + bit) * 3]     = chromaPalette.v[index]
                    .pixels[(target + bit) * 3 + 1] = cast(u8, luma)
                    .pixels[(target + bit) * 3 + 2] = chromaPalette.u.samples[index]
                }
                else
                {
                    #static if #sizeof(Sample) == 2
                    {
                        let words = cast([*] u16, .pixels.buffer)
                        words[target + bit] = normalized[.indexes[row * columns + bit]]
                    }
                    else
                    {
                        .pixels[target + bit] = cast(u8, luma)
                    }
                }
            }
        }

        for row in rows / 8
        {
            for col in columns / 8
            {
                let item = slot + row * .blocksPerRow() + col
                .blocks[item] = DecodedBlock!{Sample}{palette, size, skip}
                #static if Color
                {
                    .chroma[item] = chromaPalette.u
                }
            }
        }
    }

    mtd readPartition!{Color: bool, Adaptive: bool}(x, y, size: u32) fail
    {
        if x >= .paddedWidth or y >= .paddedHeight
        {
            return
        }

        let slot    = .blockSlot(x, y)
        let above   = y > 0 and .blocks[slot - .blocksPerRow()].size < size
        let left    = x > 0 and .blocks[slot - 1].size < size
        let context = 2 * cast(u32, left) + cast(u32, above)
        if size == 8
        {
            if try .reader.readModel!{Adaptive}(Partition8[context], ref .models.partitions[0][context])
            {
                fail UnsupportedFormatError{"AVIF palette decoding requires partitions of at least 8 pixels"}
            }

            try .readBlock!{Color, Adaptive}(x, y, size)
            return
        }

        let half    = size / 2
        let rows    = y + half < .paddedHeight
        let columns = x + half < .paddedWidth
        let cdf     = size == 64 ? Partition64[context] : size == 32 ? Partition32[context] : Partition16[context]
        let model   = ref .models.partitions[bitWidth(size) - 4][context]
        if rows and columns
        {
            let partition = try .reader.readModel!{Adaptive}(cdf, model)
            if partition == 0
            {
                try .readBlock!{Color, Adaptive}(x, y, size)
                return
            }

            if partition != 3
            {
                fail UnsupportedFormatError{"AVIF palette decoding requires square partitions"}
            }
        }
        else if rows or columns
        {
            let edge = splitEdgeCdf(Adaptive ? model.bounds[0 until model.symbols] : cdf, columns)
            if (try .reader.readSymbol(edge)) != 1
            {
                fail UnsupportedFormatError{"AVIF palette decoding requires a square partition at the picture edge"}
            }
        }

        try .readPartition!{Color, Adaptive}(x, y, half)
        try .readPartition!{Color, Adaptive}(x + half, y, half)
        try .readPartition!{Color, Adaptive}(x, y + half, half)
        try .readPartition!{Color, Adaptive}(x + half, y + half, half)
    }
}

func decodeTile!{Color: bool = false, Adaptive: bool = false, Sample = u8, Depth: u32 = 8}(packet: DecodePacket, pixels: [..] u8, bottomUp = false) fail
{
    let width  = packet.sequence.width
    let height = packet.sequence.height
    if pixels.count != width * height * (Color ? 3 : #sizeof(Sample))
    {
        fail InvalidFormatError{"AV1 output buffer size does not match the picture"}
    }

    var tile = TileReader!{Sample, Depth}{reader: try startSymbols(packet.tile), pixels: pixels, bottomUp: bottomUp,
                                          width: width, height: height, paddedWidth: (width + 7) & ~7_u32, paddedHeight: (height + 7) & ~7_u32}
    #static if Adaptive
    {
        tile.models = InitialTileCdfs
    }

    let slots = tile.blocksPerRow() * (tile.paddedHeight / 8)
    tile.blocks.resize(slots)
    #static if Color
    {
        tile.chroma.resize(slots)
    }

    for var y = 0_u32; y < height; y += 64
    {
        for var x = 0_u32; x < width; x += 64
        {
            try tile.readPartition!{Color, Adaptive}(x, y, 64)
        }
    }

    try tile.reader.finish()
}
