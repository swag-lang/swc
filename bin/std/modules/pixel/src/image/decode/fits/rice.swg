//! Format: FITS RICE_1 tile packets.
//! Role: Expands Rice-coded modular sample differences in FITS sample byte order.

#global namespace Fits

using Swag, Core, Core.Errors

private struct RiceBits
{
    source, end: const [*] u8
    window:      u64
    available:   u32
}

private impl RiceBits
{
    #[Swag.Inline]
    mtd fill(count: u32) fail
    {
        if .available >= count
        {
            return
        }

        // Unread bits occupy the high end of the window, with zeros below.
        if .end - .source >= 4
        {
            let word = Math.bigEndianToNative(cast(const [*] u32, .source)[0])
            .window    |= cast(u64, word) << (32 - .available)
            .available += 32
            .source    += 4
            return
        }

        while .available < count
        {
            if .source == .end
            {
                fail InvalidFormatError{"FITS Rice tile is truncated"}
            }

            .window    |= cast(u64, .source[0]) << (56 - .available)
            .available += 8
            .source    += 1
        }
    }

    #[Swag.Inline]
    mtd drop(count: u32)
    {
        .window    <<= count
        .available -= count
    }

    #[Swag.Inline]
    mtd read(count: u32)->u32 fail
    {
        if not count
        {
            return 0
        }

        try .fill(count)
        let result = cast(u32, .window >> (64 - count))
        .drop(count)
        return result
    }

    #[Swag.Inline]
    mtd mapped(suffixBits, maxQuotient: u32)->u32 fail
    {
        // Count the unary zero prefix in groups, including whole empty words.
        try .fill(1)
        var prefix: u64
        while not .window
        {
            prefix     += .available
            .available = 0
            if prefix > maxQuotient
            {
                fail InvalidFormatError{"FITS Rice sample difference exceeds its coding width"}
            }

            try .fill(1)
        }

        let zeros = cast(u32, Math.leadingZeros(.window))
        prefix += zeros
        if prefix > maxQuotient
        {
            fail InvalidFormatError{"FITS Rice sample difference exceeds its coding width"}
        }

        .drop(zeros + 1)
        return (cast(u32, prefix) << suffixBits) | try .read(suffixBits)
    }
}

#[Swag.Inline]
private func(Sample, UnsignedWords: bool) riceWord(value: u32)->Sample
{
    let sample = cast #wrap(Sample, value)
    #static if UnsignedWords
    {
        // FITS encodes unsigned 16-bit values with a signed word and BZERO = 32768.
        return sample ^ 0x8000_u16
    }
    else
    {
        return Math.nativeToBigEndian(sample)
    }
}

private func(Sample, UnsignedWords: bool) decodeRiceWords(output: [*] Sample, count: u64, packet: const [..] u8, bytesPerCode, blockSize: u32) fail
{
    let codeWidth    = bytesPerCode * 8
    let selectorBits = bytesPerCode == 1 ? 3_u32 : bytesPerCode == 2 ? 4_u32 : 5_u32
    let directCode   = bytesPerCode == 1 ? 7_u32 : bytesPerCode == 2 ? 15_u32 : 26_u32
    let codeMask     = U32.Max >> (32 - codeWidth)
    var bits         = RiceBits{packet.buffer, packet.buffer + packet.count}
    var previous     = try bits.read(codeWidth)
    var cursor: u64
    while cursor < count
    {
        let blockCount = Math.min(cast(u64, blockSize), count - cursor)
        let end        = cursor + blockCount
        let code       = try bits.read(selectorBits)
        if code > directCode
        {
            fail InvalidFormatError{"FITS Rice tile uses an invalid coding selector"}
        }

        if not code
        {
            let value = riceWord!{Sample, UnsignedWords}(previous)
            for index in cursor until end
            {
                output[index] = value
            }
        }
        else
        {
            let direct = code == directCode
            let suffix = code - 1
            let limit  = codeMask >> suffix
            for index in cursor until end
            {
                let mapped = direct ? try bits.read(codeWidth) : try bits.mapped(suffix, limit)
                let delta  = (mapped >> 1) ^ (mapped & 1 ? U32.Max : 0_u32)
                previous      = cast #wrap(u32, cast(u64, previous) + delta) & codeMask
                output[index] = riceWord!{Sample, UnsignedWords}(previous)
            }
        }

        cursor = end
    }
}

internal func decodeRice(output: [*] u8, count: u64, packet: const [..] u8, layout: const *Layout, unsignedWords: bool) fail
{
    switch layout.bitpix
    {
    case 8:
        try decodeRiceWords!{u8, false}(output, count, packet, layout.tile.riceBytes, layout.tile.riceBlock)

    case 16:
        let words = cast([*] u16, output)
        if unsignedWords
        {
            try decodeRiceWords!{u16, true}(words, count, packet, layout.tile.riceBytes, layout.tile.riceBlock)
        }
        else
        {
            try decodeRiceWords!{u16, false}(words, count, packet, layout.tile.riceBytes, layout.tile.riceBlock)
        }

    case 32:
        try decodeRiceWords!{u32, false}(cast([*] u32, output), count, packet, layout.tile.riceBytes, layout.tile.riceBlock)
    }
}
