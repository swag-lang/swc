#global #[Swag.StrictSafety]

//! Format: Pentax PEF predictive Huffman strips.
//! Role: Expands the camera's stored Bayer samples using the codebook in its AOC note.

#global namespace Raw

using Swag, Core, Core.Errors

private const PentaxPrefixBits = 12_u32
private const PentaxComplete   = 32_u32

private alias PentaxLookup = [1 << 13] u32

private func buildPentaxLookup!{Lookahead: u32}(table: *PentaxLookup, bytes: [..] const u8, littleEndian: bool) fail
{
    const HeaderSize = 14_u32
    if bytes.count < HeaderSize
    {
        fail InvalidFormatError{"Pentax PEF Huffman table header is truncated"}
    }

    let symbols = (cast(u32, Tiff.rd16(bytes.buffer, littleEndian)) + 12) & 15
    if not symbols or bytes.count < HeaderSize + 3 * symbols
    {
        fail InvalidFormatError{"Pentax PEF Huffman table is truncated"}
    }

    for symbol in symbols
    {
        let prefix = cast(u32, Tiff.rd16(bytes.buffer + HeaderSize + 2 * symbol, littleEndian)) << (Lookahead - PentaxPrefixBits)
        let length = cast(u32, bytes[HeaderSize + 2 * symbols + symbol])
        if not length or length > PentaxPrefixBits
        {
            fail InvalidFormatError{"Pentax PEF Huffman prefix length is out of range"}
        }

        let extra = Lookahead - length
        let span  = 1_u32 << extra
        if prefix >= 1_u32 << Lookahead or (prefix & (span - 1))
        {
            fail InvalidFormatError{"Pentax PEF Huffman prefix is out of range or misaligned"}
        }

        if symbol <= extra
        {
            let suffix = extra - symbol
            for amplitude in 1_u32 << symbol
            {
                let delta  = pentaxDifference(amplitude, symbol)
                let packed = (cast(u32, delta & 65535) << 16) | PentaxComplete | (length + symbol)
                let first  = prefix + (amplitude << suffix)
                try setPentaxLookup(table, first, 1_u32 << suffix, packed)
            }
        }
        else
        {
            try setPentaxLookup(table, prefix, span, (symbol << 8) | length)
        }
    }
}

private func setPentaxLookup(table: *PentaxLookup, first, count, value: u32) fail
{
    for index in first until first + count
    {
        if (deref table)[index]
        {
            fail InvalidFormatError{"Pentax PEF Huffman prefixes overlap"}
        }

        (deref table)[index] = value
    }
}

#[Swag.Inline]
private func pentaxDifference(amplitude, width: u32)->s32
{
    if width and amplitude < 1_u32 << (width - 1)
    {
        return cast(s32, amplitude) - cast(s32, (1_u32 << width) - 1)
    }

    return cast(s32, amplitude)
}

private struct PentaxBits
{
    bytes: [..] const u8
    bits:  u64     // Available bits occupy the high end. The unused low bits are zero.
    next:  u64
    count: u32
}

private impl PentaxBits
{
    #[Swag.Inline]
    mtd refill(need: u32)
    {
        if .count >= need
        {
            return
        }

        if .bytes.count - .next >= 8
        {
            let word = Slice.loadAt!{u64}(.bytes, .next)
            .bits  |= (Math.bigEndianToNative(word) & 0xFFFF_FFFF_FFFF_0000_u64) >> .count
            .next  += 6
            .count += 48
            return
        }

        while .count < need and .next < .bytes.count
        {
            .bits  |= cast(u64, .bytes[.next]) << (56 - .count)
            .next  += 1
            .count += 8
        }
    }

    #[Swag.Inline]
    mtd difference!{Lookahead: u32}(table: *const PentaxLookup)->s32 fail
    {
        .refill(Lookahead)
        let entry = (deref table)[.bits >> (64 - Lookahead)]
        let used  = entry & 31
        if not used or used > .count
        {
            fail InvalidFormatError{"Pentax PEF Huffman code is invalid or truncated"}
        }

        .bits  <<= #wrap used
        .count -= used
        if entry & PentaxComplete
        {
            return cast #bit(s32, entry) >> 16
        }

        let width = entry >> 8
        .refill(width)
        if width > .count
        {
            fail InvalidFormatError{"Pentax PEF Huffman difference is truncated"}
        }

        let amplitude = cast(u32, .bits >> (64 - width))
        .bits  <<= #wrap width
        .count -= width
        return pentaxDifference(amplitude, width)
    }
}

private func unpackPentaxEntropy!{Lookahead: u32}(bytes, codebook: [..] const u8, littleEndian: bool, width, height, bits: u32, target: [..] u16) fail
{
    var table: PentaxLookup
    try buildPentaxLookup!{Lookahead}(ref table, codebook, littleEndian)
    var source = PentaxBits{bytes: bytes}
    var previous: [2][2] s32
    let limit  = 1_u32 << bits
    for row in height
    {
        if Swag.isCancelled()
        {
            fail PentaxDecodeCancelledError{"Pentax PEF decoding was cancelled"}
        }

        let parity = row & 1
        var first  = previous[parity][0] + try source.difference!{Lookahead}(ref table)
        var second = previous[parity][1] + try source.difference!{Lookahead}(ref table)
        if cast #bit(u32, first | second) >= limit
        {
            fail InvalidFormatError{"Pentax PEF sample exceeds its recorded precision"}
        }

        previous[parity] = [first, second]
        let line = target[cast(u64, row) * width until cast(u64, row + 1) * width]
        line[0] = cast(u16, first)
        line[1] = cast(u16, second)
        for pair in 1 until width / 2
        {
            first  += try source.difference!{Lookahead}(ref table)
            second += try source.difference!{Lookahead}(ref table)
            if cast #bit(u32, first | second) >= limit
            {
                fail InvalidFormatError{"Pentax PEF sample exceeds its recorded precision"}
            }

            line[2 * pair]     = cast(u16, first)
            line[2 * pair + 1] = cast(u16, second)
        }

        if width & 1
        {
            first += try source.difference!{Lookahead}(ref table)
            if cast #bit(u32, first) >= limit
            {
                fail InvalidFormatError{"Pentax PEF sample exceeds its recorded precision"}
            }

            line[width - 1] = cast(u16, first)
        }
    }
}

internal func unpackPentaxHuffman(bytes, codebook: [..] const u8, littleEndian: bool, width, height, bits: u32, target: [..] u16) fail
{
    // The wider lookahead also resolves the common seven-bit differences in 14-bit captures.
    if bits == 14
    {
        try unpackPentaxEntropy!{13}(bytes, codebook, littleEndian, width, height, bits, target)
    }
    else
    {
        try unpackPentaxEntropy!{12}(bytes, codebook, littleEndian, width, height, bits, target)
    }
}
