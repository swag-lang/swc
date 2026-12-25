#global namespace Obj

using Core, Core.Math

// Text and number reading shared by the parts of the importer, and by the other text formats.

private const MaxEncodingProbe = 4096_u64

func invalidError(format: string, values: ...)->Errors.InvalidFormatError
    where result from nothing
        => Errors.InvalidFormatError{Errors.mkString(Format.toString(format, values))}

func limitError(format: string, values: ...)->Errors.OverflowError
    where result from nothing
        => Errors.OverflowError{Errors.mkString(Format.toString(format, values))}

// Returns the text of a document written in UTF-16 or UTF-32 as UTF-8, empty for any other one,
// whose bytes are read as they are.
func wideTextOf(bytes: [..] const u8)->String
{
    let encoding = Text.detectEncoding(bytes[until Math.min(bytes.count, MaxEncodingProbe)])
    switch encoding
    {
    case .Utf16Le, .Utf16Be, .Utf32Le, .Utf32Be: return Text.decode(bytes, encoding)
    default: return {}
    }
}

// Splits a document into logical lines: a final `\` joins the next physical line, and a line ends
// with LF, CR LF or CR alone. A byte order mark is skipped.
struct LineReader
{
    bytes:      [..] const u8
    line:       string = ""     // The line last read, without its end, valid until the next read.
    lineNumber: u64             // Number, from one, of the physical line where `line` starts.

    private
    {
        offset:   u64
        physical: u64        // Physical lines read so far.
        joined:   String     // Storage of a continued line.
    }
}

impl LineReader
{
    func create(bytes: [..] const u8)->LineReader
    {
        let hasMark = bytes.count >= 3 and bytes[0] == 0xEF and bytes[1] == 0xBB and bytes[2] == 0xBF
        return {bytes: bytes, offset: hasMark ? 3_u64 : 0_u64}
    }

    // Reads the next logical line into `line`, and returns false at the end of the document.
    mtd readLine()->bool
    {
        if .offset >= .bytes.count
        {
            return false
        }

        .lineNumber = .physical + 1
        let first = .readPhysicalLine()
        if not isContinued(first)
        {
            .line = first
            return true
        }

        .joined.clear()
        var part = first
        while isContinued(part) and .offset < .bytes.count
        {
            .joined += part[until part.count - 1]
            .joined += ' '
            part    = .readPhysicalLine()
        }

        .joined += isContinued(part) ? part[until part.count - 1] : part
        .line   = .joined
        return true
    }

    private mtd readPhysicalLine()->string
    {
        let start = .offset
        var end   = start
        while end < .bytes.count and .bytes[end] != '\n' and .bytes[end] != '\r'
        {
            end += 1
        }

        .physical += 1
        .offset   = end + 1
        if .offset < .bytes.count and .bytes[end] == '\r' and .bytes[.offset] == '\n'
        {
            .offset += 1
        }

        return cast(string, .bytes[start until end])
    }
}

// Reports whether a line goes on with the next one. A drawing in a comment can end with `\` too.
private func isContinued(line: string)->bool
{
    if line.count == 0 or line[line.count - 1] != '\\'
    {
        return false
    }

    return not Utf8.startsWith(Latin1.trim(line), "#")
}

private func isSpace(value: u8)->bool => value == ' ' or value == '\t' or value == '\r'

// Returns the next token and the byte after it. A comment ends the line.
func nextToken(line: string, offset: u64)->{value: string, next: u64}
{
    var start = offset
    while start < line.count and isSpace(line[start])
    {
        start += 1
    }

    if start == line.count or line[start] == '#'
    {
        return {"", line.count}
    }

    var end = start
    while end < line.count and not isSpace(line[end]) and line[end] != '#'
    {
        end += 1
    }

    return {line[start until end], end}
}

func lineRemainder(line: string, offset: u64)->string
{
    var end = offset
    while end < line.count and line[end] != '#'
    {
        end += 1
    }

    return Latin1.trim(line[offset until end])
}

// Returns the start and end of the next word. Unlike a token, it keeps a `#` that does not start it,
// as names such as `Material#1` hold one. Both are the line length when no word is left.
func nextWord(line: string, offset: u64)->{start: u64, end: u64}
{
    var start = offset
    while start < line.count and isSpace(line[start])
    {
        start += 1
    }

    if start == line.count or line[start] == '#'
    {
        return {line.count, line.count}
    }

    var end = start
    while end < line.count and not isSpace(line[end])
    {
        end += 1
    }

    return {start, end}
}

// Returns the name a statement gives, up to the end of the line. Names can hold spaces and number
// signs, as in `Material #1`: only a `#` alone in its word starts a comment.
func nameOf(line: string, offset: u64)->string
{
    let text = Latin1.trim(line[offset to])
    for value, index in text where value == '#'
    {
        let startsWord = index == 0 or isSpace(text[index - 1])
        let endsWord   = index + 1 == text.count or isSpace(text[index + 1])
        if startsWord and endsWord
        {
            return Latin1.trim(text[until index])
        }
    }

    return text
}

// Returns the bytes of a name as UTF-8. Files older than UTF-8 are read as Latin-1.
func textOf(bytes: string)->String
{
    if Utf8.isValid(bytes)
    {
        return bytes
    }

    var result: #returntype
    for byte in cast([..] const u8, bytes)
    {
        result += cast(rune, byte)
    }

    return result
}

// Reads a whole token as a finite number; the value is zero when it is not one.
func parseNumber(token: string)->{value: f32, valid: bool}
{
    let plain = plainF32(token, 0)
    if plain.end and plain.end == token.count
    {
        return {plain.value, true}
    }

    let parsed = catch StrConv.parseF32Invariant(token) { return {0, false} }
    if parsed.eat != token.count or parsed.ovf or not Math.isFinite(parsed.value)
    {
        return {0, false}
    }

    return {parsed.value, true}
}

// Reports whether a token is the way a C library prints a number that is undefined or infinite.
func isUndefinedNumber(token: string)->bool
{
    let digits = token.count > 0 and (token[0] == '-' or token[0] == '+') ? token[1 to] : token
    return Utf8.startsWith(digits, "nan", .Latin1NoCase) or
           Utf8.startsWith(digits, "inf", .Latin1NoCase) or
           Utf8.startsWith(digits, "1.#")
}

internal func isLocalFile(path: string, allowParent = false)->bool
{
    if path.count == 0 or path[0] == '/' or path[0] == '\\'
    {
        return false
    }

    var segmentStart = 0_u64
    for index in path.count + 1
    {
        let atEnd = index == path.count
        if not atEnd and path[index] == ':'
        {
            return false
        }

        if atEnd or path[index] == '/' or path[index] == '\\'
        {
            if not allowParent and path[segmentStart until index] == ".."
            {
                return false
            }

            segmentStart = index + 1
        }
    }

    return Path.isValidPathName(path)
}
