//! Format: H.264/AVC decoder component.
//! Supported: Progressive and interlaced 8-, 9- and 10-bit monochrome, 4:2:0, 4:2:2, and 4:4:4 Baseline, Main, High, High 10, High 4:2:2, and High 4:4:4 Predictive streams with CAVLC/CABAC, I/P/B slices, weighted prediction, cropping, reordering, and deblocking.
//! Not supported: Interlaced separate colour planes, interlaced slice groups, bit depths above 10, planes of different depths, SP and SI slices, the added layers and views of scalable and multiview streams, and lossless separate colour planes.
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

// The residual reader keeps its bit position in a local and writes it back once per block, so the
// codes of a block cost no round trip through the reader. A position may run past the end of the
// payload in between: the bits read there are zeros, and [[BitReader.commit]] records the overrun.

// Returns the sixteen bits at bit `position` of a payload near its end, zeros past it.
#[Swag.NoInline]
private func peekTail(data: [*] const u8, size, position: u64)->u32
{
    let byteIndex = position >> 3
    var result    = 0_u32
    for offset in 3_u64
    {
        result <<= 8
        if byteIndex + offset < size
        {
            result |= cast(u32, data[byteIndex + offset])
        }
    }

    return (result >> cast(u32, (8 - (position & 7)))) & 0xFFFF
}

// Returns the sixteen bits at bit `position` of a payload of `size` bytes, zeros past its end.
#[Swag.Inline]
private func peekAt(data: [*] const u8, size, position: u64)->u32
{
    let byteIndex = position >> 3
    if byteIndex + 4 <= size
    {
        let packed = Math.bigEndianToNative(cast([*] const u32, data + byteIndex)[0])
        return (packed >> cast(u32, (16 - (position & 7)))) & 0xFFFF
    }

    return peekTail(data, size, position)
}

// Returns the coefficient token leaf of syntax table `table` for the lookahead `peek`.
#[Swag.Inline]
private func coeffTokenLeaf(table, peek: u32)->u16
{
    var leaf = CoeffTokens.primary[table * 256 + (peek >> 8)]
    if leaf & VlcSubtable
    {
        let width  = cast(u32, ((leaf >> 9) & 15))
        let suffix = (peek & 255) >> (8 - width)
        leaf = CoeffTokens.tails[cast(u32, (leaf & 0x1FF)) + suffix]
    }

    return leaf
}

// Reads one coefficient token of syntax table `table`, or returns 68 when no code matches.
func matchCoeffToken(bits: *BitReader, table: u64)->u64
{
    let leaf = coeffTokenLeaf(cast(u32, table), bits.peek16())
    if not leaf
    {
        return 68
    }

    bits.skip(cast(u32, (leaf >> 8)))
    return cast(u64, ((leaf & 255) - 1))
}

// Reads the level code whose unary prefix or suffix does not fit the sixteen-bit lookahead.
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
func residualCavlc!{MaxCoeffs: u32, C}(bits: *BitReader, nC: s32, coeffs: [*] C)->u32 fail
{
    Swag.memset(coeffs, 0, cast(u64, MaxCoeffs) * #sizeof(C))

    // The position is written back on every way out, a failure included.
    let data = unwrap bits.data
    let size = bits.size
    var pos  = bits.bitPos

    // coeff_token: total coefficients and trailing ones. A leaf packs the consumed bit count
    // above the symbol plus one, and no code maps to an empty leaf.
    var leaf: u16
    if MaxCoeffs == 8
    {
        leaf = Chroma422Tokens[peekAt(data, size, pos) >> 3]
    }
    else if nC == -1
    {
        leaf = ChromaTokens[peekAt(data, size, pos) >> 8]
    }
    else
    {
        var table = 3_u32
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

        leaf = coeffTokenLeaf(table, peekAt(data, size, pos))
    }

    if not leaf
    {
        bits.commit(pos)
        fail InvalidFormatError{"H.264 coefficient token does not decode"}
    }

    pos += cast(u64, leaf >> 8)
    let token        = cast(u32, (leaf & 255)) - 1
    let totalCoeff   = token >> 2
    let trailingOnes = token & 3
    if totalCoeff > MaxCoeffs
    {
        bits.commit(pos)
        fail InvalidFormatError{"H.264 block declares more coefficients than it can hold"}
    }

    if totalCoeff == 0
    {
        bits.commit(pos)
        return 0
    }

    // Levels, most significant coefficient first. The signs of the trailing ones come out of
    // one lookahead.
    var levels: [16] s32
    let signs = peekAt(data, size, pos)
    for index in cast(u64, trailingOnes)
    {
        levels[index] = 1 - cast(s32, ((signs >> (14 - cast(u32, index))) & 2))
    }

    pos += cast(u64, trailingOnes)

    var suffixLength = totalCoeff > 10 and trailingOnes < 3 ? 1_u32 : 0_u32
    for index in cast(u64, trailingOnes) until cast(u64, totalCoeff)
    {
        let peek   = peekAt(data, size, pos)
        let prefix = Swag.leadingZeros(peek) - 16
        var levelCode: s32
        if prefix < 10
        {
            // Prefixes below ten and suffixes up to six fit in the lookahead.
            // The extracted value still holds the unary stop bit above the suffix.
            let width         = prefix + 1 + suffixLength
            let stopAndSuffix = cast(s32, (peek >> (16 - width)))
            pos       += cast(u64, width)
            levelCode = stopAndSuffix + ((cast(s32, prefix) - 1) << suffixLength)
        }
        else
        {
            bits.commit(pos)
            levelCode = try readLongLevelCode(bits, prefix, suffixLength)
            pos       = bits.bitPos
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
        let peek = peekAt(data, size, pos)
        if MaxCoeffs == 8
        {
            leaf = Chroma422Zeros[(totalCoeff - 1) * 32 + (peek >> 11)]
        }
        else if nC == -1
        {
            leaf = ChromaTotalZeros[(totalCoeff - 1) * 8 + (peek >> 13)]
        }
        else
        {
            leaf = totalCoeff == 1 ? FirstTotalZeros[peek >> 7] :
                   OtherTotalZeros[(totalCoeff - 2) * 64 + (peek >> 10)]
        }

        if not leaf
        {
            bits.commit(pos)
            fail InvalidFormatError{"H.264 zero count does not decode"}
        }

        pos        += cast(u64, leaf >> 8)
        totalZeros = cast(u32, (leaf & 255)) - 1
    }

    // Placement from the highest scan position down, decoding the zero run before each
    // coefficient except the lowest one.
    var position  = totalCoeff + totalZeros - 1
    var zerosLeft = totalZeros
    for index in cast(u64, totalCoeff)
    {
        if position >= MaxCoeffs
        {
            bits.commit(pos)
            fail InvalidFormatError{"H.264 coefficient runs place a coefficient out of range"}
        }

        coeffs[position] = clampLevel!{C}(levels[index])

        if index + 1 == cast(u64, totalCoeff)
        {
            break
        }

        var run = 0_u32
        if zerosLeft > 0
        {
            let peek = peekAt(data, size, pos)
            leaf = zerosLeft <= 6 ? ShortRuns[(zerosLeft - 1) * 8 + (peek >> 13)] :
                   LongRuns[peek >> 5]
            if not leaf
            {
                bits.commit(pos)
                fail InvalidFormatError{"H.264 coefficient run does not decode"}
            }

            pos += cast(u64, leaf >> 8)
            run = cast(u32, (leaf & 255)) - 1
        }

        if run > zerosLeft
        {
            bits.commit(pos)
            fail InvalidFormatError{"H.264 coefficient run exceeds the remaining zeros"}
        }

        zerosLeft -= run
        if position < run + 1
        {
            bits.commit(pos)
            fail InvalidFormatError{"H.264 coefficient runs place a coefficient out of range"}
        }

        position -= run + 1
    }

    bits.commit(pos)
    if bits.overran
    {
        fail InvalidFormatError{"H.264 residual block is truncated"}
    }

    return totalCoeff
}
