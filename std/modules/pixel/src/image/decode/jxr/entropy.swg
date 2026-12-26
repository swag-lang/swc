#global #[Swag.StrictSafety]

//! Adaptive coefficient coding in JPEG XR (ITU-T T.832 clauses 8.7 and 8.8–8.12).
#global namespace Jxr

using Swag, Core

internal struct VlcCode
{
    bits: u16
    size: u8
}

internal func compileVlc!{Width: u32}(codes: [..] const VlcCode)->[1 << Width]u8
{
    var result: #returntype
    for code, symbol in codes
    {
        let count = 1_u32 << (Width - code.size)
        let start = cast(u32, code.bits) << (Width - code.size)
        let entry = cast(u8, (symbol << 4) | code.size)
        for suffix in count
        {
            result[start + suffix] = entry
        }
    }

    return result
}

internal func compileVlcSet!{Width: u32, Tables: u32, Symbols: u32}(codes: [..] const ([Symbols]VlcCode))->[Tables][1 << Width]u8
{
    var result: #returntype
    for index in Tables
    {
        result[index] = compileVlc!{Width}(codes[index])
    }

    return result
}

#[Swag.Inline]
internal func readVlc!{Width: u32}(input: *BitInput, table: [..] const u8)->u32
{
    let prefix = input.lookahead(Width)
    let entry  = table[prefix]
    let size   = cast(u32, entry & 15)
    if not size or size > input.pending
    {
        input.truncated = true
        return 0
    }

    input.pending -= size
    return entry >> 4
}

private const MagnitudeCodes: [2] [7] VlcCode = [
    [{bits: 1, size: 2}, {bits: 2, size: 2}, {bits: 3, size: 2}, {bits: 1, size: 3}, {bits: 1, size: 4}, {bits: 0, size: 5}, {bits: 1, size: 5}],
    [{bits: 1, size: 1}, {bits: 1, size: 2}, {bits: 1, size: 3}, {bits: 1, size: 4}, {bits: 1, size: 5}, {bits: 0, size: 6}, {bits: 1, size: 6}]]
private const MagnitudeDelta: [7] s32     = [1, 0, -1, -1, -1, -1, -1]
private const MagnitudeBase:  [6] u32     = [2, 3, 4, 6, 10, 14]
private const MagnitudeBits:  [6] u32     = [0, 0, 1, 2, 2, 2]
private const DcPatternCodes: [8] VlcCode = [{bits: 2, size: 2}, {bits: 1, size: 3}, {bits: 1, size: 5}, {bits: 1, size: 4}, {bits: 3, size: 2}, {bits: 2, size: 3}, {bits: 0, size: 5}, {bits: 3, size: 3}]

private const MagnitudeLookup = #run compileVlcSet!{6, 2, 7}(MagnitudeCodes)
private const DcPatternLookup = #run compileVlc!{5}(DcPatternCodes)

private func magnitudeSymbolMap()->[18]u8
{
    var result: #returntype
    for base, symbol in MagnitudeBase
    {
        for value in base until base + (1_u32 << MagnitudeBits[symbol])
        {
            result[value] = cast(u8, symbol)
        }
    }

    return result
}

private const MagnitudeSymbols = #run magnitudeSymbolMap()

internal struct BinaryVlc
{
    table: u32
    score: s32
}

internal impl BinaryVlc
{
    mtd adapt()
    {
        if (.score < -8 and .table == 1) or (.score > 8 and .table == 0)
        {
            .table ^= 1
            .score = 0
        }
        else
        {
            .score = Math.clamp(.score, -64, 64)
        }
    }

    mtd magnitude(input: *BitInput)->u32
    {
        let symbol = readVlc!{6}(input, MagnitudeLookup[.table])
        .score += MagnitudeDelta[symbol]
        if symbol < 6
        {
            return MagnitudeBase[symbol] + (input.entropy(MagnitudeBits[symbol]))
        }

        var bits = (input.entropy(4)) + 4
        if bits == 19
        {
            bits += input.entropy(2)
            if bits == 22
            {
                bits += input.entropy(3)
            }
        }

        return 2 + (1_u32 << bits) + (input.entropy(bits))
    }

    mtd writeMagnitude(output: *BitOutput, value: u32)
        where ends any ConcatBuffer.firstBucket
    {
        let symbol = value < MagnitudeSymbols.count ? MagnitudeSymbols[value] : 6_u8
        let code   = MagnitudeCodes[.table][symbol]
        .score += MagnitudeDelta[symbol]
        if symbol < 6
        {
            output.codeWithSuffix(code, value - MagnitudeBase[symbol], MagnitudeBits[symbol])
            return
        }

        output.code(code)
        let bits = 31 - Swag.leadingZeros(value - 2)
        output.put(Math.min(bits - 4, 15_u32), 4)
        if bits >= 19
        {
            output.put(Math.min(bits - 19, 3_u32), 2)
            if bits >= 22
            {
                output.put(bits - 22, 3)
            }
        }

        output.put(value - 2 - (1_u32 << bits), bits)
    }
}

internal struct CoefficientModel
{
    bits:  [2] u32
    state: [2] s32
}

internal impl CoefficientModel
{
    mtd reset(band: u32)
    {
        let bits = (2 - band) * 4
        .bits  = [bits, bits]
        .state = [0_s32, 0]
    }

    mtd update(band: u32, context: *const PlaneHeader, count: [2] u32)
    {
        const LumaWeights:       [3] u32      = [240, 12, 1]
        const SubsampledWeights: [2] [3] u32  = [[120, 37, 2], [120, 18, 1]]
        const ChromaWeights:     [3] [16] u32 = [
            [0, 240, 120, 80, 60, 48, 40, 34, 30, 27, 24, 22, 20, 18, 17, 16],
            [0, 12, 6, 4, 3, 2, 2, 2, 2, 1, 1, 1, 1, 1, 1, 1],
            [0, 16, 8, 5, 4, 3, 3, 2, 2, 2, 2, 1, 1, 1, 1, 1]]
        let isSubsampled    = context.model == .Yuv420 or context.model == .Yuv422
        let weight          = isSubsampled ? SubsampledWeights[context.model == .Yuv420 ? 0 : 1][band] : ChromaWeights[band][context.channels - 1]
        let chroma          = count[1] * weight
        let values: [2] u32 = [count[0] * LumaWeights[band], band == 2 and not isSubsampled ? chroma >> 4 : chroma]
        for index in (context.channels == 1 ? 1 : 2)
        {
            let drift = (cast(s32, values[index]) - 70) >> 2
            if drift <= -8
            {
                let next = .state[index] + Math.max(drift + 4, -16)
                if next < -8 and .bits[index]
                {
                    .bits[index]  -= 1
                    .state[index] = 0
                }
                else
                {
                    .state[index] = Math.max(next, -8)
                }
            }
            else if drift >= 8
            {
                let next = .state[index] + Math.min(drift - 4, 15)
                if next > 8 and .bits[index] < 15
                {
                    .bits[index]  += 1
                    .state[index] = 0
                }
                else
                {
                    .state[index] = Math.min(next, 8)
                }
            }
        }
    }
}

internal struct DcContext
{
    model:  CoefficientModel
    levels: [2] BinaryVlc
}

internal impl DcContext
{
    mtd reset()
    {
        .model.reset(0)
        .levels = [{table: 0, score: 0}, {table: 0, score: 0}]
    }

    mtd decode(input: *BitInput, plane: *const PlaneHeader, output: *[16] s64, adapt: bool)
    {
        let joint   = plane.model == .Yuv420 or plane.model == .Yuv422 or plane.model == .Yuv444
        let pattern = joint ? readVlc!{5}(input, DcPatternLookup) : 0_u32
        var count: [2] u32
        for component in plane.channels
        {
            let group   = component ? 1_u32 : 0_u32
            let nonzero = joint ? ((pattern >> (2 - cast(u32, component))) & 1) != 0 : input.entropyFlag()
            var magnitude: u64
            if nonzero
            {
                let table = joint ? group : 0_u32
                magnitude    = (.levels[table].magnitude(input)) - 1
                count[group] += 1
            }

            let bits  = .model.bits[group]
            let value = cast(s64, (cast(u64, magnitude) << bits) | (input.entropy(bits)))
            (deref output)[component] = value and (input.entropyFlag()) ? -value : value
        }

        .model.update(0, plane, count)
        if adapt
        {
            .levels[0].adapt()
            .levels[1].adapt()
        }
    }

    mtd encode(output: *BitOutput, plane: *const PlaneHeader, residual: *const ([16]s64), adapt: bool)
        where ends any ConcatBuffer.firstBucket
    {
        let joint = plane.channels == 3
        var pattern:   u32
        var count:     [2]u32
        var magnitude: [3]u32
        for component in plane.channels
        {
            let group = component ? 1 : 0
            let value = cast(u32, Math.abs((deref residual)[component]))
            magnitude[component] = value >> .model.bits[group]
            if magnitude[component]
            {
                pattern      |= 1_u32 << (2 - cast(u32, component))
                count[group] += 1
            }
        }

        if joint
        {
            output.code(DcPatternCodes[pattern])
        }

        for component in plane.channels
        {
            let group = component ? 1 : 0
            let high  = magnitude[component]
            if not joint
            {
                output.bit(high != 0)
            }

            if high
            {
                .levels[group].writeMagnitude(output, high + 1)
            }

            let bits  = .model.bits[group]
            let value = (deref residual)[component]
            let low   = cast(u32, Math.abs(value)) & ((1_u32 << bits) - 1)
            output.put(low, bits)
            if value
            {
                output.bit(value < 0)
            }
        }

        .model.update(0, plane, count)
        if adapt
        {
            .levels[0].adapt()
            .levels[1].adapt()
        }
    }
}
