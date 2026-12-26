//! Format: Nikon legacy compressed NEF strips.
//! Supported: 12- and 14-bit CFA mosaics with a Nikon linearization table and optional split row.
//! Role: Expands predictive Huffman-coded samples and applies the stored linearization.

#global #[Swag.StrictSafety]
#global namespace Raw

using Swag, Core, Core.Errors

// Each Nikon codebook stores counts by code length (1 through 10), then the difference symbols.
// A symbol's low nibble gives the difference width and its high nibble gives the implicit bits.
private const NikonCodebooks: [6][25] u8 = [
    [0, 1, 5, 1, 1, 1, 1, 1, 1, 2, 5, 4, 3, 6, 2, 7, 1, 0, 8, 9, 11, 10, 12, 0, 0],
    [0, 1, 5, 1, 1, 1, 1, 1, 1, 2, 0x39, 0x5A, 0x38, 0x27, 0x16, 5, 4, 3, 2, 1, 0, 11, 12, 12, 0],
    [0, 1, 4, 2, 3, 1, 2, 0, 0, 0, 5, 4, 6, 3, 7, 2, 8, 1, 9, 0, 10, 11, 12, 0, 0],
    [0, 1, 4, 3, 1, 1, 1, 1, 1, 2, 5, 6, 4, 7, 8, 3, 9, 2, 1, 0, 10, 11, 12, 13, 14],
    [0, 1, 5, 1, 1, 1, 1, 1, 1, 2, 8, 0x5C, 0x4B, 0x3A, 0x29, 7, 6, 5, 4, 3, 2, 1, 0, 13, 14],
    [0, 1, 4, 2, 2, 3, 1, 2, 0, 0, 7, 6, 8, 5, 9, 4, 10, 3, 11, 12, 2, 0, 1, 13, 14]]

private const NikonLookahead   = 12_u32
private const NikonSplitMargin = 16_s32
private const CompleteDelta    = 32_u32

private struct NikonLookup
{
    entries: [1 << NikonLookahead] u32
}

#[Swag.Inline]
private func nikonDelta(code, width, implicit: u32)->s32
{
    if not width
    {
        return 0
    }

    let magnitude = (((code << 1) + 1) << implicit) >> 1
    let negative  = magnitude < 1_u32 << (width - 1)
    let bias      = (1_u32 << width) - (implicit ? 0_u32 : 1_u32)
    return cast(s32, magnitude) - (negative ? cast(s32, bias) : 0_s32)
}

private func buildNikonLookup(table: *NikonLookup, codebook: u32)
{
    let definition = NikonCodebooks[codebook][0 to]
    var code, symbolIndex: u32
    for width in 1_u32 to 10
    {
        let count = cast(u32, definition[width - 1])
        let extra = NikonLookahead - width
        for index in count
        {
            let first    = (code + index) << extra
            let symbol   = cast(u32, definition[10 + symbolIndex])
            let bits     = symbol & 15
            let implied  = symbol >> 4
            let residual = bits - implied
            symbolIndex += 1

            if residual <= extra
            {
                let fill = extra - residual
                for amplitude in 1_u32 << residual
                {
                    let delta     = nikonDelta(amplitude, bits, implied)
                    let deltaBits = cast(u32, delta & 0xFFFF_s32)
                    let value     = (deltaBits << 16) | CompleteDelta | (width + residual)
                    let start     = first + (amplitude << fill)
                    for entry in 1_u32 << fill
                    {
                        table.entries[start + entry] = value
                    }
                }
            }
            else
            {
                let value = (symbol << 8) | width
                for entry in 1_u32 << extra
                {
                    table.entries[first + entry] = value
                }
            }
        }

        code = (code + count) << 1
    }
}

private struct NikonBits
{
    bytes: [..] const u8
    next:  u64
    bits:  u64     // The next unread bit is at the most significant end.
    left:  u32
}

private impl NikonBits
{
    #[Swag.Inline]
    mtd fill(need: u32)
    {
        if .left >= need
        {
            return
        }

        if .bytes.count - .next >= 8
        {
            .bits |= (Math.readBigEndian!{u64}(.bytes, .next) & 0xFFFF_FFFF_FFFF_0000_u64) >> .left
            .left += 48
            .next += 6
            return
        }

        while .left < need and .next < .bytes.count
        {
            .bits |= cast(u64, .bytes[.next]) << (56 - .left)
            .left += 8
            .next += 1
        }
    }

    #[Swag.Inline]
    mtd difference(table: *const NikonLookup)->s32 fail
    {
        .fill(NikonLookahead)
        let prefix = cast(u32, .bits >> (64 - NikonLookahead))
        let entry  = table.entries[prefix]
        let width  = entry & 31
        if not width or width > .left
        {
            fail InvalidFormatError{"Nikon sensor Huffman code is invalid or truncated"}
        }

        .bits <<= #wrap width
        .left -= width
        if entry & CompleteDelta
        {
            return cast #wrap(s32, entry) >> 16
        }

        let symbol   = (entry >> 8) & 255
        let bits     = symbol & 15
        let implied  = symbol >> 4
        let residual = bits - implied
        .fill(residual)
        if residual > .left
        {
            fail InvalidFormatError{"Nikon sensor Huffman difference is truncated"}
        }

        let amplitude = cast(u32, .bits >> (64 - residual))
        .bits <<= #wrap residual
        .left -= residual
        return nikonDelta(amplitude, bits, implied)
    }
}

private struct NikonCurve
{
    values:     Array!{u16}
    predictors: [4] s32
    table:      u32
    maxCode:    s32
    split:      u32
}

private func parseNikonCurve(metadata: [..] const u8, bits: u32, littleEndian: bool)->NikonCurve fail
{
    if metadata.count < 2
    {
        fail InvalidFormatError{"Nikon sensor linearization header is truncated"}
    }

    let major = metadata[0]
    let minor = metadata[1]
    let start = major == 0x49 or minor == 0x58 ? 2112_u64 : 2_u64
    let exact = major == 0x46
    if metadata.count < start + (exact ? 8_u64 : 10_u64)
    {
        fail InvalidFormatError{"Nikon sensor predictor data is truncated"}
    }

    let nominal = 1_u32 << bits
    var result: NikonCurve
    for i in 4
    {
        result.predictors[i] = cast(s32, Tiff.rd16(metadata, start + i * 2, littleEndian))
    }

    result.table   = (bits == 14 ? 3_u32 : 0_u32) + (exact ? 2_u32 : 0_u32)
    result.maxCode = cast(s32, nominal)
    if exact
    {
        return #move result
    }

    result.values.resize(nominal + 1 + 2 * cast(u32, NikonSplitMargin))
    let codes  = result.values.toSlice()
    let values = codes[cast(u32, NikonSplitMargin) to]
    for i in nominal + 1
    {
        values[i] = cast(u16, i)
    }

    let positions = start + 10
    let count     = Tiff.rd16(metadata, positions - 2, littleEndian)
    if not count or count > nominal + 1 or cast(u64, count) * 2 > metadata.count - positions
    {
        fail InvalidFormatError{"Nikon sensor linearization table is truncated"}
    }

    if major == 0x44 and (minor == 0x20 or minor == 0x40)
    {
        let span = minor == 0x40 ? nominal / 4 : nominal
        if count < 2 or span % (count - 1) or metadata.count < 564
        {
            fail InvalidFormatError{"Nikon sensor curve and split-row fields are inconsistent"}
        }

        let step = span / (count - 1)
        result.split = Tiff.rd16(metadata, 562, littleEndian)
        for i in count
        {
            values[i * step] = cast(u16, Tiff.rd16(metadata.buffer + positions + cast(u64, i) * 2, littleEndian))
        }

        for segment in count - 1
        {
            let first = segment * step
            let low   = cast(u32, values[first])
            let high  = cast(u32, values[first + step])
            for i in 1_u32 until step
            {
                values[first + i] = cast(u16, (low * (step - i) + high * i) / step)
            }
        }

        result.maxCode = cast(s32, span)
    }
    else
    {
        for i in count
        {
            values[i] = cast(u16, Tiff.rd16(metadata.buffer + positions + cast(u64, i) * 2, littleEndian))
        }

        result.maxCode = cast(s32, count)
    }

    // A split row can produce sixteen codes past either end of the sensor range.
    for index in cast(u32, NikonSplitMargin)
    {
        codes[index] = values[0]
        values[nominal + 1 + index] = values[nominal]
    }

    return #move result
}

private func decodeNikonHuffmanRows!{ApplyCurve: bool}(samples: [..] u16, bytes: [..] const u8, width, height: u32, curve: *NikonCurve) fail
{
    var entropy = NikonBits{bytes: bytes}
    var first, second: NikonLookup
    buildNikonLookup(ref first, curve.table)
    var table = ref first
    let split = curve.split
    #static if ApplyCurve
    {
        if split and split < height
        {
            buildNikonLookup(ref second, curve.table + 1)
        }
    }

    var minimum = 0_s32
    var limit   = curve.maxCode
    let values  = curve.values.toSlice()
    for y in height
    {
        if Swag.isCancelled()
        {
            fail NikonDecodeCancelledError{"Nikon sensor decoding was cancelled"}
        }

        #static if ApplyCurve
        {
            if split and y == split
            {
                table   = ref second
                minimum = -NikonSplitMargin
                limit   += NikonSplitMargin
            }
        }

        let phase = (y & 1) * 2
        var left  = curve.predictors[phase] + try entropy.difference(table)
        var right = curve.predictors[phase + 1] + try entropy.difference(table)
        curve.predictors[phase]     = left
        curve.predictors[phase + 1] = right
        let start  = cast(u64, y) * width
        let output = samples[start until start + width]
        for column in width / 2
        {
            if column
            {
                left  += try entropy.difference(table)
                right += try entropy.difference(table)
            }

            #static if ApplyCurve
            {
                if left < minimum or left >= limit or right < minimum or right >= limit
                {
                    fail InvalidFormatError{"Nikon sensor predictor is outside the linearization range"}
                }

                output[column * 2]     = values[cast #bit(u32, left + NikonSplitMargin)]
                output[column * 2 + 1] = values[cast #bit(u32, right + NikonSplitMargin)]
            }
            else
            {
                // Both unscaled predictors must fit the nominal unsigned sample bits.
                if cast #bit(u32, left | right) >= cast(u32, limit)
                {
                    fail InvalidFormatError{"Nikon sensor predictor is outside its sample precision"}
                }

                output[column * 2]     = cast(u16, left)
                output[column * 2 + 1] = cast(u16, right)
            }
        }
    }
}

internal func decodeNikonHuffman(samples: [..] u16, bytes, metadata: [..] const u8, width, height, bits: u32, littleEndian: bool) fail
{
    var curve = try parseNikonCurve(metadata, bits, littleEndian)
    if curve.values.isEmpty()
    {
        try decodeNikonHuffmanRows!{false}(samples, bytes, width, height, ref curve)
    }
    else
    {
        try decodeNikonHuffmanRows!{true}(samples, bytes, width, height, ref curve)
    }
}
