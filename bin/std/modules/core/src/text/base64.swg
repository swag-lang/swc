#global public
#global namespace Base64

using Swag, Math

private const EncodeGather  = cast(Simd.U8x16, [2_u8, 1, 0, 0x80, 5, 4, 3, 0x80, 8, 7, 6, 0x80, 11, 10, 9, 0x80])
private const DecodeScatter = cast(Simd.U8x16, [0_u8, 1, 2, 4, 5, 6, 8, 9, 10, 12, 13, 14, 0x80, 0x80, 0x80, 0x80])

// Encodes bytes as standard base64 text, with `=` padding and no line breaks.
func encode(bytes: const [..] u8)->String
{
    const Alphabet = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"

    #[Swag.Inline]
    func encodeBlock(input: const [*] u8)->Simd.U8x16
    {
        let gathered = cast #bit(Simd.U32x4, Simd.shuffle(Simd.load(input), EncodeGather))
        let sextets  = (gathered >> 18) |
                       (((gathered >> 12) & 63) << 8) |
                       (((gathered >> 6) & 63) << 16) |
                       ((gathered & 63) << 24)
        let values = cast #bit(Simd.U8x16, sextets)

        // Translate the digit ranges, then replace the two punctuation characters.
        var encoded = values + 'A'
        encoded += Simd.select(values > Simd.splat(25_u8), Simd.splat(6_u8), Simd.splat(0_u8))
        encoded += Simd.select(values > Simd.splat(51_u8), Simd.splat(181_u8), Simd.splat(0_u8))
        encoded = Simd.select(values == Simd.splat(62_u8), Simd.splat('+'_u8), encoded)
        return Simd.select(values == Simd.splat(63_u8), Simd.splat('/'_u8), encoded)
    }

    var result: #returntype
    let count       = bytes.count
    let resultCount = ((count + 2) / 3) * 4
    result.reserve(resultCount + 1)

    var index    = 0_u64
    var outIndex = 0_u64

    // Vector loads read 16 bytes while each block consumes only 12.
    while count - index >= 16
    {
        Simd.store(result.storage() + outIndex, encodeBlock(bytes.buffer + index))
        index    += 12
        outIndex += 16
    }

    // Finish complete triples before padding the final one or two bytes.
    let output = result.storage()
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

    result.length       = resultCount
    output[resultCount] = 0
    return result
}

// Decodes base64 text into the bytes it spells.
//
// Both the standard and the URL-safe alphabets are accepted, embedded ASCII white space is
// skipped, and the trailing `=` padding is optional. A character outside those sets, data after
// the padding, or a final group of a single digit reports [[Core.Errors.InvalidFormatError]].
// `maxOutputBytes` bounds the decoded buffer; zero leaves it unlimited.
func decode(text: string, maxOutputBytes: u64 = 0)->Array!{u8} fail
{
    var result: #returntype
    let groups       = text.count / 4
    let reserveMax   = groups > (Swag.U64.Max - 19) / 3 ? Swag.U64.Max : groups * 3 + 19
    let reserveLimit = maxOutputBytes > Swag.U64.Max - 4 ? Swag.U64.Max : maxOutputBytes + 4
    result.reserve(maxOutputBytes ? Math.min(reserveMax, reserveLimit) : reserveMax)

    // Inlined: the vector loop checks every block, and an unlimited decode then tests one register.
    #[Swag.Inline]
    func checkOutputLimit(outputCount, additional, maxOutputBytes: u64) fail
    {
        if maxOutputBytes and (outputCount > maxOutputBytes or additional > maxOutputBytes - outputCount)
        {
            fail Errors.UnsupportedFormatError{"base64 output exceeds the configured byte limit"}
        }
    }

    // Returns the sextet a byte spells, or 255 for a byte outside both alphabets.
    func digitValue(value: u8)->u8
    {
        if value >= 'A' and value <= 'Z'
        {
            return value - 'A'
        }

        if value >= 'a' and value <= 'z'
        {
            return value - 'a' + 26
        }

        if value >= '0' and value <= '9'
        {
            return value - '0' + 52
        }

        if value == '+' or value == '-'
        {
            return 62
        }

        if value == '/' or value == '_'
        {
            return 63
        }

        return 255
    }

    #[Swag.Inline]
    func decodeBlock(input: const [*] u8)->{ decoded: Simd.U8x16, valid: bool }
    {
        let bytes      = Simd.load(input)
        let upperMask  = (bytes >= Simd.splat('A'_u8)) & (bytes <= Simd.splat('Z'_u8))
        let lowerMask  = (bytes >= Simd.splat('a'_u8)) & (bytes <= Simd.splat('z'_u8))
        let digitMask  = (bytes >= Simd.splat('0'_u8)) & (bytes <= Simd.splat('9'_u8))
        let symbolMask = (bytes == Simd.splat('+'_u8)) | (bytes == Simd.splat('-'_u8)) |
                         (bytes == Simd.splat('/'_u8)) | (bytes == Simd.splat('_'_u8))
        if not Simd.allTrue(upperMask | lowerMask | digitMask | symbolMask)
        {
            return {decoded: Simd.splat(0_u8), valid: false}
        }

        // Map both alphabets to the same six-bit digits.
        var values = Simd.splat(0_u8)
        values = Simd.select(upperMask, bytes - 'A', values)
        values = Simd.select(lowerMask, bytes - 'a' + 26, values)
        values = Simd.select(digitMask, bytes - '0' + 52, values)
        values = Simd.select((bytes == Simd.splat('+'_u8)) | (bytes == Simd.splat('-'_u8)),
                             Simd.splat(62_u8),
                             values)
        values = Simd.select((bytes == Simd.splat('/'_u8)) | (bytes == Simd.splat('_'_u8)),
                             Simd.splat(63_u8),
                             values)

        // Reassemble each four-digit group into three contiguous bytes.
        let sextets    = cast #bit(Simd.U32x4, values)
        let firstByte  = ((sextets & 63) << 2) | (((sextets >> 8) & 63) >> 4)
        let secondByte = (((sextets >> 8) & 15) << 4) | (((sextets >> 16) & 63) >> 2)
        let thirdByte  = (((sextets >> 16) & 3) << 6) | ((sextets >> 24) & 63)
        let packed     = firstByte | (secondByte << 8) | (thirdByte << 16)
        return {decoded: Simd.shuffle(cast #bit(Simd.U8x16, packed), DecodeScatter), valid: true}
    }

    var digits: [4] u8
    var count   = 0_u32
    var ended   = false
    var padding = 0_u32
    var index   = 0_u64
    while index < text.count
    {
        // Only a complete, unpadded group can take the vector path.
        if not count and not ended and text.count - index >= 16
        {
            let block = decodeBlock(text.buffer + index)
            if block.valid
            {
                try checkOutputLimit(result.count, 12, maxOutputBytes)
                Simd.store(result.storage() + result.count, block.decoded)
                result.count += 12
                index        += 16
                continue
            }
        }

        // Scalar decoding also handles whitespace and padding.
        let value = text[index]
        index += 1
        if value == ' ' or
           value == '\t' or
           value == '\n' or
           value == '\v' or
           value == '\f' or
           value == '\r'
        {
            continue
        }

        if value == '='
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

        let digit = digitValue(value)
        if digit == 255
        {
            fail Errors.InvalidFormatError{"invalid base64 character"}
        }

        digits[count] = digit
        count         += 1
        if count == 4
        {
            try checkOutputLimit(result.count, 3, maxOutputBytes)
            let firstByte  = cast(u8, ((cast(u32, digits[0]) << 2) | (cast(u32, digits[1]) >> 4)))
            let secondByte = cast(u8, ((cast(u32, (digits[1] & 15)) << 4) | (cast(u32, digits[2]) >> 2)))
            let thirdByte  = cast(u8, ((cast(u32, (digits[2] & 3)) << 6) | digits[3]))
            result.add(firstByte)
            result.add(secondByte)
            result.add(thirdByte)
            count = 0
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
        try checkOutputLimit(result.count, count == 2 ? 1 : 2, maxOutputBytes)
        let firstByte = cast(u8, ((cast(u32, digits[0]) << 2) | (cast(u32, digits[1]) >> 4)))
        result.add(firstByte)
    }

    if count == 3
    {
        let secondByte = cast(u8, ((cast(u32, (digits[1] & 15)) << 4) | (cast(u32, digits[2]) >> 2)))
        result.add(secondByte)
    }

    return result
}
