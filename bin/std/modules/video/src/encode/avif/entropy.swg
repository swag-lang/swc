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
        store(.bounds, values + changes)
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

struct TileCdfs
{
    partitions:        [4][4] AdaptiveCdf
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
    for ctx in 4
    {
        result.partitions[0][ctx] = AdaptiveCdf.from(Partition8[ctx])
        result.partitions[1][ctx] = AdaptiveCdf.from(Partition16[ctx])
        result.partitions[2][ctx] = AdaptiveCdf.from(Partition32[ctx])
        result.partitions[3][ctx] = AdaptiveCdf.from(Partition64[ctx])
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

impl SymbolReader
{
    #[Swag.Inline]
    mtd readModel!{Adaptive: bool}(fixed: [..] const u16, model: *AdaptiveCdf)->u32 fail
    {
        #static if Adaptive
        {
            return try .readAdaptive(model)
        }
        else
        {
            return try .readSymbol(fixed)
        }
    }
}

impl SymbolReader
{
    #[Swag.Inline]
    mtd readAdaptive(model: *AdaptiveCdf)->u32 fail
    {
        let decoded = try .readSymbol(model.bounds[0 until model.symbols])
        model.update(decoded)
        return decoded
    }
}

impl SymbolWriter
{
    #[Swag.Inline]
    mtd writeAdaptiveMap(symbol: u32, model: *AdaptiveCdf)
    {
        .writeSymbol(symbol, model.bounds[0 until model.symbols])
        model.updateMap(symbol, Math.Simd.load(model.bounds))
    }
}

impl SymbolReader
{
    #[Swag.Inline]
    mtd readAdaptiveMap(model: *AdaptiveCdf, offsets: *const ([8] u16))->u32 fail
    {
        using Math.Simd
        let cdf     = load(model.bounds)
        let unit    = splat(cast(u16, .width & 0xFF00))
        let factors = ((splat(32768_u16) - cdf) >> 6) << 7
        let limits  = mulHigh(unit, factors) + load(deref offsets)
        let value   = splat(cast(u16, .code >> 48))
        let symbol  = Math.trailingZeros(bitmask(value >= limits))
        let bounds  = cast #bit([8] u16, limits)
        let lower   = cast(u32, bounds[symbol])
        let upper   = symbol ? cast(u32, bounds[symbol - 1]) : .width
        try .normalize(lower, upper - lower)
        model.updateMap(symbol, cdf)
        return symbol
    }
}
