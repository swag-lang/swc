#global public
#global namespace Tokenize

// Returns `str` without its surrounding double quotes, or `str` itself when it is not quoted.
func eatQuotes(str: string)->string
{
    let byteCount = str.count
    if byteCount < 2
    {
        return str
    }

    if str[0] == '"' and str[byteCount - 1] == '"'
    {
        return str[1 until byteCount - 1]
    }

    return str
}

// Returns `str` without its first `count` bytes, or an empty view when it is not longer.
func eatCount(str: string, count: u64)->string
{
    if str == null
    {
        return str
    }

    return str[Math.min(count, str.count) to]
}

// Returns `str` without its leading Latin-1 white space.
func eatSpaces(str: string)->string
{
    let offset = Latin1.firstNonSpace(cast([..] const u8, str))
    return str[offset to]
}

// Splits `src` into lines, each ended by a line feed, a carriage return, or both.
//
// The lines are views that borrow the bytes of `src`, which must outlive them.
func splitLines(src: string)->Array!{string}
{
    var result: #returntype
    let byteCount = src.count
    if not byteCount
    {
        return result
    }

    var lineStart     = src.buffer
    var consumedBytes = 0_u64
    var lineEnd       = lineStart
    while consumedBytes < byteCount
    {
        while consumedBytes < byteCount and deref lineEnd != '\r' and deref lineEnd != '\n'
        {
            lineEnd       += 1
            consumedBytes += 1
        }

        result.add(Swag.makeString(lineStart, cast(u64, (lineEnd - lineStart))))
        if consumedBytes < byteCount - 1 and deref lineEnd == '\r' and lineEnd[1] == '\n'
        {
            lineEnd, consumedBytes += 1
        }

        lineEnd, consumedBytes += 1
        lineStart = lineEnd
    }

    return result
}

private func addSplitPart(result: *Array!{string}, value: string, removeEmpty: bool)
{
    if removeEmpty and not value.count
    {
        return
    }

    result.add(value)
}

// Splits `src` at each byte `separator`.
//
// When `maxSplit` is not 0, at most `maxSplit` cuts are made and the last part holds the rest.
// Empty parts are dropped when `removeEmpty` is true. The parts are views that borrow the bytes
// of `src`, which must outlive them.
func split(src: string, separator: u8, maxSplit: u32 = 0, removeEmpty = true)->Array!{string}
{
    let byteCount = src.count
    var result: #returntype
    if not byteCount
    {
        addSplitPart(ref result, src, removeEmpty)
        return result
    }

    let separators: [1] u8 = [separator]
    var startByte:  u64
    var splitCount: u32

    while startByte != byteCount and (not maxSplit or splitCount != maxSplit)
    {
        let endByte = Utf8.indexOfAny(src, separators, startByte)
        if endByte == Swag.U64.Max
        {
            break
        }

        addSplitPart(ref result, src[startByte until endByte], removeEmpty)
        startByte  = endByte + 1
        splitCount += 1
    }

    addSplitPart(ref result, src[startByte until byteCount], removeEmpty)
    return result
}

// Splits `src` at each occurrence of `separator`, like the byte overload.
//
// An empty `separator` leaves `src` whole.
func split(src: string, separator: string, maxSplit: u32 = 0, removeEmpty = true)->Array!{string}
{
    let byteCount      = src.count
    let separatorBytes = separator.count

    var result: #returntype
    if not byteCount or not separatorBytes
    {
        addSplitPart(ref result, src, removeEmpty)
        return result
    }

    var startByte:  u64
    var splitCount: u32

    while startByte != byteCount and (not maxSplit or splitCount != maxSplit)
    {
        let endByte = Utf8.indexOf(src, separator, startByte)
        if endByte == Swag.U64.Max
        {
            break
        }

        addSplitPart(ref result, src[startByte until endByte], removeEmpty)
        startByte  = endByte + separatorBytes
        splitCount += 1
    }

    addSplitPart(ref result, src[startByte until byteCount], removeEmpty)
    return result
}

// Splits `src` at each rune `separator`, like the byte overload.
func split(src: string, separator: rune, maxSplit: u32 = 0, removeEmpty = true)->Array!{string}
{
    return splitAny(src, [separator], maxSplit, removeEmpty)
}

// Splits `src` at each rune that is one of `separators`, like [[Core.Tokenize.split]].
func splitAny(src: string, separators: [..] const rune, maxSplit: u32 = 0, removeEmpty = true)->Array!{string}
{
    let byteCount = src.count

    var result: #returntype
    if not byteCount
    {
        addSplitPart(ref result, src, removeEmpty)
        return result
    }

    var character:  rune
    var startByte:  u64
    var runeBytes:  u64
    var splitCount: u32

    while startByte != byteCount and (not maxSplit or splitCount != maxSplit)
    {
        var endByte = startByte
        while endByte != byteCount
        {
            {c: character, eat: runeBytes} = Utf8.decodeRune(src[endByte until byteCount])
            if Slice.contains(separators, character)
            {
                break
            }

            endByte += runeBytes
        }

        addSplitPart(ref result, src[startByte until endByte], removeEmpty)
        if endByte == byteCount
        {
            return result
        }

        startByte  = endByte + runeBytes
        splitCount += 1
    }

    addSplitPart(ref result, src[startByte until byteCount], removeEmpty)
    return result
}

// Returns the part of `str` before its first Latin-1 white space.
func prefixToWhitespace(str: string)->string
{
    let byteCount = str.count
    var offset    = 0_u64
    while offset < byteCount
    {
        let {c, eat} = Utf8.decodeRune(str[offset to])
        if Unicode.isLatin1(c)
        {
            if Latin1.isSpace(cast(u8, c))
            {
                break
            }
        }

        offset += eat
    }

    return str[until offset]
}

// Returns the leading Latin-1 letters and digits of `str`.
func alphanumericPrefix(str: string)->string
{
    let byteCount = str.count
    var offset    = 0_u64
    while offset < byteCount
    {
        let {c, eat} = Utf8.decodeRune(str[offset to])
        if not Unicode.isLatin1(c)
        {
            break
        }

        if not Latin1.isLetterOrDigit(cast(u8, c))
        {
            break
        }

        offset += eat
    }

    return str[until offset]
}

// Returns bytes from `startByteIndex` through the next `delimiter`.
//
// The delimiter is omitted when `includeDelimiter` is false. When no delimiter
// remains, the result extends to the end of `source`.
func sliceToDelimiter(source: string, delimiter: u8, startByteIndex = 0_u64, includeDelimiter = true)->string
{
    if startByteIndex >= source.count
    {
        return Swag.makeString(source.buffer, 0)
    }

    let delimiters: [1] u8 = [delimiter]
    let match = Utf8.indexOfAny(source, delimiters, startByteIndex)
    if match == Swag.U64.Max
    {
        return source[startByteIndex to]
    }

    let endByte = includeDelimiter ? match + 1 : match
    return source[startByteIndex until endByte]
}
