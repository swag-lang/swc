#global #[Swag.StrictSafety]
#global private

using Core

private const Sample = #raw """
    #global private
    /* A header /* nested */ on
    two lines */
    #[Swag.Inline]
    func compute!{T}(values: [..] const T, scale = 1.5e-3_f64)->maybe T fail
    {
    var total: u64 = 0xFFFF_0000_f320 + 0b1010_0101_u8 // trailing
    let text = "tab\t quote \" hex \x41 rune \u00E9 \U0001F600"
    let raw  = #raw "C:\new\"
    let c    = '\n'_u8 + 'é'
    for v, i in values where v <=> total >>= 3 and i != 0 { total +#wrap= v }
    return total ?? .none?.next[0]..&&||^=~ #Mine __x orelse 10_u32
    }

    """

// Counts how the text between two tokens reads: blanks, comments and zero bytes only.
private struct Gap
{
    hasEol:     bool     // A line ends in it
    endsBlank:  bool     // Whitespace or a comment directly precedes the token, zero bytes aside
    isComplete: bool     // Nothing else is in it, and every comment is closed
}

// Reads trivia one byte at a time, the slow and obvious way.
private func readGap(text: string)->Gap
{
    var result = Gap{isComplete: true}
    var i      = 0_u64
    while i < text.count
    {
        let c    = text[i]
        let next = i + 1 < text.count ? text[i + 1] : 0_u8
        if c == 0
        {
            i += 1
        }
        else if c == ' ' or (c >= 9 and c <= 13)
        {
            result.hasEol    = result.hasEol or c == '\n' or c == '\r'
            result.endsBlank = true
            i += 1
        }
        else if c == '/' and next == '/'
        {
            result.endsBlank = true
            while i < text.count and text[i] != '\n' and text[i] != '\r'
            {
                i += 1
            }
        }
        else if c == '/' and next == '*'
        {
            result.endsBlank = true
            var depth = 0_u32
            skipComment(text, ref i, ref depth, ref result.hasEol)
            result.isComplete = depth == 0
        }
        else
        {
            result.isComplete = false
            return result
        }
    }

    return result
}

private func skipComment(text: string, at: *u64, depth: *u32, hasEol: *bool)
{
    while deref at < text.count
    {
        let c    = text[deref at]
        let next = deref at + 1 < text.count ? text[deref at + 1] : 0_u8
        if c == '/' and next == '*'
        {
            deref depth += 1
            deref at    += 2
        }
        else if c == '*' and next == '/'
        {
            deref depth -= 1
            deref at    += 2
            if deref depth == 0
            {
                return
            }
        }
        else
        {
            deref hasEol = deref hasEol or c == '\n' or c == '\r'
            deref at     += 1
        }
    }
}

// Returns where the string that starts `text` ends, its closing quote included.
private func readString(text: string, isRaw, isMultiLine: bool)->u64
{
    var i = isMultiLine ? 3_u64 : 1
    while i < text.count
    {
        let c = text[i]
        if c == '\\' and not isRaw
        {
            let isPair = i + 2 < text.count and text[i + 1] == '\r' and text[i + 2] == '\n'
            i += isPair ? 3 : 2
        }
        else if not isMultiLine and (c == '\n' or c == '\r')
        {
            return i
        }
        else if c == '"' and not isMultiLine
        {
            return i + 1
        }
        else if c == '"' and i + 2 < text.count and text[i + 1] == '"' and text[i + 2] == '"'
        {
            return i + 3
        }
        else
        {
            i += 1
        }
    }

    return text.count
}

private func hasEol(text: string)->bool
{
    for c in text where c == '\n' or c == '\r'
    {
        return true
    }

    return false
}

// Returns what is wrong with the tokens of a text, or null.
//
// The bytes of a source end up in exactly one place: a token, or trivia that its flags describe.
private func findDefect(lexed: *const LexedText)->maybe string
{
    let text   = lexed.source.text()
    let tokens = ref lexed.unit.tokens
    let count  = tokens.items.count
    if count == 0 or tokens.items[count - 1].kind != .EndOfFile
    {
        return "no end marker"
    }

    var previous = 0_u64
    if lexed.source.count() >= 3 and text[0] == 0xEF and text[1] == 0xBB and text[2] == 0xBF
    {
        previous = 3
    }

    for ref token, i in tokens.items
    {
        let start  = cast(u64, token.start)
        let length = cast(u64, tokens.lengthOf(cast(u32, i)))
        let isEnd  = i + 1 == count
        if start < previous or start + length > text.count
        {
            return "token out of order or out of range"
        }

        if (length == 0) != isEnd or (token.kind == .EndOfFile) != isEnd
        {
            return "misplaced end marker"
        }

        let gap = readGap(text[previous until start])
        if not gap.isComplete and lexed.unit.diagnostics.errorCount == 0
        {
            return "a byte belongs to no token"
        }

        let flags = token.flags
        if gap.isComplete and ((flags & .EolBefore) != .Zero) != gap.hasEol
        {
            return "wrong EolBefore"
        }

        if gap.isComplete and not isEnd and ((flags & .BlankBefore) != .Zero) != gap.endsBlank
        {
            return "wrong BlankBefore"
        }

        let spelled = text[start until start + length]
        if ((flags & .EolInside) != .Zero) != hasEol(spelled)
        {
            return "wrong EolInside"
        }

        if token.kind == .StringLine or token.kind == .StringMultiLine
        {
            if readString(text[start to], (flags & .Raw) != .Zero, token.kind == .StringMultiLine) != length
            {
                return "wrong end of string"
            }
        }

        previous = start + length
    }

    if not tokens.skipped and previous != text.count and tokens.items[count - 1].start != text.count
    {
        return "the end marker is not at the end"
    }

    for ref item in lexed.unit.diagnostics.items where cast(u64, item.start) + item.length > text.count
    {
        return "diagnostic out of range"
    }

    return null
}

private func requireSound(text: string)
{
    let lexed  = lexText(text)
    let defect = findDefect(ref lexed)
    if defect != null
    {
        Swag.require(false, Format.toString("%: [[%]]", defect, text))
    }
}

// The sample is what every mutation starts from.
#test
{
    let lexed = lexText(Sample)
    Swag.require(lexed.unit.diagnostics.items.count == 1)
    Swag.require(lexed.unit.diagnostics.items[0].id == .LexErrReservedIdentifier)
    Swag.require(lexed.unit.tokens.items.count > 100, Format.toString("%", lexed.unit.tokens.items.count))
    requireSound(Sample)
}

// A text can stop after any of its bytes, or start at any of them.
#test
{
    for i in Sample.count
    {
        requireSound(Sample[0 until i])
        requireSound(Sample[i until Sample.count])
    }
}

// Damaged texts keep every invariant.
#test
{
    const Damage = "\"'\\/*_#\n\r\0\x7F .0x1b8eEfFuU+-"
    var random: Random.Generator
    random.seedU32(1)
    for _ in 6000
    {
        var bytes: Array!{u8}
        bytes.add(cast([..] const u8, Sample))
        for _ in random.nextU32(1, 5)
        {
            let at = random.nextU64(0, bytes.count)
            switch random.nextU32(0, 5)
            {
            case 0:  bytes[at] = cast(u8, random.nextU32(0, 256))
            case 1:  bytes[at] = Damage[random.nextU64(0, Damage.count)]
            case 2:  bytes.insertAt(at, Damage[random.nextU64(0, Damage.count)])
            case 3:  bytes.removeAtOrdered(at, Math.min(random.nextU64(1, 20), bytes.count - at))
            default: bytes[at] ^= 1_u8 << cast(u32, random.nextU32(0, 8))
            }
        }

        requireSound(cast(string, bytes.toSlice()))
    }
}

// Every byte, alone and inside each context that scans several bytes at once.
#test
{
    for value in 256
    {
        for context in ["", " ", "a", "1", "0x", "#", "//", "/*", "\"", "'", "\"\\", "'\\", "\"\"\"", "#raw \""]
        {
            var text: String
            text.append(context)
            text.append(cast(u8, value))
            requireSound(text)
            text.append("\" b")
            requireSound(text)
        }
    }
}

// A token reads the same whatever its offset, before the end of the text or before others.
#test
{
    const Pieces: [?] struct { text: string, kind: TokenKind } = [
        {"x",                        .Identifier},
        {"sixteen_letters_",         .Identifier},
        {"seventeen_letters",        .Identifier},
        {"return",                   .KwdReturn},
        {"#callerlocation",          .CompilerCallerLocation},
        {"0x0123_4567_89AB_CDEF",    .NumberHex},
        {"1.25e+10",                 .NumberFloat},
        {"\"fourteen chars\"",       .StringLine},
        {"\"fifteen chars..\\\"\"",  .StringLine},
        {"\"\"\"a \"\" b\\\"\"\"\"", .StringMultiLine},
        {"'\\U0001F600'",            .Character},
        {"<=>",                      .SymLessEqualGreater},
        {">>=",                      .SymGreaterGreaterEqual}]

    for ref piece in Pieces
    {
        for pad in 34
        {
            for filler in [" ", "/**/", "\n", "("]
            {
                var text: String
                for _ in pad
                {
                    text.append(filler)
                }

                let start = text.count
                text.append(piece.text)

                let last  = lexText(text)
                let items = ref last.unit.tokens.items
                let token = items[items.count - 2]
                Swag.require(last.unit.diagnostics.items.isEmpty(), text)
                Swag.require(token.kind == piece.kind and token.start == start, text)
                Swag.require(last.textOf(items.count - 2) == piece.text, text)
                Swag.require(items.back().start == text.count, text)
                text.append(") tail")
                requireSound(text)
            }
        }
    }
}

// Words, blanks, comments and strings of every length around one and two vectors.
#test
{
    for length in 1 until 70
    {
        var word, blanks, lines, stars: String
        for _ in length
        {
            word.append("w")
            blanks.append(" ")
            lines.append("\n")
            stars.append("*")
        }

        requireToken(word, .Identifier)
        requireToken(quoted(word), .StringLine)
        requireToken(quoted(blanks), .StringLine)
        requireToken(tripled(lines), .StringMultiLine)
        requireKinds(joined(joined("a", blanks), "b"), [.Identifier, .Identifier])
        requireKinds(joined(joined("a//", word), "\nb"), [.Identifier, .Identifier])
        requireKinds(joined(joined("a/*", stars), "*/b"), [.Identifier, .Identifier])
        requireKinds(joined(joined("a/*", lines), "*/b"), [.Identifier, .Identifier])
    }
}

private func makeLongText(count: u64, prefix, suffix: string)->String
{
    var result: String
    result.append(prefix)
    for _ in count - prefix.count - suffix.count
    {
        result.append('x'_u8)
    }

    result.append(suffix)
    return result
}

// A token longer than its sixteen bits of length keeps its real length.
#test
{
    for count in [65533_u64, 65534, 65535, 65536, 200000]
    {
        requireToken(makeLongText(count, "x", "x"), .Identifier)
        requireToken(makeLongText(count, "\"", "\""), .StringLine)
        requireToken(makeLongText(count, "\"\"\"\n", "\n\"\"\""), .StringMultiLine)
        requireKinds(makeLongText(count, "/*", "*/"), [])
    }

    // Several of them, among short ones.
    var text: String
    text.append(makeLongText(70000, "\"", "\""))
    text.append(" a ")
    text.append(makeLongText(80000, "\"", "\""))
    let lexed = lexText(text)
    Swag.require(lexed.unit.tokens.lengthOf(0) == 70000)
    Swag.require(lexed.unit.tokens.lengthOf(1) == 1)
    Swag.require(lexed.unit.tokens.lengthOf(2) == 80000)
    Swag.require(lexed.unit.tokens.lengthOf(3) == 0)
    requireSound(text)
}
