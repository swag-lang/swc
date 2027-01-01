#global #[Swag.StrictSafety, Swag.NeverLocks]
#global public
#global namespace Base64

using Swag, Math

private const EncodeGather      = cast(Simd.U8x16, [1_u8, 0, 2, 1, 4, 3, 5, 4, 7, 6, 8, 7, 10, 9, 11, 10])
private const DecodeScatter     = cast(Simd.U8x16, [2_u8, 1, 0, 6, 5, 4, 10, 9, 8, 14, 13, 12, 0x80, 0x80, 0x80, 0x80])
private const DecodePairWeights = cast(Simd.S8x16, [64_s8, 1, 64, 1, 64, 1, 64, 1, 64, 1, 64, 1, 64, 1, 64, 1])
private const DecodeWordWeights = cast(Simd.S16x8, [4096_s16, 1, 4096, 1, 4096, 1, 4096, 1])

private const Alphabet = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"

// Only high nibbles 2 through 7 contain base64 digits. The low nibble selects the
// set of high-nibble classes in which it spells a digit.
private const DecodeHighClasses   = cast(Simd.U8x16, [0_u8, 0, 1, 2, 4, 8, 16, 32, 0, 0, 0, 0, 0, 0, 0, 0])
private const DecodeLowClassBytes = #run
{
    var result: [16] u8
    for value in Alphabet
    {
        result[value & 15] |= cast(u8, 1 << ((value >> 4) - 2))
    }

    result['-'_u8 & 15] |= 1
    result['_'_u8 & 15] |= 8
    return result
}

private const DecodeLowClasses = cast(Simd.U8x16, DecodeLowClassBytes)

// Offsets are added modulo 256 to map ASCII byte ranges to sextets.
private const DecodeOffsets = cast(Simd.U8x16, [0_u8, 0, 62 - '+', 52 - '0', 256 - 'A', 256 - 'A', 256 + 26 - 'a', 256 + 26 - 'a',
                                                0, 0, 0, 0, 0, 0, 0, 0])

private const DecodePadding = 253_u8
private const DecodeSpace   = 254_u8
private const DecodeInvalid = 255_u8
private const DecodeDigits  = #run
{
    var result: [256] u8
    for index in result.count
    {
        result[index] = DecodeInvalid
    }

    for value, index in Alphabet
    {
        result[value] = cast(u8, index)
    }

    for value in " \t\n\v\f\r"
    {
        result[value] = DecodeSpace
    }

    result['-'_u8] = 62
    result['_'_u8] = 63
    result['='_u8] = DecodePadding
    return result
}

// Byte offsets map uppercase letters, lowercase letters, digits, plus and slash.
private const EncodeOffsets = cast(Simd.U8x16, [
    'A'_u8, 'a' - 26,
    252, 252, 252, 252, 252, 252, 252, 252, 252, 252,
    256 + '+' - 62, 256 + '/' - 63, 0, 0])

// Encodes bytes as standard base64 text, with `=` padding and no line breaks.
func encode(bytes: [..] const u8)->String
{
    var result: #returntype
    #[Swag.Trusted("The encoder writes every byte of its output")]
    {
        encodeInto(result.emplaceSlice(((bytes.count + 2) / 3) * 4), bytes)
    }

    return result
}

// Fills `output`, which has four characters for each group of three bytes, a last incomplete one included.
private func encodeInto(output: [..] u8, bytes: [..] const u8)
{
    #[Swag.Inline]
    func encodeBlock(input: [..] const u8, index: u64)->Simd.U8x16
    {
        // Duplicate the middle byte of each triple to expose two overlapping 16-bit words.
        // The high and low halves of the products shift the four sextets into byte lanes.
        let words    = cast #bit(Simd.U16x8, Simd.shuffle(Slice.loadAt!{Simd.U8x16}(input, index), EncodeGather))
        let evenMask = cast #bit(Simd.U16x8, Simd.splat(0x0FC0_FC00_u32))
        let oddMask  = cast #bit(Simd.U16x8, Simd.splat(0x003F_03F0_u32))
        let even     = Simd.mulHigh(words & evenMask, cast #bit(Simd.U16x8, Simd.splat(0x0400_0040_u32)))
        let odd      = (words & oddMask) * cast #bit(Simd.U16x8, Simd.splat(0x0100_0010_u32))
        let values   = cast #bit(Simd.U8x16, even | odd)

        // The indices are 0 and 1 for the letter ranges and 2 through 13 for single symbols.
        let indices = Simd.subSaturating(values, Simd.splat(51_u8)) - (values > Simd.splat(25_u8))
        return values + Simd.shuffle(EncodeOffsets, indices)
    }

    let count    = bytes.count
    var index    = 0_u64
    var outIndex = 0_u64

    // Vector loads read 16 bytes while each block consumes only 12.
    while count - index >= 16
    {
        Slice.storeAt(output, outIndex, encodeBlock(bytes, index))
        index    += 12
        outIndex += 16
    }

    // Finish complete triples before padding the final one or two bytes.
    while index + 3 <= count
    {
        let group = (cast(u32, bytes[index]) << 16) |
                    (cast(u32, bytes[index + 1]) << 8) |
                    cast(u32, bytes[index + 2])
        output[outIndex + 0] = Alphabet[group >> 18]
        output[outIndex + 1] = Alphabet[(group >> 12) & 63]
        output[outIndex + 2] = Alphabet[(group >> 6) & 63]
        output[outIndex + 3] = Alphabet[group & 63]
        index                += 3
        outIndex             += 4
    }

    let left = count - index
    if left == 1
    {
        let group = cast(u32, bytes[index]) << 16
        output[outIndex + 0] = Alphabet[group >> 18]
        output[outIndex + 1] = Alphabet[(group >> 12) & 63]
        output[outIndex + 2] = '='
        output[outIndex + 3] = '='
    }
    else if left == 2
    {
        let group = (cast(u32, bytes[index]) << 16) | (cast(u32, bytes[index + 1]) << 8)
        output[outIndex + 0] = Alphabet[group >> 18]
        output[outIndex + 1] = Alphabet[(group >> 12) & 63]
        output[outIndex + 2] = Alphabet[(group >> 6) & 63]
        output[outIndex + 3] = '='
    }
}

// Decodes base64 text into the bytes it spells.
//
// Both the standard and the URL-safe alphabets are accepted, embedded ASCII white space is
// skipped, and the trailing `=` padding is optional. A character outside those sets, data after
// the padding, incomplete padding, a final group of a single digit, or non-zero unused bits
// reports [[Core.Errors.InvalidFormatError]]. `maxOutputBytes` bounds the decoded buffer; zero
// leaves it unlimited.
func decode(text: string, maxOutputBytes: u64 = 0)->Array!{u8} fail
{
    var result: #returntype
    let groups       = text.count / 4
    let reserveMax   = groups > (Swag.U64.Max - 19) / 3 ? Swag.U64.Max : groups * 3 + 19
    let reserveLimit = maxOutputBytes > Swag.U64.Max - 4 ? Swag.U64.Max : maxOutputBytes + 4
    #[Swag.Trusted("The decoder writes the bytes that it counts, and the others leave the array before anything reads them")]
    {
        result.truncate(try decodeInto(result.emplaceSlice(maxOutputBytes ? Math.min(reserveMax, reserveLimit) : reserveMax), text, maxOutputBytes))
    }

    return result
}

// Writes the bytes that `text` spells in `output`, and returns how many there are. A block of the vector loop writes four bytes more than it keeps.
private func decodeInto(output: [..] u8, text: string, maxOutputBytes: u64)->u64 fail
{
    // Inlined: the vector loop checks every block, and an unlimited decode then tests one register.
    #[Swag.Inline]
    func checkOutputLimit(outputCount, additional, maxOutputBytes: u64) fail
    {
        if maxOutputBytes and (outputCount > maxOutputBytes or additional > maxOutputBytes - outputCount)
        {
            fail Errors.UnsupportedFormatError{"base64 output exceeds the configured byte limit"}
        }
    }

    #[Swag.Inline]
    func decodeBlock(input: [..] const u8, index: u64)->struct { decoded: Simd.U8x16, valid: bool }
    {
        let bytes   = Slice.loadAt!{Simd.U8x16}(input, index)
        let high    = cast #bit(Simd.U8x16, cast #bit(Simd.U16x8, bytes) >> 4) & 15
        let low     = bytes & 15
        let allowed = Simd.shuffle(DecodeHighClasses, high) & Simd.shuffle(DecodeLowClasses, low)
        if Simd.anyTrue(allowed == Simd.splat(0_u8))
        {
            return {decoded: Simd.splat(0_u8), valid: false}
        }

        // The high-nibble offsets already map plus and the letter and digit ranges.
        var values = bytes + Simd.shuffle(DecodeOffsets, high)
        values -= (bytes == Simd.splat('-'_u8)) & 2
        values -= (bytes == Simd.splat('/'_u8)) & 3
        values += (bytes == Simd.splat('_'_u8)) & 33

        // Join sextets in pairs, then join each pair of 12-bit values into a 24-bit word.
        let pairs = Simd.mulAddPairs(values, DecodePairWeights)
        let words = Simd.mulAddPairs(pairs, DecodeWordWeights)
        return {decoded: Simd.shuffle(cast #bit(Simd.U8x16, words), DecodeScatter), valid: true}
    }

    var digits: [4] u8
    var count       = 0_u32
    var ended       = false
    var padding     = 0_u32
    var index       = 0_u64
    var outputCount = 0_u64
    while index < text.count
    {
        // Only a complete, unpadded group can take the vector path.
        if not count and not ended and text.count - index >= 16
        {
            let block = decodeBlock(cast([..] const u8, text), index)
            if block.valid
            {
                try checkOutputLimit(outputCount, 12, maxOutputBytes)
                Slice.storeAt(output, outputCount, block.decoded)
                outputCount += 12
                index       += 16
                continue
            }
        }

        // Scalar decoding also handles whitespace and padding.
        let digit = DecodeDigits[text[index]]
        index += 1
        if digit == DecodeSpace
        {
            continue
        }

        if digit == DecodePadding
        {
            if not ended
            {
                if count != 2 and count != 3
                {
                    fail Errors.InvalidFormatError{"invalid base64 padding"}
                }

                ended = true
            }

            let expectedPadding = 4 - count
            padding += 1
            if padding > expectedPadding
            {
                fail Errors.InvalidFormatError{"too much base64 padding"}
            }

            continue
        }

        if ended
        {
            fail Errors.InvalidFormatError{"base64 data continues after its padding"}
        }

        if digit == DecodeInvalid
        {
            fail Errors.InvalidFormatError{"invalid base64 character"}
        }

        digits[count] = digit
        count         += 1
        if count == 4
        {
            try checkOutputLimit(outputCount, 3, maxOutputBytes)
            let firstByte  = cast(u8, ((cast(u32, digits[0]) << 2) | (cast(u32, digits[1]) >> 4)))
            let secondByte = cast(u8, ((cast(u32, (digits[1] & 15)) << 4) | (cast(u32, digits[2]) >> 2)))
            let thirdByte  = cast(u8, ((cast(u32, (digits[2] & 3)) << 6) | digits[3]))
            output[outputCount]     = firstByte
            output[outputCount + 1] = secondByte
            output[outputCount + 2] = thirdByte
            outputCount             += 3
            count                   = 0
        }
    }

    // A final group of two or three digits spells one or two bytes; a lone digit spells nothing.
    if count == 1
    {
        fail Errors.InvalidFormatError{"truncated base64 data"}
    }

    if count == 2 and (digits[1] & 0x0F)
    {
        fail Errors.InvalidFormatError{"non-zero unused bits in base64 data"}
    }

    if count == 3 and (digits[2] & 0x03)
    {
        fail Errors.InvalidFormatError{"non-zero unused bits in base64 data"}
    }

    if padding and padding != 4 - count
    {
        fail Errors.InvalidFormatError{"incomplete base64 padding"}
    }

    if count >= 2
    {
        try checkOutputLimit(outputCount, count == 2 ? 1 : 2, maxOutputBytes)
        let firstByte = cast(u8, ((cast(u32, digits[0]) << 2) | (cast(u32, digits[1]) >> 4)))
        output[outputCount] = firstByte
        outputCount         += 1
    }

    if count == 3
    {
        let secondByte = cast(u8, ((cast(u32, (digits[1] & 15)) << 4) | (cast(u32, digits[2]) >> 2)))
        output[outputCount] = secondByte
        outputCount         += 1
    }

    return outputCount
}
