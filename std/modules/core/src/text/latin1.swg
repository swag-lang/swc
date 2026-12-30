#global #[Swag.StrictSafety, Swag.NeverLocks]
#global public
#global namespace Latin1

using Swag

#[Inline, ConstExpr]
{
    // Returns whether `c` is an ASCII byte, below 0x80.
    func isAscii(c: u8)->bool => c <= 0x7F

    // Returns whether `c` is a decimal digit, '0' to '9'.
    //
    // These are the only Latin-1 characters of the Unicode decimal digit category, so a parser can
    // take `c - '0'` as the digit value.
    func isDigit(c: u8)->bool
        where never writes => c >= '0' and c <= '9'

    // Returns whether `c` is a Latin-1 number.
    //
    // Besides the decimal digits, Latin-1 counts the superscripts U+00B2, U+00B3 and U+00B9 and
    // the fractions U+00BC to U+00BE, which have no decimal value.
    func isNumber(c: u8)->bool => cast(bool, (CharProperties[c] & .Digit))

    // Returns whether `c` is a binary digit, '0' or '1'.
    func isBinDigit(c: u8)->bool => cast(bool, (CharProperties[c] & .BinDigit))

    // Returns whether `c` is a hexadecimal digit: '0' to '9', 'a' to 'f' or 'A' to 'F'.
    func isHexDigit(c: u8)->bool => cast(bool, (CharProperties[c] & .HexDigit))

    // Returns the value of the hexadecimal digit `c`, or 0xFF when it is not one.
    func hexValue(c: u8)->u8
    {
        if isDigit(c)
        {
            return c - '0'
        }

        return isHexDigit(c) ? (c | 0x20) - 'a' + 10 : 0xFF
    }

    // Returns whether `c` is a Latin-1 upper-case letter.
    func isUpper(c: u8)->bool => cast(bool, (CharProperties[c] & .Upper))

    // Returns whether `c` is a Latin-1 lower-case letter.
    func isLower(c: u8)->bool => cast(bool, (CharProperties[c] & .Lower))

    // Returns whether `c` is a Latin-1 punctuation character.
    func isPunctuation(c: u8)->bool => cast(bool, (CharProperties[c] & .Punctuation))

    // Returns whether `c` is a Latin-1 letter.
    func isLetter(c: u8)->bool => cast(bool, (CharProperties[c] & .Letter))

    // Returns whether `c` is a Latin-1 letter or digit.
    func isLetterOrDigit(c: u8)->bool => cast(bool, (CharProperties[c] & (.Letter | .Digit)))

    // Returns whether `c` is one of the 62 ASCII letters and digits.
    func isAsciiLetterOrDigit(c: u8)->bool => isAscii(c) and isLetterOrDigit(c)

    // Returns whether `c` is Latin-1 white space.
    //
    // That is a tab, a line feed, a vertical tab, a form feed, a carriage return, a space,
    // U+0085 or U+00A0.
    func isSpace(c: u8)->bool => cast(bool, (CharProperties[c] & .Spacing))

    // Returns whether `c` is a Latin-1 control character.
    func isControl(c: u8)->bool => cast(bool, (CharProperties[c] & .Control))

    // Returns whether `c` is a Latin-1 symbol, such as a currency or mathematical sign.
    func isSymbol(c: u8)->bool => cast(bool, (CharProperties[c] & .Symbol))

    // Returns whether `c` is a word character: a Latin-1 letter or digit, or '_'.
    func isWord(c: u8)->bool => isLetter(c) or isDigit(c) or c == '_'

    // Returns the lowercase Latin-1 byte, preserving bytes with no lowercase mapping.
    func toLower(c: u8)->u8 => isUpper(c) ? (c | 0x20_u8) : c

    // Returns the uppercase Latin-1 byte, preserving bytes with no uppercase mapping.
    func toUpper(c: u8)->u8
    {
        if (c >= 0x61 and c <= 0x7A) or
           (c >= 0xE0 and c <= 0xFE and c != 0xF7)
        {
            return c & ~0x20_u8
        }

        return c
    }
}

private func spaceMaskAt(bytes: [..] const u8, offset: u64)->u32
{
    let value    = Slice.loadAt!{Math.Simd.U8x16}(bytes, offset)
    let controls = (value >= Math.Simd.splat(9_u8)) & (value <= Math.Simd.splat(13_u8))
    return Math.Simd.bitmask(controls | (value == Math.Simd.splat(32_u8)))
}

private func isAsciiSpace(value: u8)->bool => (value >= 9 and value <= 13) or value == 32

// Latin-1 whitespace outside ASCII is encoded as C2 85 or C2 A0 in UTF-8.
private func isEncodedSpace(first, last: u8)->bool => first == 0xC2 and (last == 0x85 or last == 0xA0)

#[Swag.Inline]
internal func firstNonSpace(buffer: [..] const u8, includeLatin1 = true)->u64
{
    const VectorSize = #sizeof(Math.Simd.U8x16)
    let count  = buffer.count
    var offset = 0_u64
    while count - offset >= VectorSize
    {
        let mask = spaceMaskAt(buffer, offset)
        if mask != 0xFFFF
        {
            offset += Math.trailingZeros((~mask) & 0xFFFF)
            break
        }

        offset += VectorSize
    }

    while offset < count
    {
        if isAsciiSpace(buffer[offset])
        {
            offset += 1
        }
        else if includeLatin1 and count - offset >= 2 and isEncodedSpace(buffer[offset], buffer[offset + 1])
        {
            offset += 2
        }
        else
        {
            break
        }
    }

    return offset
}

#[Swag.Inline]
internal func lastNonSpace(buffer: [..] const u8, includeLatin1 = true)->u64
{
    const VectorSize = #sizeof(Math.Simd.U8x16)
    var offset = buffer.count
    while offset >= VectorSize
    {
        let block = offset - VectorSize
        let mask  = spaceMaskAt(buffer, block)
        if mask != 0xFFFF
        {
            offset = block + 32 - Math.leadingZeros((~mask) & 0xFFFF)
            break
        }

        offset = block
    }

    while offset
    {
        if isAsciiSpace(buffer[offset - 1])
        {
            offset -= 1
        }
        else if includeLatin1 and offset >= 2 and isEncodedSpace(buffer[offset - 2], buffer[offset - 1])
        {
            offset -= 2
        }
        else
        {
            break
        }
    }

    return offset
}

// Uppercases ASCII and Latin-1 letters in UTF-8, preserving all other encoded characters.
//
// Mapping is in place and keeps the byte count. Only case pairs contained in Latin-1
// are mapped; this does not perform full Unicode case mapping or normalization.
func makeUpper(buffer: [..] u8)
{
    const VectorSize = #sizeof(Math.Simd.U8x16)
    let asciiFirst = Math.Simd.splat(0x61_u8)
    let asciiLast  = Math.Simd.splat(0x7A_u8)
    let caseBit    = Math.Simd.splat(0x20_u8)
    var offset     = 0_u64
    while buffer.count - offset >= VectorSize
    {
        let value = Slice.loadAt!{Math.Simd.U8x16}(buffer, offset)
        if Math.Simd.anyTrue(value >= Math.Simd.splat(0x80_u8))
        {
            break
        }

        let mask = (value >= asciiFirst) & (value <= asciiLast)
        Slice.storeAt(buffer, offset, value - (mask & caseBit))
        offset += VectorSize
    }

    for i in offset until buffer.count
    {
        buffer[i] = upperUtf8Byte(buffer, i)
    }
}

#[Inline]
private func toLowerUtf8(value: Math.Simd.U8x16)->Math.Simd.U8x16
{
    let asciiMask = (value >= Math.Simd.splat(0x41_u8)) & (value <= Math.Simd.splat(0x5A_u8))
    return value + (asciiMask & Math.Simd.splat(0x20_u8))
}

// Lowercases ASCII and Latin-1 letters in UTF-8, preserving all other encoded characters.
//
// Mapping is in place and keeps the byte count. Only case pairs contained in Latin-1
// are mapped; this does not perform full Unicode case mapping or normalization.
func makeLower(buffer: [..] u8)
{
    const VectorSize = #sizeof(Math.Simd.U8x16)
    var offset = 0_u64
    while buffer.count - offset >= VectorSize
    {
        let value = Slice.loadAt!{Math.Simd.U8x16}(buffer, offset)
        if Math.Simd.anyTrue(value >= Math.Simd.splat(0x80_u8))
        {
            break
        }

        Slice.storeAt(buffer, offset, toLowerUtf8(value))
        offset += VectorSize
    }

    for i in offset until buffer.count
    {
        buffer[i] = lowerUtf8Byte(buffer, i)
    }
}

#[Inline]
private func upperUtf8Byte(buffer: [..] const u8, index: u64)->u8
{
    let value = buffer[index]
    if isAscii(value)
    {
        return toUpper(value)
    }

    if index and buffer[index - 1] == 0xC3 and CharProperties[value] & .LowerUtf8
    {
        return value - 0x20
    }

    return value
}

// Folds only ASCII and the second byte of an encoded Latin-1 uppercase letter.
#[Inline]
private func lowerUtf8Byte(buffer: [..] const u8, index: u64)->u8
{
    let value = buffer[index]
    if isAscii(value)
    {
        return toLower(value)
    }

    if index and buffer[index - 1] == 0xC3 and CharProperties[value] & .UpperUtf8
    {
        return value + 0x20
    }

    return value
}

// Compares UTF-8 text in byte order, optionally ignoring ASCII and Latin-1 case pairs.
//
// Returns -1, 0 or 1. Case-insensitive comparison folds A-Z and U+00C0-U+00DE except
// U+00D7 to their lowercase partners. Other encoded characters remain byte-exact;
// this performs neither full Unicode case folding nor Unicode normalization.
func compare(src, dst: [..] const u8, ignoreCase = false)->s32
{
    let length      = src.count
    let otherLength = dst.count
    let minLen      = Math.min(length, otherLength)

    var result: s32
    if ignoreCase
    {
        const VectorSize = #sizeof(Math.Simd.U8x16)
        var offset = 0_u64
        while minLen - offset >= VectorSize
        {
            let raw1 = Slice.loadAt!{Math.Simd.U8x16}(src, offset)
            let raw2 = Slice.loadAt!{Math.Simd.U8x16}(dst, offset)
            if Math.Simd.bitmask(raw1 == raw2) == 0xFFFF
            {
                offset += VectorSize
                continue
            }

            // A non-ASCII block needs the preceding UTF-8 lead byte, including at
            // a block boundary. Keep the packed path for ASCII and fold the rest below.
            if Math.Simd.anyTrue((raw1 | raw2) >= Math.Simd.splat(0x80_u8))
            {
                break
            }

            let c1        = toLowerUtf8(raw1)
            let c2        = toLowerUtf8(raw2)
            let equalMask = Math.Simd.bitmask(c1 == c2)
            if equalMask != 0xFFFF
            {
                let lane = Math.trailingZeros((~equalMask) & 0xFFFF)
                return Math.sign(cast(s32, c1[lane]) - cast(s32, c2[lane]))
            }

            offset += VectorSize
        }

        for i in offset until minLen
        {
            let c1 = lowerUtf8Byte(src, i)
            let c2 = lowerUtf8Byte(dst, i)
            result = cast(s32, c1) - cast(s32, c2)
            if result != 0
            {
                return Math.sign(result)
            }
        }
    }
    else
    {
        #[Swag.Trusted("The two slices have at least 'minLen' bytes, their smaller count")]
        {
            result = Memory.compare(src.buffer, dst.buffer, minLen)
        }
    }

    if result != 0
    {
        return Math.sign(result)
    }

    return length <=> otherLength
}

// Compares UTF-8 text naturally, returning -1, 0 or 1.
//
// ASCII digit runs compare numerically and ASCII/Latin-1 whitespace is skipped.
// `ignoreCase` maps only ASCII and Latin-1 case pairs; other encoded characters
// remain byte-exact. No Unicode normalization is performed.
//
// @LICENCE: Zlib
// @ORIGIN: Natural sort by Martin Pool, https://github.com/sourcefrog/natsort
// @MODIFIED: Ported and modified for Swag.
// @NOTICE: /THIRDPARTY.md#natural-sort
#[Swag.Sanity(Swag.SafetyWhat.All, false)]
func compareNatural(src, dst: [..] const u8, ignoreCase = false)->s32
{
    // Compares the digit runs that start `src` and `dst`. A `fractional` run compares from its
    // first digit, like the digits after a decimal point. Any other run is larger when it is
    // longer, and its first difference decides between equal lengths.
    func compareDigits(src, dst: [..] const u8, fractional: bool)->s32
    {
        var bias  = 0
        var index = 0_u64
        for
        {
            let ca = index < src.count ? src[index] : 0
            let cb = index < dst.count ? dst[index] : 0
            if not isDigit(ca) or not isDigit(cb)
            {
                return isDigit(ca) == isDigit(cb) ? bias : isDigit(ca) ? 1 : -1
            }

            if not bias
            {
                bias = ca <=> cb
                if fractional and bias
                {
                    return bias
                }
            }

            index += 1
        }
    }

    var ai, bi = 0_u64
    for
    {
        if ai < src.count and
           (isAsciiSpace(src[ai]) or
            src.count - ai >= 2 and
            isEncodedSpace(src[ai], src[ai + 1]))
        {
            ai += firstNonSpace(src[ai to])
        }

        if bi < dst.count and
           (isAsciiSpace(dst[bi]) or
            dst.count - bi >= 2 and
            isEncodedSpace(dst[bi], dst[bi + 1]))
        {
            bi += firstNonSpace(dst[bi to])
        }

        if ai == src.count or bi == dst.count
        {
            return (src.count - ai) <=> (dst.count - bi)
        }

        var ca = src[ai]
        var cb = dst[bi]

        // A UTF-8 continuation byte is never part of an ASCII decimal run.
        if isDigit(ca) and isDigit(cb)
        {
            let result = compareDigits(src[ai to], dst[bi to], fractional: ca == '0' or cb == '0')
            if result
            {
                return result
            }
        }

        if ignoreCase
        {
            ca = upperUtf8Byte(src, ai)
            cb = upperUtf8Byte(dst, bi)
        }

        if ca != cb
        {
            return ca <=> cb
        }

        ai, bi += 1
    }
}

// Returns the bytes that order UTF-8 text as [[Core.Latin1.compareNatural]] does.
//
// Comparing two keys made with the same `ignoreCase` by [[Core.Latin1.compare]] gives the result
// `compareNatural` gives for their texts, so a sort of many names reads each name once. A key is
// not text, and it stays valid without the source.
func naturalSortKey(text: [..] const u8, ignoreCase = false)->Array!{u8}
{
    var result: #returntype
    result.reserve(text.count + 4)

    var index = 0_u64
    for
    {
        index += firstNonSpace(text[index to])
        if index == text.count
        {
            return result
        }

        if not isDigit(text[index])
        {
            result.add(ignoreCase ? upperUtf8Byte(text, index) : text[index])
            index += 1
            continue
        }

        let start = index
        while index < text.count and isDigit(text[index])
        {
            index += 1
        }

        // The key of a run opens with a digit, which keeps its place among the other characters.
        // A run that starts with zero compares from its first digit and ends below any digit.
        // Any other run states its length first, in as many bytes as it needs.
        let digits = text[start until index]
        if digits[0] == '0'
        {
            result.add(digits)
            result.add(0)
            continue
        }

        result.add('1'_u8)
        var length = digits.count
        while length >= Swag.U8.Max
        {
            result.add(Swag.U8.Max)
            length -= Swag.U8.Max
        }

        result.add(cast(u8, length))
        result.add(digits)
    }
}

// Trims ASCII and Latin-1 whitespace from UTF-8 text, returning a borrowed view.
//
// Encoded U+0085 and U+00A0 are removed as complete characters. Other Unicode
// whitespace is preserved; the returned view remains valid while `str` does.
func trim(str: string)->string
{
    let bytes = cast([..] const u8, str)
    let first = firstNonSpace(bytes)
    if first == str.count
    {
        return ""
    }

    let last = first + lastNonSpace(bytes[first to])
    return str[first until last]
}
