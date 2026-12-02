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

internal func decodeAsciiHex(data: const [..] u8)->Array!{u8} fail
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
        for cast(u64, (257 - cast(u32, length)))
        {
            result.add(value)
        }
    }

    return result
}

// Codes the LZW variable-width code stream reserves for itself.
private const LzwClearCode = 256_u32
private const LzwEndCode   = 257_u32
private const LzwFirstCode = 258_u32
private const LzwMaxCode   = 4096_u32

// Dictionary entries chain to their prefix instead of storing whole sequences, so the
// table stays a fixed 4096 entries whatever the stream expands to.
private struct LzwDictionary
{
    prefix: [LzwMaxCode] u32
    suffix: [LzwMaxCode] u8
    length: [LzwMaxCode] u32
}

private impl LzwDictionary
{
    mtd reset()
    {
        for i in LzwClearCode
        {
            .suffix[i] = cast(u8, i)
            .length[i] = 1
        }
    }

    // Appends the byte sequence of `code`, written back to front through the prefix chain.
    mtd const expand(code: u32, result: *Array!{u8})
    {
        let start = result.count
        result.resize(start + .length[code])
        var write = result.count
        var walk  = code
        for
        {
            write         -= 1
            result[write] = .suffix[walk]
            if walk < LzwClearCode
            {
                break
            }

            walk = .prefix[walk]
        }
    }

    mtd const firstByte(code: u32)->u8
    {
        var walk = code
        while walk >= LzwClearCode
        {
            walk = .prefix[walk]
        }

        return cast(u8, walk)
    }
}

// Decodes an LZWDecode stream.
//
// `earlyChange` matches the filter parameter of the same name: when set, the code width
// grows one code before the dictionary is actually full, which is what almost every
// producer emits.
internal func decodeLzw(data: const [..] u8, earlyChange = true)->Array!{u8} fail
{
    var result:     #returntype
    var dictionary: LzwDictionary
    dictionary.reset()

    var next      = LzwFirstCode
    var codeBits  = 9_u32
    var previous  = Swag.U32.Max
    var bitBuffer = 0_u32
    var bitCount  = 0_u32
    var pos       = 0_u64

    for
    {
        while bitCount < codeBits and pos < data.count
        {
            bitBuffer = bitBuffer << 8 | data[pos]
            bitCount  += 8
            pos       += 1
        }

        // A stream that stops mid-code is padding, not a failure.
        if bitCount < codeBits
        {
            break
        }

        bitCount -= codeBits
        let code = (bitBuffer >> bitCount) & ((1_u32 << codeBits) - 1)
        if code == LzwEndCode
        {
            break
        }

        if code == LzwClearCode
        {
            next     = LzwFirstCode
            codeBits = 9
            previous = Swag.U32.Max
            continue
        }

        if previous == Swag.U32.Max
        {
            if code >= LzwClearCode
            {
                fail InvalidFormatError{"LZWDecode stream starts with an undefined code"}
            }

            dictionary.expand(code, &result)
            previous = code
            continue
        }

        if code < next
        {
            dictionary.expand(code, &result)
        }
        else if code == next
        {
            dictionary.expand(previous, &result)
            result.add(dictionary.firstByte(previous))
        }
        else
        {
            fail InvalidFormatError{"LZWDecode stream uses an undefined code"}
        }

        if next < LzwMaxCode
        {
            dictionary.prefix[next] = previous
            dictionary.suffix[next] = code < next ? dictionary.firstByte(code) : dictionary.firstByte(previous)
            dictionary.length[next] = dictionary.length[previous] + 1
            next += 1
        }

        previous = code

        let limit = earlyChange ? next + 1 : next
        if limit >= 2048
        {
            codeBits = 12
        }
        else if limit >= 1024
        {
            codeBits = 11
        }
        else if limit >= 512
        {
            codeBits = 10
        }
        else
        {
            codeBits = 9
        }
    }

    return result
}
