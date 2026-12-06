//! Format: H.264/AVC decoder component.
//! Supported: Progressive 8-bit monochrome, 4:2:0, 4:2:2, and 4:4:4 Baseline, Main, High, High 4:2:2, and High 4:4:4 Predictive streams with CAVLC/CABAC, I/P/B slices, weighted prediction, cropping, reordering, and deblocking.
//! Not supported: Interlacing, bit depths above 8, slice groups, data partitioning, scalable/multiview extensions, and transform bypass outside High 4:4:4 Predictive 4:2:0.
//! Role: This file owns CAVLC residual decoding.
//
#global namespace H264
#global internal

using Core, Core.Errors

// CAVLC residual decoding, section 9.2. Coefficients come out in scan order, highest index
// first, exactly as the syntax carries them; the caller maps scan positions and dequantizes.

// A leaf packs the consumed bit count and the zero-based symbol plus one.
// A marked primary entry instead packs the suffix width and its table offset.
private const VlcSubtable = 0x8000_u16

private struct CoeffTokenLookup
{
    primary: [4 * 256] u16
    tails:   [364] u16     // Expanded entries for the long-code prefixes of the four syntax tables.
}

private const CoeffTokens = #run buildCoeffTokens()

private func buildCoeffTokens()->CoeffTokenLookup
{
    var result: CoeffTokenLookup
    var nextTail = 0_u32
    for table in 4_u64
    {
        let first = table * 256
        let codes = table * 68
        var widths: [256] u32

        // Only prefixes shared by codes longer than eight bits need a second lookup.
        for symbol in 68_u64
        {
            let length = cast(u32, CoeffTokenLen[codes + symbol])
            if length > 8
            {
                let prefix = cast(u32, CoeffTokenBits[codes + symbol]) >> (length - 8)
                widths[prefix] = Math.max(widths[prefix], length - 8)
            }
        }

        for width, prefix in widths where width
        {
            result.primary[first + prefix] = VlcSubtable | cast(u16, ((width << 9) | nextTail))
            nextTail += 1_u32 << width
        }

        for symbol in 68_u64
        {
            let length = cast(u32, CoeffTokenLen[codes + symbol])
            if not length
            {
                continue
            }

            let code = cast(u32, CoeffTokenBits[codes + symbol])
            let leaf = cast(u16, ((length << 8) | cast(u32, symbol + 1)))
            if length <= 8
            {
                let size = 1_u32 << (8 - length)
                for suffix in size
                {
                    result.primary[first + code * size + suffix] = leaf
                }
            }
            else
            {
                let prefix = code >> (length - 8)
                let width  = widths[prefix]
                let tail   = code & ((1_u32 << (length - 8)) - 1)
                let offset = cast(u32, (result.primary[first + prefix] & 0x1FF))
                let size   = 1_u32 << (8 + width - length)
                for suffix in size
                {
                    result.tails[offset + tail * size + suffix] = leaf
                }
            }
        }
    }

    Swag.require(nextTail == result.tails.count)
    return result
}

private func buildVlcLookup!{Rows: u64, Width: u64}(lengths, codes: [..] const u8)->[Rows * (1 << Width)] u16
{
    var result: #returntype
    let symbols = lengths.count / Rows
    for row in Rows
    {
        for symbol in symbols
        {
            let index  = row * symbols + symbol
            let length = cast(u64, lengths[index])
            if not length
            {
                continue
            }

            let size  = 1_u64 << cast(u32, Width - length)
            let first = (row << cast(u32, Width)) + cast(u64, codes[index]) * size
            let leaf  = cast(u16, ((length << 8) | (symbol + 1)))
            for suffix in size
            {
                result[first + suffix] = leaf
            }
        }
    }

    return result
}

private const Chroma422Tokens = #run buildVlcLookup!{1, 13}(Chroma422DcCoeffTokenLen, Chroma422DcCoeffTokenBits)
private const Chroma422Zeros  = #run buildVlcLookup!{7, 5}(Chroma422DcTotalZerosLen, Chroma422DcTotalZerosBits)

private const ChromaTokens     = #run buildVlcLookup!{1, 8}(ChromaDcCoeffTokenLen, ChromaDcCoeffTokenBits)
private const FirstTotalZeros  = #run buildVlcLookup!{1, 9}(TotalZerosLen[0 until 16], TotalZerosBits[0 until 16])
private const OtherTotalZeros  = #run buildVlcLookup!{14, 6}(TotalZerosLen[16 until 240], TotalZerosBits[16 until 240])
private const ChromaTotalZeros = #run buildVlcLookup!{3, 3}(ChromaDcTotalZerosLen, ChromaDcTotalZerosBits)
private const ShortRuns        = #run buildVlcLookup!{6, 3}(RunBeforeLen[0 until 96], RunBeforeBits[0 until 96])
private const LongRuns         = #run buildVlcLookup!{1, 11}(RunBeforeLen[96 until 112], RunBeforeBits[96 until 112])

#[Swag.Inline]
private func readVlcLeaf(bits: *BitReader, leaf: u16, missing: u64)->u64
{
    if not leaf
    {
        return missing
    }

    bits.skip(cast(u32, (leaf >> 8)))
    return cast(u64, ((leaf & 255) - 1))
}

func matchCoeffToken(bits: *BitReader, table: u64)->u64
{
    let peek = bits.peek16()
    var leaf = CoeffTokens.primary[table * 256 + (peek >> 8)]
    if leaf & VlcSubtable
    {
        let width  = cast(u32, ((leaf >> 9) & 15))
        let suffix = (peek & 255) >> (8 - width)
        leaf = CoeffTokens.tails[cast(u32, (leaf & 0x1FF)) + suffix]
    }

    return readVlcLeaf(bits, leaf, 68)
}

#[Swag.NoInline]
private func readLongLevelCode(bits: *BitReader, startPrefix, suffixLength: u32)->s32 fail
{
    var prefix = startPrefix
    if prefix < 16
    {
        bits.skip(prefix + 1)
    }
    else
    {
        bits.skip(16)
        while bits.bit() == 0
        {
            prefix += 1
            if prefix > 31 or bits.overran
            {
                fail InvalidFormatError{"H.264 coefficient level prefix does not decode"}
            }
        }
    }

    var suffixSize = suffixLength
    if prefix == 14 and suffixLength == 0
    {
        suffixSize = 4
    }
    else if prefix >= 15
    {
        suffixSize = prefix - 3
    }

    var levelCode = cast(s32, (Math.min(15, prefix) << suffixLength))
    if suffixSize > 0
    {
        levelCode += cast(s32, bits.read(suffixSize))
    }

    if prefix >= 15 and suffixLength == 0
    {
        levelCode += 15
    }

    if prefix >= 16
    {
        levelCode += (1_s32 << (prefix - 3)) - 4096
    }

    return levelCode
}

// Decodes one CAVLC residual block into `coeffs`, filled in scan order.
//
// `nC` is the predicted nonzero count of section 9.2.1. The chroma DC tables use -1 for
// 4:2:0 and -2 for 4:2:2. Returns the number of nonzero coefficients.
func residualCavlc!{MaxCoeffs: u32}(bits: *BitReader, nC: s32, coeffs: [*] s16)->u32 fail
{
    Swag.memset(coeffs, 0, cast(u64, MaxCoeffs) * #sizeof(s16))

    // coeff_token: total coefficients and trailing ones.
    var totalCoeff   = 0_u32
    var trailingOnes = 0_u32
    if MaxCoeffs == 8
    {
        let index = readVlcLeaf(bits, Chroma422Tokens[bits.peek16() >> 3], 36)
        if index == Chroma422DcCoeffTokenLen.count
        {
            fail InvalidFormatError{"H.264 chroma DC coefficient token does not decode"}
        }

        totalCoeff   = cast(u32, (index / 4))
        trailingOnes = cast(u32, (index % 4))
    }
    else if nC == -1
    {
        let index = readVlcLeaf(bits, ChromaTokens[bits.peek16() >> 8], 20)
        if index == ChromaDcCoeffTokenLen.count
        {
            fail InvalidFormatError{"H.264 chroma DC coefficient token does not decode"}
        }

        totalCoeff   = cast(u32, (index / 4))
        trailingOnes = cast(u32, (index % 4))
    }
    else
    {
        var table = 3_u64
        if nC < 2
        {
            table = 0
        }
        else if nC < 4
        {
            table = 1
        }
        else if nC < 8
        {
            table = 2
        }

        let index = matchCoeffToken(bits, table)
        if index == 68
        {
            fail InvalidFormatError{"H.264 coefficient token does not decode"}
        }

        totalCoeff   = cast(u32, (index / 4))
        trailingOnes = cast(u32, (index % 4))
    }

    if totalCoeff > MaxCoeffs
    {
        fail InvalidFormatError{"H.264 block declares more coefficients than it can hold"}
    }

    if totalCoeff == 0
    {
        return 0
    }

    // Levels, most significant coefficient first.
    var levels: [16] s32
    for index in cast(u64, trailingOnes)
    {
        levels[index] = bits.bit() != 0 ? -1 : 1
    }

    var suffixLength = totalCoeff > 10 and trailingOnes < 3 ? 1_u32 : 0_u32
    for index in cast(u64, trailingOnes) until cast(u64, totalCoeff)
    {
        let peek   = bits.peek16()
        let prefix = Swag.leadingZeros(peek) - 16
        var levelCode: s32
        if prefix < 10
        {
            // Prefixes below ten and suffixes up to six fit in the lookahead.
            // The extracted value still holds the unary stop bit above the suffix.
            let width = prefix + 1 + suffixLength
            let stopAndSuffix = cast(s32, (peek >> (16 - width)))
            bits.skip(width)
            levelCode = stopAndSuffix + ((cast(s32, prefix) - 1) << suffixLength)
        }
        else
        {
            levelCode = try readLongLevelCode(bits, prefix, suffixLength)
        }

        if index == cast(u64, trailingOnes) and trailingOnes < 3
        {
            levelCode += 2
        }

        levels[index] = levelCode % 2 == 0 ? (levelCode + 2) >> 1 : -((levelCode + 1) >> 1)

        if suffixLength == 0
        {
            suffixLength = 1
        }

        if Math.abs(levels[index]) > (3_s32 << (suffixLength - 1)) and suffixLength < 6
        {
            suffixLength += 1
        }
    }

    // total_zeros.
    var totalZeros = 0_u32
    if totalCoeff < MaxCoeffs
    {
        if MaxCoeffs == 8
        {
            let row   = (totalCoeff - 1) * 32
            let index = readVlcLeaf(bits, Chroma422Zeros[row + (bits.peek16() >> 11)], 8)
            if index == 8
            {
                fail InvalidFormatError{"H.264 chroma DC zero count does not decode"}
            }

            totalZeros = cast(u32, index)
        }
        else if nC == -1
        {
            let row   = (totalCoeff - 1) * 8
            let index = readVlcLeaf(bits, ChromaTotalZeros[row + (bits.peek16() >> 13)], 4)
            if index == 4
            {
                fail InvalidFormatError{"H.264 chroma DC zero count does not decode"}
            }

            totalZeros = cast(u32, index)
        }
        else
        {
            let peek = bits.peek16()
            let leaf = totalCoeff == 1 ? FirstTotalZeros[peek >> 7] :
                       OtherTotalZeros[(totalCoeff - 2) * 64 + (peek >> 10)]
            let index = readVlcLeaf(bits, leaf, 16)
            if index == 16
            {
                fail InvalidFormatError{"H.264 zero count does not decode"}
            }

            totalZeros = cast(u32, index)
        }
    }

    // Placement from the highest scan position down, decoding the zero run before each
    // coefficient except the lowest one.
    var position  = totalCoeff + totalZeros - 1
    var zerosLeft = totalZeros
    for index in cast(u64, totalCoeff)
    {
        if position >= MaxCoeffs
        {
            fail InvalidFormatError{"H.264 coefficient runs place a coefficient out of range"}
        }

        coeffs[position] = cast(s16, Math.clamp(levels[index], -32768, 32767))

        if index + 1 == cast(u64, totalCoeff)
        {
            break
        }

        var run = 0_u32
        if zerosLeft > 0
        {
            let peek = bits.peek16()
            let leaf = zerosLeft <= 6 ? ShortRuns[(zerosLeft - 1) * 8 + (peek >> 13)] :
                       LongRuns[peek >> 5]
            let matched = readVlcLeaf(bits, leaf, 16)
            if matched == 16
            {
                fail InvalidFormatError{"H.264 coefficient run does not decode"}
            }

            run = cast(u32, matched)
        }

        if run > zerosLeft
        {
            fail InvalidFormatError{"H.264 coefficient run exceeds the remaining zeros"}
        }

        zerosLeft -= run
        if position < run + 1
        {
            fail InvalidFormatError{"H.264 coefficient runs place a coefficient out of range"}
        }

        position -= run + 1
    }

    if bits.overran
    {
        fail InvalidFormatError{"H.264 residual block is truncated"}
    }

    return totalCoeff
}
