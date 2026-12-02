#global namespace Pdf

using Core, Core.Errors

// Stream filters that PDF defines itself, decoded here rather than delegated.
//
// Flate is the one filter that comes from Core; every other representation a stream
// dictionary can name is implemented in this file so the module never depends on an
// external decoder.

func isWhite(c: u8)->bool     => c == 0 or c == 9 or c == 10 or c == 12 or c == 13 or c == 32
func isDelimiter(c: u8)->bool => isWhite(c) or
                                 c == '(' or
                                 c == ')' or
                                 c == '<' or
                                 c == '>' or
                                 c == '[' or
                                 c == ']' or
                                 c == '{' or
                                 c == '}' or
                                 c == '/' or
                                 c == '%'
func isDigit(c: u8)->bool => c >= '0' and c <= '9'
func isHex(c: u8)->bool   => isDigit(c) or (c >= 'A' and c <= 'F') or (c >= 'a' and c <= 'f')

func hexValue(c: u8)->u8
{
    if isDigit(c)
    {
        return c - '0'
    }

    if c >= 'A' and c <= 'F'
    {
        return c - 'A' + 10
    }

    return c - 'a' + 10
}

#[Swag.Inline]
private func(const Spaced: bool) asciiHexNibbles(source: const [*] u8, result: *Math.Simd.U8x16)->bool
{
    using Math.Simd
    var bytes = load(source)
    #static if Spaced
    {
        const Odd  = cast(U8x16, [1_u8, 3, 5, 7, 9, 11, 13, 15, 1, 3, 5, 7, 9, 11, 13, 15])
        const Even = cast(U8x16, [0_u8, 2, 4, 6, 8, 10, 12, 14, 0, 2, 4, 6, 8, 10, 12, 14])
        if not allTrue(cast #bit(U8x16, shuffle(bytes, Odd) == splat(' '_u8)))
        {
            return false
        }

        bytes = shuffle(bytes, Even)
    }

    let decimal = bytes - splat('0'_u8)
    let letters = (bytes | splat(32_u8)) - splat('a'_u8)
    let numeric = cast #bit(U8x16, decimal <= splat(9_u8))
    let alpha   = cast #bit(U8x16, letters <= splat(5_u8))
    if Swag.vecMask(numeric | alpha) != 0xFFFF
    {
        return false
    }

    result[] = (decimal & numeric) | ((letters + splat(10_u8)) & alpha)
    return true
}

private func(const Spaced: bool) decodeAsciiHexPacked(data: const [..] u8)->Array!{u8} fail
{
    var result: #returntype
    var high = Swag.U8.Max
    var pos  = 0_u64
    while pos < data.count
    {
        let c = data[pos]
        if isWhite(c)
        {
            pos += 1
            continue
        }

        if c == '>'
        {
            break
        }

        if high == Swag.U8.Max and data.count - pos >= 16
        {
            using Math.Simd
            var digits: U8x16
            if asciiHexNibbles!{Spaced}(data.buffer + pos, &digits)
            {
                const Pair = cast(S8x16, [16_s8, 1, 16, 1, 16, 1, 16, 1, 16, 1, 16, 1, 16, 1, 16, 1])
                let bytes = mulAddPairs(digits, Pair)
                #static if Spaced
                {
                    storeLow4(result.emplaceAddress(4), packUnsigned(bytes, bytes))
                }
                else
                {
                    storeLow8(result.emplaceAddress(8), packUnsigned(bytes, bytes))
                }
                pos += 16
                continue
            }
        }

        if not isHex(c)
        {
            fail InvalidFormatError{"ASCIIHexDecode stream contains a non-hexadecimal byte"}
        }

        let value = hexValue(c)
        if high == Swag.U8.Max
        {
            high = value
        }
        else
        {
            result.add(high * 16 + value)
            high = Swag.U8.Max
        }

        pos += 1
    }

    // A trailing odd digit is completed with a zero, as the format prescribes.
    if high != Swag.U8.Max
    {
        result.add(high * 16)
    }

    return result
}

private func decodeAsciiHexScalar(data: const [..] u8)->Array!{u8} fail
{
    var result: #returntype
    var high = Swag.U8.Max
    for c in data
    {
        if isWhite(c)
        {
            continue
        }

        if c == '>'
        {
            break
        }

        if not isHex(c)
        {
            fail InvalidFormatError{"ASCIIHexDecode stream contains a non-hexadecimal byte"}
        }

        let value = hexValue(c)
        if high == Swag.U8.Max
        {
            high = value
        }
        else
        {
            result.add(high * 16 + value)
            high = Swag.U8.Max
        }
    }

    // A trailing odd digit is completed with a zero, as the format prescribes.
    if high != Swag.U8.Max
    {
        result.add(high * 16)
    }

    return result
}

internal func decodeAsciiHex(data: const [..] u8)->Array!{u8} fail
{
    if data.count >= 64
    {
        var first: u64
        while first < 64 and isWhite(data[first])
        {
            first += 1
        }

        if data.count - first >= 64
        {
            // Check the start once to select a packed spelling for common image streams.
            var digits: Math.Simd.U8x16
            for group in 4
            {
                let source = data.buffer + first + group * 16
                if asciiHexNibbles!{false}(source, &digits)
                {
                    return try decodeAsciiHexPacked!{false}(data)
                }
            }

            for group in 4
            {
                let source = data.buffer + first + group * 16
                if asciiHexNibbles!{true}(source, &digits)
                {
                    return try decodeAsciiHexPacked!{true}(data)
                }
            }
        }
    }

    return try decodeAsciiHexScalar(data)
}

// Three contiguous groups: form base-85 pairs, then combine four digits and the fifth.
#[Swag.Inline]
private func appendAscii85Groups(result: *Array!{u8}, digits: Math.Simd.U8x16) fail
{
    using Math.Simd

    const FirstFour = cast(U8x16, [0_u8, 1, 2, 3, 5, 6, 7, 8, 10, 11, 12, 13, 0x80, 0x80, 0x80, 0x80])
    const Fifth     = cast(U8x16, [4_u8, 0x80, 0x80, 0x80, 9, 0x80, 0x80, 0x80, 14, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80, 0x80])
    const Pairs     = cast(S8x16, [85_s8, 1, 85, 1, 85, 1, 85, 1, 85, 1, 85, 1, 85, 1, 85, 1])
    const Fourth    = cast(S16x8, [7225_s16, 1, 7225, 1, 7225, 1, 7225, 1])
    const HighLimit = Swag.U32.Max / 85
    const LowLimit  = Swag.U32.Max % 85

    let pairs = mulAddPairs(shuffle(digits, FirstFour), Pairs)
    let high  = cast #bit(U32x4, mulAddPairs(pairs, Fourth))
    let low   = cast #bit(U32x4, shuffle(digits, Fifth))
    let above = cast #bit(U32x4, high > splat(HighLimit))
    let edge  = cast #bit(U32x4, high == splat(HighLimit))
    let extra = cast #bit(U32x4, low > splat(LowLimit))
    if anyTrue(above | (edge & extra))
    {
        fail InvalidFormatError{"ASCII85Decode group exceeds 32 bits"}
    }

    let words  = Math.byteSwap(high * 85 + low)
    let target = result.emplaceAddress(12)
    storeLow8(target, cast #bit(U8x16, words))
    cast([*] u32, target + 8)[0] = words[2]
}

#[Swag.Inline]
private func ascii85Digits(source: const [*] u8)->Math.Simd.U8x16
{
    return Math.Simd.load(source) - Math.Simd.splat('!'_u8)
}

#[Swag.Inline]
private func isAscii85Block(digits: Math.Simd.U8x16)->bool
{
    let outside = cast #bit(Math.Simd.U8x16, digits > Math.Simd.splat(84_u8))
    return (Swag.vecMask(outside) & 0x7FFF) == 0
}

private func(const Packed: bool) decodeAscii85Data(data: const [..] u8)->Array!{u8} fail
{
    var result: #returntype
    var group:  [5] u8
    var groupCount = 0_u32
    var pos        = 0_u64
    while pos < data.count
    {
        let c = data[pos]
        #static if Packed
        {
            if not groupCount and data.count - pos >= 16 and c >= '!' and c <= 'u'
            {
                let digits = ascii85Digits(data.buffer + pos)
                if isAscii85Block(digits)
                {
                    try appendAscii85Groups(&result, digits)
                    pos += 15
                    continue
                }
            }
        }

        pos += 1
        if isWhite(c)
        {
            continue
        }

        if c == '<' and pos < data.count and data[pos] == '~'
        {
            pos += 1
            continue
        }

        if c == '~'
        {
            if pos >= data.count or data[pos] != '>'
            {
                fail InvalidFormatError{"ASCII85Decode stream has an invalid terminator"}
            }

            break
        }

        if c == 'z'
        {
            if groupCount
            {
                fail InvalidFormatError{"ASCII85Decode stream has a misplaced zero group"}
            }

            result.add([0_u8, 0, 0, 0])
            continue
        }

        if c < '!' or c > 'u'
        {
            fail InvalidFormatError{"ASCII85Decode stream contains an invalid byte"}
        }

        group[groupCount] = c - '!'
        groupCount        += 1
        if groupCount != 5
        {
            continue
        }

        var value = 0_u64
        for digit in group
        {
            value = value * 85 + digit
        }

        if value > Swag.U32.Max
        {
            fail InvalidFormatError{"ASCII85Decode group exceeds 32 bits"}
        }

        result.add([cast(u8, ((value >> 24) & 0xFF)), cast(u8, ((value >> 16) & 0xFF)), cast(u8, ((value >> 8) & 0xFF)), cast(u8, (value & 0xFF))])
        groupCount = 0
    }

    if groupCount == 1
    {
        fail InvalidFormatError{"ASCII85Decode stream has an incomplete group"}
    }

    if groupCount
    {
        let outputCount = groupCount - 1
        for i in groupCount until 5
        {
            group[i] = 84
        }

        var value = 0_u64
        for digit in group
        {
            value = value * 85 + digit
        }

        if value > Swag.U32.Max
        {
            fail InvalidFormatError{"ASCII85Decode group exceeds 32 bits"}
        }

        let decoded: [4] u8 = [cast(u8, ((value >> 24) & 0xFF)), cast(u8, ((value >> 16) & 0xFF)), cast(u8, ((value >> 8) & 0xFF)), cast(u8, (value & 0xFF))]
        for i in outputCount
        {
            result.add(decoded[i])
        }
    }

    return result
}

internal func decodeAscii85(data: const [..] u8)->Array!{u8} fail
{
    if data.count < 64
    {
        return try decodeAscii85Data!{true}(data)
    }

    // Sample the layout once so streams split after every group use the scalar loop.
    for block in 4
    {
        if isAscii85Block(ascii85Digits(data.buffer + block * 16))
        {
            return try decodeAscii85Data!{true}(data)
        }
    }

    return try decodeAscii85Data!{false}(data)
}

internal func decodeRunLength(data: const [..] u8)->Array!{u8} fail
{
    var result: #returntype
    var pos = 0_u64
    while pos < data.count
    {
        let length = data[pos]
        pos += 1
        if length == 128
        {
            break
        }

        if length <= 127
        {
            let count = cast(u64, length) + 1
            if pos + count > data.count
            {
                fail InvalidFormatError{"RunLengthDecode literal run is truncated"}
            }

            result.add(data[pos until pos + count])
            pos += count
            continue
        }

        if pos >= data.count
        {
            fail InvalidFormatError{"RunLengthDecode repeated run is truncated"}
        }

        let value = data[pos]
        pos += 1
        let count = 257_u32 - cast(u32, length)
        Memory.set(result.emplaceAddress(count), value, count)
    }

    return result
}

// Codes the LZW variable-width code stream reserves for itself.
private const LzwClearCode = 256_u32
private const LzwEndCode   = 257_u32
private const LzwFirstCode = 258_u32
private const LzwMaxCode   = 4096_u32

// Each entry refers to its first occurrence in the decoded output, so growing the
// output may move the array without invalidating the dictionary.
private struct LzwDictionary
{
    positions: [LzwMaxCode] u64
    lengths:   [LzwMaxCode] u16
}

// Decodes an LZWDecode stream.
//
// EarlyChange grows the code width one entry before the dictionary fills that width.
internal func decodeLzw(data: const [..] u8, earlyChange = true)->Array!{u8} fail
{
    var result:     #returntype
    var dictionary: LzwDictionary

    let advance    = earlyChange ? 1_u32 : 0_u32
    var next       = LzwFirstCode
    var codeBits   = 9_u32
    var codeMask   = 511_u32
    var previous   = Swag.U64.Max
    var priorLength: u32
    var bitBuffer  = 0_u32
    var bitCount   = 0_u32
    var pos        = 0_u64

    for
    {
        if bitCount < codeBits and pos + 2 <= data.count
        {
            bitBuffer = bitBuffer << 16 | cast(u32, data[pos]) << 8 | data[pos + 1]
            bitCount += 16
            pos      += 2
        }
        else if bitCount < codeBits and pos < data.count
        {
            bitBuffer = bitBuffer << 8 | data[pos]
            bitCount += 8
            pos      += 1
        }

        // A stream that stops mid-code is padding.
        if bitCount < codeBits
        {
            break
        }

        bitCount -= codeBits
        let code = (bitBuffer >> bitCount) & codeMask
        if code == LzwEndCode
        {
            break
        }

        if code == LzwClearCode
        {
            next     = LzwFirstCode
            codeBits = 9
            codeMask = 511
            previous = Swag.U64.Max
            continue
        }

        let start = result.count
        var length = 1_u32
        if code < LzwClearCode
        {
            result.add(cast(u8, code))
        }
        else
        {
            if previous == Swag.U64.Max
            {
                fail InvalidFormatError{"LZWDecode stream starts with an undefined code"}
            }

            if code < next
            {
                length = dictionary.lengths[code]
                let output = result.emplaceAddress(length)
                Memory.copy(output, result.storage() + dictionary.positions[code], length)
            }
            else if code == next
            {
                // A code can name the entry this step defines: the previous word followed by its first byte.
                length = priorLength + 1
                let output = result.emplaceAddress(length)
                let prior  = result.storage() + previous
                Memory.copy(output, prior, priorLength)
                output[priorLength] = prior[0]
            }
            else
            {
                fail InvalidFormatError{"LZWDecode stream uses an undefined code"}
            }
        }

        if previous != Swag.U64.Max and next < LzwMaxCode
        {
            // A newly defined word is the prior word plus the first byte just appended.
            dictionary.positions[next] = previous
            dictionary.lengths[next]   = cast(u16, priorLength + 1)
            next += 1
            if next + advance == codeMask + 1 and codeBits < 12
            {
                codeBits += 1
                codeMask  = (codeMask << 1) | 1
            }
        }

        previous    = start
        priorLength = length
    }

    return result
}
