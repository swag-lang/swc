#global public

using Core, Math

// Selects what the lexer needs to know about the compilation.
struct LexOptions
{
    public os:            Swag.TargetOs        = #os        // Target of a leading `#global if #os == ...`
    public command:       Swag.CompilerCommand = .Build     // Command of a leading `#global if #command == ...`
    public allowReserved: bool                              // Accept `__` names, as the runtime does
    public neverSkip:     bool                              // Lex a source whose `#global if` is false, as a formatter does
}

// Holds the tokens of one source.
//
// Whitespace and comments leave no token: they survive as the flags of the token that follows.
struct TokenList
{
    public items:         Array!{Token}          // Every token, the last one being [[Compiler.TokenKind.EndOfFile]]
    public skipped:       bool     // A false `#global if` excludes this source from the compilation
    internal longLengths: Array!{LongLength}     // Lengths that do not fit a token, in token order
}

// Holds the length of one token that is too long for [[Compiler.Token.shortLength]].
internal struct LongLength
{
    token:  u32
    length: u32
}

impl TokenList
{
    // Returns the byte length of token `index`.
    mtd const lengthOf(index: u32)->u32
        where never writes
    {
        let length = .items[index].shortLength
        if length != Token.LongLength
        {
            return length
        }

        for ref it in .longLengths where it.token == index
        {
            return it.length
        }

        return length
    }

    // Forgets every token and keeps the storage.
    mtd clear()
    {
        .items.clear()
        .longLengths.clear()
        .skipped = false
    }
}

// Splits `source` into tokens, replacing the content of `tokens`.
//
// Errors go to `diagnostics` and never stop the lexer: it always ends with one
// [[Compiler.TokenKind.EndOfFile]] token.
func tokenize(source: *const SourceFile, tokens: *TokenList, diagnostics: *DiagnosticList, options: LexOptions = {})
    where ends tokens.items
{
    tokens.clear()
    var lexer = Lexer{source, tokens, diagnostics, options, first: source.start(), end: source.start() + source.count()}
    lexer.run()
    tokens.items.resize(lexer.count)
}

// Classes a byte by the only decision the lexer takes on it.
private enum CharClass: u8
{
    Symbol
    Zero
    Space
    Digit
    Letter
    Underscore
    Hash
    Quote
    Apostrophe
    Slash
}

private func buildCharClasses()->[256] CharClass
{
    var table: [256] CharClass
    for c in 256
    {
        switch c
        {
        case 0:            table[c] = .Zero
        case ' ', 9 to 13: table[c] = .Space
        case '0' to '9':   table[c] = .Digit
        case 'a' to 'z':   table[c] = .Letter
        case 'A' to 'Z':   table[c] = .Letter
        case '_':          table[c] = .Underscore
        case '#':          table[c] = .Hash
        case '"':          table[c] = .Quote
        case '\'':         table[c] = .Apostrophe
        case '/':          table[c] = .Slash
        default:           table[c] = .Symbol
        }
    }

    return table
}

private const CharClasses: [256] CharClass = #run buildCharClasses()

#[Swag.Inline]
{
    // Marks the lanes that hold `c`.
    private func lanesOf(bytes: Simd.U8x16, c: u8)->Simd.U8x16 => bytes == Simd.splat(c)

    internal func isSpace(c: u8)->bool          => c == ' ' or (c - #wrap 9) <= 4
    private func isBlank(c: u8)->bool           => isSpace(c) and c != '\n' and c != '\r'
    internal func isDigit(c: u8)->bool          => (c - #wrap '0') <= 9
    internal func isLetter(c: u8)->bool         => ((c | 0x20) - #wrap 'a') <= 25 or c == '_'
    internal func isIdentifierPart(c: u8)->bool => isLetter(c) or isDigit(c)
    internal func isHexDigit(c: u8)->bool       => isDigit(c) or ((c | 0x20) - #wrap 'a') <= 5
    private func isBinDigit(c: u8)->bool        => c == '0' or c == '1'
    internal func isBlankByte(c: u8)->bool      => c == ' ' or c == '\t'
    internal func isEolByte(c: u8)->bool        => c == '\n' or c == '\r'

    // Marks the lanes that continue an identifier.
    private func identifierMask(bytes: Simd.U8x16)->u32
    {
        let zero    = Simd.splat(0_u8)
        let letters = Simd.subSaturating((bytes | Simd.splat(0x20_u8)) - Simd.splat('a'_u8), Simd.splat(25_u8)) == zero
        let digits  = Simd.subSaturating(bytes - Simd.splat('0'_u8), Simd.splat(9_u8)) == zero
        return Simd.bitmask(letters | digits | lanesOf(bytes, '_'))
    }

    // Marks the lanes that hold whitespace.
    private func spaceMask(bytes: Simd.U8x16)->u32
    {
        let controls = Simd.subSaturating(bytes - Simd.splat(9_u8), Simd.splat(4_u8)) == Simd.splat(0_u8)
        return Simd.bitmask(controls | lanesOf(bytes, ' '))
    }

    // Marks the lanes that end a line.
    private func eolMask(bytes: Simd.U8x16)->u32 => Simd.bitmask(lanesOf(bytes, '\n') | lanesOf(bytes, '\r'))
}

// Sixteen ones then sixteen zeros: loading at `16 - n` keeps the first `n` lanes.
private const PrefixMasks: [32] u8 = #run {
    var masks: [32] u8
    for i in 16
    {
        masks[i] = 0xFF
    }

    return masks
}

// Selects the digits of a number base.
private enum NumberBase { Binary, Decimal, Hexadecimal }

// Scans one source.
//
// Positions are pointers into the padded text, so reading a few bytes past a position is always
// valid and every scan stops on the zero that follows the text.
private struct Lexer
{
    source:      *const SourceFile
    tokens:      *TokenList
    diagnostics: *DiagnosticList
    options:     LexOptions
    first:       [*] const u8        // First byte of the text
    end:         [*] const u8        // First byte after the text
    places:      maybe [*] Token     // Storage of the tokens
    count:       u64                 // Number of tokens found so far
    tokenError:  bool                // The current token already reported its error
    utf8Error:   bool                // The source already reported invalid bytes
}

private impl Lexer
{
    mtd run()
    {
        // Real sources hold one token for five bytes or so; the buffer grows on a denser one.
        .places = .tokens.items.emplaceAddress(cast(u32, .end - .first) / 5 + 16)

        let end      = .end
        var at       = .skipByteOrderMark()
        var previous = TokenKind.Invalid
        var flags    = TokenFlags.Zero

        for
        {
            // Trivia: what remains of it is the flags of the next token.
            var class = CharClasses[at[0]]
            for
            {
                if class == .Space
                {
                    flags |= .BlankBefore
                    if at[0] == ' ' and CharClasses[at[1]] != .Space
                    {
                        at += 1
                    }
                    else
                    {
                        at = skipSpaces(at, ref flags)
                    }
                }
                else if class == .Slash and (at[1] == '/' or at[1] == '*')
                {
                    // A comment parts two tokens as a blank does, and keeps the line breaks found before it.
                    flags |= .BlankBefore
                    at    = at[1] == '/' ? .skipLineComment(at) : .skipBlockComment(at, ref flags)
                }
                else
                {
                    break
                }

                class = CharClasses[at[0]]
            }

            let start = at
            .tokenError = false
            var kind = TokenKind.Identifier

            // The names are most of a source, so they come first and stay inline.
            if class == .Letter or class == .Underscore or class == .Hash
            {
                if class == .Underscore and previous.isLiteral() and not (flags & .EolBefore)
                {
                    at   += 1
                    kind = .SymLiteralSuffixStart
                }
                else if class == .Hash and at[1] == '['
                {
                    at   += 2
                    kind = .SymAttrStart
                }
                else
                {
                    let bytes  = Simd.load(at)
                    var length = cast(u64, trailingZeros(~(identifierMask(bytes) | cast(u32, class == .Hash))))
                    if length >= KeywordTable.MaxLength
                    {
                        length = skipIdentifier(at + KeywordTable.MaxLength) - at
                    }

                    at += length
                    if length <= KeywordTable.MaxLength
                    {
                        kind = findKeyword(bytes, length)
                    }

                    if kind == .Identifier
                    {
                        if length == 3 and start[0] == '#' and start[1] == 'i' and start[2] == 'f'
                        {
                            // The parser recovers '#if' as a directive followed by its 'if'.
                            kind = .CompilerStatic
                            at   = start + 1
                        }
                        else if start[0] == '#' or (start[0] == '_' and start[1] == '_')
                        {
                            kind = .checkName(start, length)
                        }
                    }
                    else if kind == .CompilerGlobal and .isExcluded(at)
                    {
                        .tokens.skipped = true
                        .push(kind, flags, start, at)
                        .push(.EndOfFile, .Zero, at, at)
                        return
                    }
                }
            }
            else
            {
                switch class
                {
                case .Digit:
                    at = .lexNumber(at, ref kind)

                case .Quote:
                    if previous == .ModifierRaw
                    {
                        flags |= .Raw
                    }

                    if at[1] == '"' and at[2] == '"'
                    {
                        kind = .StringMultiLine
                        at   = .lexMultiLineString(at, ref flags)
                    }
                    else
                    {
                        kind = .StringLine
                        at   = .lexLineString(at, ref flags)
                    }

                case .Apostrophe:
                    kind = .Character
                    at   = .lexCharacter(at, ref flags)

                case .Zero:
                    if at >= end
                    {
                        .push(.EndOfFile, flags, end, end)
                        return
                    }

                    // The byte is no token: what precedes it still precedes the next one.
                    .reportInvalidBytes(at)
                    at += 1
                    continue

                default:
                    at = .lexSymbol(at, ref kind)
                }
            }

            previous = kind
            .push(kind, flags, start, at)
            flags = .Zero
        }
    }

    #[Swag.Inline]
    mtd push(kind: TokenKind, flags: TokenFlags, start, stop: [*] const u8)
    {
        let length = cast(u64, stop - start)
        let index  = .count
        if index == .tokens.items.count
        {
            discard .tokens.items.emplaceAddress(cast(u32, index))
            .places = .tokens.items.storage()
        }

        .count += 1
        let token = unwrap .places + index
        token.start       = cast(u32, start - .first)
        token.shortLength = length < Token.LongLength ? cast(u16, length) : Token.LongLength
        token.kind        = kind
        token.flags       = flags
        if length >= Token.LongLength
        {
            .tokens.longLengths.add({cast(u32, index), cast(u32, length)})
        }
    }

    // Reports the first error of the current token over `length` bytes; the others are consequences.
    mtd report(id: DiagnosticId, at: [*] const u8, length: u64, value: string = "")
    {
        if .tokenError
        {
            return
        }

        .tokenError = true
        let start = cast(u32, at - .first)
        let args: [2] DiagnosticArgument = [{"tok", .source.slice(start, length)}, {"value", value}]
        .diagnostics.report(id, start, cast(u32, length), args[0 until value.count ? 2 : 1])
    }

    // Reports bytes that are not UTF-8, once for the whole source.
    mtd reportInvalidBytes(at: [*] const u8)
    {
        if .utf8Error
        {
            return
        }

        .utf8Error = true
        .diagnostics.report(.LexErrNotUtf8, cast(u32, at - .first), 1)
    }

    // Steps over a UTF-8 mark and rejects the marks of the other encodings.
    mtd skipByteOrderMark()->[*] const u8
    {
        let at    = .first
        let count = cast(u64, .end - .first)
        if count < 3
        {
            return at
        }

        if at[0] == 0xEF and at[1] == 0xBB and at[2] == 0xBF
        {
            return at + 3
        }

        const Marks: [?] struct { bytes: [4] u8, count: u8 } = [
            {[0xFE, 0xFF, 0x00, 0x00], 2},     // UTF-16, big endian
            {[0xFF, 0xFE, 0x00, 0x00], 2},     // UTF-16 or UTF-32, little endian
            {[0x00, 0x00, 0xFE, 0xFF], 4},     // UTF-32, big endian
            {[0x0E, 0xFE, 0xFF, 0x00], 3},     // SCSU
            {[0xFB, 0xEE, 0x28, 0x00], 3},     // BOCU-1
            {[0xF7, 0x64, 0x4C, 0x00], 3},     // UTF-1
            {[0xDD, 0x73, 0x66, 0x73], 4},     // UTF-EBCDIC
            {[0x84, 0x31, 0x95, 0x33], 4}      // GB-18030
            ]

        for ref mark in Marks where count >= mark.count and Memory.compare(at, ref mark.bytes[0], mark.count) == 0
        {
            .utf8Error = true
            .diagnostics.report(.LexErrNotUtf8, 0, 0)
            return at + mark.count
        }

        return at
    }

    // Decides what a `#` name or a `__` name is once it is known not to be a reserved word.
    mtd checkName(at: [*] const u8, length: u64)->TokenKind
    {
        if at[0] == '_'
        {
            if not .options.allowReserved
            {
                .report(.LexErrReservedIdentifier, at, length)
            }

            return .Identifier
        }

        if length > 1 and at[1] >= 'A' and at[1] <= 'Z'
        {
            return .SharpIdentifier
        }

        let word = Swag.makeString(at, length)
        .report(.ParserErrInvalidCompiler, at, length, findClosestCompilerWord(word))
        return .Identifier
    }

    // Returns whether the condition after `#global`, at `at`, excludes the source.
    mtd const isExcluded(at: [*] const u8)->bool
    {
        return not .options.neverSkip and evaluateGlobalIf(at, ref .options) == .False
    }

    mtd skipLineComment(from: [*] const u8)->[*] const u8
    {
        var at = from + 2
        for
        {
            let bytes = Simd.load(at)
            let stops = eolMask(bytes) | Simd.bitmask(lanesOf(bytes, 0_u8))
            if stops
            {
                at += trailingZeros(stops)
                if at[0] or at >= .end
                {
                    return at
                }

                at += 1
            }
            else
            {
                at += 16
            }
        }
    }

    mtd skipBlockComment(from: [*] const u8, flags: *TokenFlags)->[*] const u8
    {
        var at    = from + 2
        var depth = 1_u32
        var nested = from
        for
        {
            let bytes = Simd.load(at)
            let stops = Simd.bitmask(lanesOf(bytes, '*') | lanesOf(bytes, '/') | lanesOf(bytes, 0_u8))
            let eols  = eolMask(bytes)
            let skip  = stops ? cast(u32, trailingZeros(stops)) : 16
            if eols & ((1_u32 << skip) - 1)
            {
                deref flags |= .EolBefore
            }

            at += skip
            if not stops
            {
                continue
            }

            if at[0] == '*' and at[1] == '/'
            {
                at    += 2
                depth -= 1
                if depth == 0
                {
                    return at
                }
            }
            else if at[0] == '/' and at[1] == '*'
            {
                if nested == from
                {
                    nested = at
                }

                at    += 2
                depth += 1
            }
            else if at[0]
            {
                at += 1
            }
            else if at >= .end
            {
                .tokenError = false
                if nested != from
                {
                    .report(.LexErrUnclosedNestedComment, nested, 2)
                }
                else
                {
                    .report(.LexErrUnclosedComment, from, 2)
                }
                return .end
            }
            else
            {
                .reportInvalidBytes(at)
                at += 1
            }
        }
    }

    mtd lexLineString(from: [*] const u8, flags: *TokenFlags)->[*] const u8
    {
        let raw = (deref flags & .Raw) != .Zero
        var at  = from + 1
        for
        {
            let bytes = Simd.load(at)
            let stops = Simd.bitmask(lanesOf(bytes, '"') | lanesOf(bytes, '\\') | lanesOf(bytes, 0_u8)) | eolMask(bytes)
            if not stops
            {
                at += 16
                continue
            }

            at += trailingZeros(stops)
            switch at[0]
            {
            case '"':
                return at + 1

            case '\\':
                if raw
                {
                    at += 1
                    continue
                }

                deref flags |= .Escaped
                at = .lexEscape(at, .StringLine, flags)

            case 0:
                if at >= .end
                {
                    .report(.LexErrUnclosedString, from, 1)
                    return .end
                }

                .report(.LexErrNotUtf8, at, 1)
                at += 1

            default:
                if not .tokenError
                {
                    .report(.LexErrStringEol, at, 1)
                    .diagnostics.label(cast(u32, from - .first), 1, "unterminated string starts here")
                }

                return at
            }
        }
    }

    mtd lexMultiLineString(from: [*] const u8, flags: *TokenFlags)->[*] const u8
    {
        let raw = (deref flags & .Raw) != .Zero
        var at  = from + 3
        for
        {
            let bytes = Simd.load(at)
            let stops = Simd.bitmask(lanesOf(bytes, '"') | lanesOf(bytes, '\\') | lanesOf(bytes, 0_u8)) | eolMask(bytes)
            if not stops
            {
                at += 16
                continue
            }

            at += trailingZeros(stops)
            switch at[0]
            {
            case '"':
                if at[1] == '"' and at[2] == '"'
                {
                    if deref flags & .EolInside
                    {
                        .checkLayout(from, at)
                    }

                    return at + 3
                }

                at += 1

            case '\\':
                if raw
                {
                    at += 1
                    continue
                }

                deref flags |= .Escaped
                if at[1] == '\n' or at[1] == '\r'
                {
                    // An escaped line ending joins the two lines.
                    deref flags |= .EolInside
                    at = at[1] == '\r' and at[2] == '\n' ? at + 3 : at + 2
                }
                else
                {
                    at = .lexEscape(at, .StringMultiLine, flags)
                }

            case 0:
                if at >= .end
                {
                    .report(.LexErrUnclosedString, from, 3)
                    return .end
                }

                .reportInvalidBytes(at)
                at += 1

            default:
                deref flags |= .EolInside
                at += 1
            }
        }
    }

    // Reports a literal of several lines whose quotes do not stand alone: the opening ones end their
    // line, and the closing ones follow the indentation that every line starts with.
    mtd checkLayout(from, close: [*] const u8)
    {
        var at = from + 3
        while at[0] == ' ' or at[0] == '\t'
        {
            at += 1
        }

        if at[0] != '\n' and at[0] != '\r'
        {
            var stop = at
            while stop < close and stop[0] != '\n' and stop[0] != '\r'
            {
                stop += 1
            }

            .report(.LexErrStringOpenLine, at, cast(u64, stop - at))
            return
        }

        var indent = close
        while (indent - 1)[0] == ' ' or (indent - 1)[0] == '\t'
        {
            indent -= 1
        }

        if (indent - 1)[0] != '\n' and (indent - 1)[0] != '\r'
        {
            .report(.LexErrStringCloseLine, close, 3)
            return
        }

        let width = cast(u64, close - indent)
        while at < indent
        {
            // `at` is on a line ending.
            at += 1
            var same = 0_u64
            while same < width and at[same] == indent[same]
            {
                same += 1
            }

            var first = at + same
            while first[0] == ' ' or first[0] == '\t'
            {
                first += 1
            }

            if same < width and first[0] != '\n' and first[0] != '\r'
            {
                .report(.LexErrStringIndent, at, Math.max(cast(u64, first - at), 1))
                return
            }

            while at < indent and at[0] != '\n' and at[0] != '\r'
            {
                at += 1
            }
        }
    }

    mtd lexCharacter(from: [*] const u8, flags: *TokenFlags)->[*] const u8
    {
        var at    = from + 1
        var count = 0_u32
        if at[0] == '\''
        {
            .report(.LexErrEmptyChar, from, 2)
            return at + 1
        }

        while at < .end and at[0] != '\''
        {
            switch at[0]
            {
            case 0:
                .reportInvalidBytes(at)
                at += 1
                continue

            case '\n', '\r':
                .report(.LexErrUnclosedChar, from, cast(u64, at - from))
                return at

            case '\\':
                deref flags |= .Escaped
                at = .lexEscape(at, .Character, flags)

            default:
                let decoded = Utf8.decodeRune(Swag.makeSlice(at, cast(u64, .end - at)))
                if decoded.c == Utf8.RuneError and decoded.eat == 1
                {
                    .report(.LexErrNotUtf8, at, 1)
                }

                at += decoded.eat
            }

            count += 1
        }

        if at >= .end
        {
            .report(.LexErrUnclosedChar, from, cast(u64, .end - from))
            at = .end
        }
        else
        {
            at += 1
        }

        if count > 1
        {
            .report(.LexErrTooManyCharChar, from, cast(u64, at - from), Format.toString("%", count))
        }

        return at
    }

    // Returns the byte length of the character at `at`, which is zero at the end of the text.
    mtd const characterLength(at: [*] const u8)->u32 => Utf8.decodeRune(Swag.makeSlice(at, cast(u64, .end - at))).eat

    // Steps over the escape sequence whose backslash is at `at`, and never past the text.
    mtd lexEscape(at: [*] const u8, container: TokenKind, flags: *TokenFlags)->[*] const u8
    {
        let letter = at[1]
        var digits = 0_u32
        switch letter
        {
        case 'x':
            digits = 2

        case 'u':
            digits = 4

        case 'U':
            digits = 8

        case '0', 'a', 'b', '\\', 't', 'n', 'f', 'r', 'v', '\'', '"':
            return at + 2

        case 0:
            .report(.LexErrInvalidEscape, at, 1)
            return at + 1

        case '\n', '\r':
            deref flags |= .EolInside
            .report(.LexErrInvalidEscape, at, 1)

            // The literal goes on: a line continuation is what was meant.
            return letter == '\r' and at[2] == '\n' ? at + 3 : at + 2

        default:
            return .lexInvalidEscape(at)
        }

        for i in digits where not isHexDigit(at[2 + i])
        {
            if i
            {
                .report(.LexErrIncompleteHexEscape, at, 2 + i, Format.toString("%", digits))
            }
            else
            {
                let closing = container == .Character ? '\''_u8 : '"'_u8
                if at[2] == closing or at[2] == '\n' or at[2] == '\r' or at[2] == 0
                {
                    .report(.LexErrEmptyHexEscape, at, 2)
                }
                else
                {
                    .report(.LexErrInvalidHexDigit, at + 2, .characterLength(at + 2))
                }
            }

            return at + 2 + i
        }

        if letter == 'x' and container != .Character and at[2] > '7'
        {
            .report(.LexErrNonAsciiStringEscape, at, 4, Format.toString(#raw "\u00%", Swag.makeString(at + 2, 2)))
        }

        return at + 2 + digits
    }

    // Reports the escape of a character that has none, and steps over both.
    mtd lexInvalidEscape(at: [*] const u8)->[*] const u8
    {
        let length = 1 + .characterLength(at + 1)

        // Suggest the lowercase letter when only the case is wrong.
        const Letters = "abtnfrv"
        let lower = at[1] | 0x20
        if at[1] >= 'A' and at[1] <= 'Z' and Slice.contains(cast([..] const u8, Letters), lower)
        {
            let suggestion: [2] u8 = ['\\'_u8, lower]
            .report(.LexErrInvalidEscape, at, length, Swag.makeString(suggestion.buffer, 2))
        }
        else
        {
            .report(.LexErrInvalidEscape, at, length)
        }

        return at + length
    }

    // Steps over digits and their `_` separators, and counts the digits.
    //
    // A `_` that starts a literal suffix ends the run. The suffixes `f32` and `f64` are also
    // hexadecimal digits: they win as a whole word in lowercase, so `0x1_f320` and `0x1_F32` stay
    // one number.
    mtd skipDigits(from: [*] const u8, base: NumberBase, separated: *bool, count: *u32)->[*] const u8
    {
        var at        = from
        var separator = from
        deref count     = 0
        deref separated = false
        for
        {
            let c = at[0]
            if isDigitOf(c, base)
            {
                deref count     += 1
                deref separated = false
                at += 1
                continue
            }

            if c != '_'
            {
                return at
            }

            let next    = at[1]
            let isFloat = next == 'f' and
                          ((at[2] == '3' and at[3] == '2') or (at[2] == '6' and at[3] == '4')) and
                          not isIdentifierPart(at[4])
            let startsNamed = next != '_' and (isLetter(next) or next == '#') and not isDigitOf(next, base)
            if next == 0 or isSpace(next) or startsNamed or isFloat
            {
                return at
            }

            if deref separated
            {
                while at[0] == '_'
                {
                    at += 1
                }

                .report(.LexErrConsecutiveNumSep, separator, cast(u64, at - separator))
                continue
            }

            separator       = at
            deref separated = true
            at              += 1
        }
    }

    mtd lexNumber(from: [*] const u8, kind: *TokenKind)->[*] const u8
    {
        var at     = from
        let letter = at[0] == '0' ? at[1] | 0x20 : 0_u8
        if letter == 'x' or letter == 'b'
        {
            at = .lexPrefixedNumber(at, letter == 'x' ? NumberBase.Hexadecimal : .Binary, kind)
            if not .tokenError and from[1] != letter
            {
                .report(.LexErrNumberMarkerCase, from + 1, 1, letter == 'x' ? "x" : "b")
                .diagnostics.edit(1, letter == 'x' ? "x" : "b")
            }
        }
        else
        {
            at = .lexDecimalNumber(at, kind)
        }

        if isLetter(at[0]) and at[0] != '_'
        {
            .report(.LexErrInvalidNumberSuffix, at, cast(u64, skipIdentifier(at) - at))
        }

        return at
    }

    mtd lexPrefixedNumber(from: [*] const u8, base: NumberBase, kind: *TokenKind)->[*] const u8
    {
        let isHex = base == .Hexadecimal
        deref kind = isHex ? TokenKind.NumberHex : .NumberBin

        var separated: bool
        var count:     u32
        let at = .skipDigits(from + 2, base, ref separated, ref count)
        if count == 0
        {
            .report(isHex ? DiagnosticId.LexErrMissingHexDigit : .LexErrMissingBinDigit, from, separated ? 3 : 2)
        }

        if separated
        {
            .report(.LexErrTrailingNumSep, at - 1, 1)
        }

        if at[0] != '_' and isIdentifierPart(at[0])
        {
            .report(isHex ? DiagnosticId.LexErrInvalidHexDigit : .LexErrInvalidBinDigit, at, 1)
        }

        return at
    }

    mtd lexDecimalNumber(from: [*] const u8, kind: *TokenKind)->[*] const u8
    {
        deref kind = .NumberInteger

        var separated: bool
        var count:     u32
        var at = .skipDigits(from, .Decimal, ref separated, ref count)
        if separated
        {
            .report(.LexErrTrailingNumSep, at - 1, 1)
        }

        if at[0] == '.' and isDigit(at[1])
        {
            deref kind = .NumberFloat
            at         = .skipDecimals(at + 1, ref count)
        }

        let exponent = at
        if at[0] == 'e' or at[0] == 'E'
        {
            deref kind = .NumberFloat
            at         += at[1] == '+' or at[1] == '-' ? 2 : 1
            at         = .skipDecimals(at, ref count)
            if count == 0
            {
                .report(.LexErrMissingExponent, at - 1, 1)
            }
        }

        if not .tokenError
        {
            .checkDecimalSpelling(from, exponent)
        }

        return at
    }

    // Keeps one zero before a decimal point or exponent, and removes only redundant zeros.
    mtd checkDecimalSpelling(from, exponent: [*] const u8)
    {
        var first = from
        while first[0] == '0'
        {
            let next = first + (first[1] == '_' ? 2 : 1)
            if not isDigit(next[0])
            {
                break
            }

            first = next
        }

        let upper = exponent[0] == 'E'
        if first != from
        {
            let length = cast(u32, first - from)
            .report(.LexErrLeadingZero, from, length)
            .diagnostics.edit(length, "")
            if upper
            {
                .diagnostics.items.backPtr().edits.add({cast(u32, exponent - .first), 1, "e"})
            }
        }
        else if upper
        {
            .report(.LexErrNumberMarkerCase, exponent, 1, "e")
            .diagnostics.edit(1, "e")
        }
    }

    // Steps over the digits that follow a decimal point or an exponent.
    mtd skipDecimals(from: [*] const u8, count: *u32)->[*] const u8
    {
        if from[0] == '_'
        {
            .report(.LexErrLeadingNumSep, from, 1)
        }

        var separated: bool
        let at = .skipDigits(from, .Decimal, ref separated, count)
        if separated
        {
            .report(.LexErrTrailingNumSep, at - 1, 1)
        }

        return at
    }

    mtd lexSymbol(at: [*] const u8, kind: *TokenKind)->[*] const u8
    {
        let next   = at[1]
        var length = 1_u32
        var result = TokenKind.Invalid
        switch at[0]
        {
        case '(':
            result = .SymLeftParen

        case ')':
            result = .SymRightParen

        case '[':
            result = .SymLeftBracket

        case ']':
            result = .SymRightBracket

        case '{':
            result = .SymLeftCurly

        case '}':
            result = .SymRightCurly

        case ',':
            result = .SymComma

        case ';':
            result = .SymSemiColon

        case ':':
            result = .SymColon

        case '@':
            result = .SymAt

        case '~':
            result = .SymTilde

        case '\\':
            result = .SymBackSlash

        case '.':
            if next != '.'
            {
                result = .SymDot
            }
            else if at[2] == '.'
            {
                length = 3
                result = .SymDotDotDot
            }
            else
            {
                length = 2
                result = .SymDotDot
            }

        case '?':
            result = pick(next == '.', .SymQuestionDot, .SymQuestion, ref length)

        case '+':
            result = pick(next == '=', .SymPlusEqual, .SymPlus, ref length)

        case '*':
            result = pick(next == '=', .SymAsteriskEqual, .SymAsterisk, ref length)

        case '/':
            result = pick(next == '=', .SymSlashEqual, .SymSlash, ref length)

        case '%':
            result = pick(next == '=', .SymPercentEqual, .SymPercent, ref length)

        case '^':
            result = pick(next == '=', .SymCircumflexEqual, .SymCircumflex, ref length)

        case '!':
            result = pick(next == '=', .SymBangEqual, .SymBang, ref length)

        case '=':
            result = next == '>' ? pick(true, .SymEqualGreater, .SymEqual, ref length) :
                     pick(next == '=', .SymEqualEqual, .SymEqual, ref length)

        case '-':
            result = next == '>' ? pick(true, .SymMinusGreater, .SymMinus, ref length) :
                     pick(next == '=', .SymMinusEqual, .SymMinus, ref length)

        case '&':
            result = next == '&' ? pick(true, .SymAmpersandAmpersand, .SymAmpersand, ref length) :
                     pick(next == '=', .SymAmpersandEqual, .SymAmpersand, ref length)

        case '|':
            result = next == '|' ? pick(true, .SymPipePipe, .SymPipe, ref length) :
                     pick(next == '=', .SymPipeEqual, .SymPipe, ref length)

        case '<':
            if next == '=' and at[2] == '>'
            {
                length = 3
                result = .SymLessEqualGreater
            }
            else if next == '<' and at[2] == '='
            {
                length = 3
                result = .SymLowerLowerEqual
            }
            else if next == '<'
            {
                length = 2
                result = .SymLowerLower
            }
            else
            {
                result = pick(next == '=', .SymLessEqual, .SymLess, ref length)
            }

        case '>':
            if next == '>' and at[2] == '='
            {
                length = 3
                result = .SymGreaterGreaterEqual
            }
            else if next == '>'
            {
                length = 2
                result = .SymGreaterGreater
            }
            else
            {
                result = pick(next == '=', .SymGreaterEqual, .SymGreater, ref length)
            }

        default:
            length = .reportInvalidCharacter(at)
        }

        deref kind = result
        return at + length
    }

    // Reports a character no token can start with, and returns its byte length.
    mtd reportInvalidCharacter(at: [*] const u8)->u32
    {
        let decoded = Utf8.decodeRune(Swag.makeSlice(at, cast(u64, .end - at)))
        if decoded.c == Utf8.RuneError and decoded.eat == 1
        {
            .report(.LexErrNotUtf8, at, 1)
        }
        else
        {
            .report(.LexErrInvalidChar, at, decoded.eat, Format.toString("%{X04}", cast(u32, decoded.c)))
        }

        return decoded.eat
    }
}

// Chooses between a two-character symbol and its one-character prefix.
#[Swag.Inline]
private func pick(isLong: bool, long, short: TokenKind, length: *u32)->TokenKind
{
    if isLong
    {
        deref length = 2
        return long
    }

    return short
}

#[Swag.Inline]
private func isDigitOf(c: u8, base: NumberBase)->bool
{
    switch base
    {
    case .Binary:  return isBinDigit(c)
    case .Decimal: return isDigit(c)
    default:       return isHexDigit(c)
    }
}

#[Swag.Inline]
private func findKeyword(bytes: Simd.U8x16, length: u64)->TokenKind
{
    let word  = bytes & Simd.load(cast([*] const u8, ref PrefixMasks[16 - length]))
    let parts = cast #bit(Simd.U64x2, word)
    let kind  = Keywords.slots[Keywords.slotOf(parts[0], parts[1])]
    let text  = Simd.load(cast([*] const u8, ref Keywords.texts[cast(u64, kind)][0]))
    return Simd.allTrue(text == word) ? kind : TokenKind.Identifier
}

private func skipIdentifier(from: [*] const u8)->[*] const u8
{
    var at = from
    for
    {
        let others = ~identifierMask(Simd.load(at)) & 0xFFFF
        if others
        {
            return at + trailingZeros(others)
        }

        at += 16
    }
}

private func skipSpaces(from: [*] const u8, flags: *TokenFlags)->[*] const u8
{
    var at = from
    for
    {
        let bytes  = Simd.load(at)
        let others = ~spaceMask(bytes) & 0xFFFF
        let skip   = others ? cast(u32, trailingZeros(others)) : 16
        if eolMask(bytes) & ((1_u32 << skip) - 1)
        {
            deref flags |= .EolBefore
        }

        at += skip
        if others
        {
            return at
        }
    }
}

// Returns the compiler word nearest to `word`, or an empty string when none is near enough.
private func findClosestCompilerWord(word: string)->string
{
    var search = NameSearch{text: word}
    for kind in TokenKind where kind.isCompiler() and kind != .SharpIdentifier and not kind.isCompilerUniq()
    {
        search.add(kind.spelling())
    }

    return search.result()
}

// Tells what the condition of a `#global if` is worth before the source is parsed.
private enum GlobalCondition { Unknown, False, True }

// Reads raw text to evaluate a `#global if`.
private struct ConditionReader
{
    at: [*] const u8
}

private impl ConditionReader
{
    mtd skipBlanks()
    {
        while isBlank(.at[0])
        {
            .at += 1
        }
    }

    mtd word()->string
    {
        let start = .at
        if .at[0] == '#'
        {
            .at += 1
        }

        .at = skipIdentifier(.at)
        return Swag.makeString(start, cast(u64, .at - start))
    }

    mtd accept(text: string)->bool
    {
        for i in text.count where .at[i] != text[i]
        {
            return false
        }

        .at += text.count
        return true
    }

    // Returns whether nothing continues the condition: a combined one is left to the semantic pass.
    mtd isFinished()->bool
    {
        for
        {
            while isSpace(.at[0])
            {
                .at += 1
            }

            if .at[0] != '/'
            {
                break
            }

            if .at[1] == '/'
            {
                while .at[0] and .at[0] != '\n' and .at[0] != '\r'
                {
                    .at += 1
                }
            }
            else if .at[1] != '*' or not .skipComment()
            {
                return false
            }
        }

        if .at[0] == 0 or .at[0] == '#' or .at[0] == ';'
        {
            return true
        }

        switch .word()
        {
        case "", "and", "or", "orelse", "as", "is": return false
        default: return true
        }
    }

    mtd skipComment()->bool
    {
        var depth = 0_u32
        while .at[0]
        {
            if .accept("/*")
            {
                depth += 1
            }
            else if .accept("*/")
            {
                depth -= 1
                if depth == 0
                {
                    return true
                }
            }
            else
            {
                .at += 1
            }
        }

        return false
    }
}

// Evaluates the few conditions that need no declaration, so that an excluded source costs nothing.
private func evaluateGlobalIf(at: [*] const u8, options: *const LexOptions)->GlobalCondition
{
    var reader = ConditionReader{at}
    reader.skipBlanks()
    if reader.word() != "if"
    {
        return .Unknown
    }

    reader.skipBlanks()
    let subject = reader.word()
    var value   = subject == "true"
    if subject != "true" and subject != "false"
    {
        if subject != "#os" and subject != "#command"
        {
            return .Unknown
        }

        reader.skipBlanks()
        let isDifferent = reader.accept("!=")
        if not isDifferent and not reader.accept("==")
        {
            return .Unknown
        }

        reader.skipBlanks()
        if not reader.accept(subject == "#os" ? "Swag.TargetOs." : "Swag.CompilerCommand.")
        {
            return .Unknown
        }

        switch reader.word()
        {
        case "Windows": value = options.os == .Windows
        case "Linux":   value = options.os == .Linux
        case "Test":    value = options.command == .Test
        case "Format":  value = options.command == .Format
        case "Build":   value = options.command == .Build
        default:        return .Unknown
        }

        value = value != isDifferent
    }

    if not reader.isFinished()
    {
        return .Unknown
    }

    return value ? .True : .False
}
