#global #[Swag.StrictSafety]
#global namespace Avif
#global internal

using Core

struct AdaptiveCdf
{
    bounds:  [16] u16
    used:    u32
    symbols: u32
}

impl AdaptiveCdf
{
    func from(source: [..] const u16)->AdaptiveCdf
    {
        var result: AdaptiveCdf
        result.symbols = cast(u32, source.count)
        for index in 16
        {
            result.bounds[index] = 32768
        }

        for index in source.count
        {
            result.bounds[index] = source[index]
        }

        return result
    }

    #[Swag.Inline]
    mtd updateMap(symbol: u32, values: Math.Simd.U16x8)
    {
        using Math.Simd
        const Index = cast(U16x8, [0_u16, 1, 2, 3, 4, 5, 6, 7])
        let rate    = cast(u16, 4 + (.used >> 4) + cast(u32, .symbols > 3))
        let smaller = Index < splat(cast(u16, symbol))
        let toward0 = splat(0_u16) - (values >> rate)
        let toward1 = (splat(32768_u16) - values) >> rate
        let changes = (toward0 & smaller) | (toward1 & ~smaller)
        Slice.storeAt(.bounds, 0, values + changes)
        .used += cast(u32, .used < 32)
    }

    mtd update(symbol: u32)
    {
        // AV1 §9.2.9 updates all forward cumulative probabilities except the
        // terminal 32768. The adaptation slows after 16 and 32 observations.
        let rate = 4 + (.used >> 4) + cast(u32, .symbols > 3)
        for index in symbol
        {
            .bounds[index] -= .bounds[index] >> rate
        }

        for index in symbol until .symbols - 1
        {
            .bounds[index] += (32768_u16 - .bounds[index]) >> rate
        }

        .used += cast(u32, .used < 32)
    }
}

const PartitionContextCount = 4_u32

struct TileCdfs
{
    partitions:        [4 * PartitionContextCount] AdaptiveCdf
    skip:              [3] AdaptiveCdf
    lumaMode:          AdaptiveCdf
    chromaMode:        AdaptiveCdf
    lumaPaletteMode:   [7][3] AdaptiveCdf
    chromaPaletteMode: AdaptiveCdf
    lumaSize:          [7] AdaptiveCdf
    chromaSize:        [7] AdaptiveCdf
    lumaMap:           [7][5] AdaptiveCdf
    chromaMap:         [7][5] AdaptiveCdf
    lumaZero:          AdaptiveCdf
    chromaZero:        AdaptiveCdf
}

const LumaZeroCdf   = [5892_u16, 32768]
const ChromaZeroCdf = [9961_u16, 32768]

private func buildTileCdfs()->TileCdfs
{
    var result: TileCdfs
    for ctx in PartitionContextCount
    {
        result.partitions[ctx] = AdaptiveCdf.from(Partition8[ctx])
        result.partitions[PartitionContextCount + ctx]     = AdaptiveCdf.from(Partition16[ctx])
        result.partitions[2 * PartitionContextCount + ctx] = AdaptiveCdf.from(Partition32[ctx])
        result.partitions[3 * PartitionContextCount + ctx] = AdaptiveCdf.from(Partition64[ctx])
    }

    for ctx in 3
    {
        result.skip[ctx] = AdaptiveCdf.from(SkipCdf[ctx])
    }

    result.lumaMode          = AdaptiveCdf.from(DcModeCdf)
    result.chromaMode        = AdaptiveCdf.from(DcChromaModeCdf)
    result.chromaPaletteMode = AdaptiveCdf.from(PaletteChromaModeCdf)
    result.lumaZero          = AdaptiveCdf.from(LumaZeroCdf)
    result.chromaZero        = AdaptiveCdf.from(ChromaZeroCdf)
    for size in 7
    {
        result.lumaSize[size]   = AdaptiveCdf.from(PaletteSizeCdf[size])
        result.chromaSize[size] = AdaptiveCdf.from(PaletteChromaSizeCdf[size])
        for ctx in 3
        {
            result.lumaPaletteMode[size][ctx] = AdaptiveCdf.from(PaletteModeCdf[size][ctx])
        }

        for ctx in 5
        {
            result.lumaMap[size][ctx]   = AdaptiveCdf.from(PaletteColorCdf[size][ctx][0 until size + 2])
            result.chromaMap[size][ctx] = AdaptiveCdf.from(PaletteChromaColorCdf[size][ctx][0 until size + 2])
        }
    }

    return result
}

const InitialTileCdfs: TileCdfs = #run buildTileCdfs()

impl SymbolWriter
{
    #[Swag.Inline]
    mtd writeModel!{Adaptive: bool}(symbol: u32, fixed: [..] const u16, model: *AdaptiveCdf)
        where ends .pending
    {
        #static if Adaptive
        {
            .writeSymbol(symbol, model.bounds[0 until model.symbols])
            model.update(symbol)
        }
        else
        {
            .writeSymbol(symbol, fixed)
        }
    }
}

impl SymbolWriter
{
    #[Swag.Inline]
    mtd writeAdaptiveMap(symbol: u32, model: *AdaptiveCdf)
        where ends .pending
    {
        .writeSymbol(symbol, model.bounds[0 until model.symbols])
        model.updateMap(symbol, Slice.loadAt!{Math.Simd.U16x8}(model.bounds))
    }
}
