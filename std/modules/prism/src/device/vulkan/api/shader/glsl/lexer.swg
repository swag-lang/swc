#global internal
#global namespace Vulkan.Shader.Glsl

using Core, Core.Math

// Turns characters into tokens. It knows neither directives nor macros.
//
// Tokens take from the source what an expansion or a paste needs: `line` is the offset of the
// text of a literal, zero for a name.
struct Lexer
{
    source: *const Source
    stream: *TokenStream
    begin:  [*] const u8     // Text of the definitions, then of the shader.
    at:     [*] const u8     // Next character.
    limit:  [*] const u8     // The line feed that ends the text.
    line:   u32 = 1
    depth:  u32     // Open `#if` groups: glslang checks literals less inside one.

    // Line of the directive being read, zero outside of one: its last token is on the next line.
    directiveLine: u32

    // Definition of the source being read, null once in its text.
    definition: maybe *const Define
}

impl Lexer
{
    mtd const error(message: string)->CompileError
    {
        if let definition = .definition
        {
            return definitionError(.source, definition, message)
        }

        return shaderError(.source, .directiveLine ? .directiveLine : .line, message)
    }

    // Returns the next token of the text: `Newline` at the end of a line, `EndOfFile` for good at
    // the end.
    mtd next()->Token fail
        where ends any TokenStream.names.entries
        where ends any TokenStream.names.slots
        where ends any TokenStream.wide
    {
        var flags: TokenFlags
        while true
        {
            let at    = .at
            let value = at[0]
            switch CharClasses[value]
            {
            case .Letter:
                let block = Simd.load(at)
                let bytes = nameBytes(block)
                if bytes != 0xFFFF
                {
                    let length = cast(u64, Math.trailingZeros(~bytes))
                    if at[length] != '\\'
                    {
                        .at = at + length
                        let name = .stream.names.find(keepBytes(block, length), Swag.makeString(at, length))
                        return {.Identifier, flags, name, 0}
                    }
                }

                return try .longName(flags)

            case .Blank:
                flags = .Spaced
                if at[1] > ' ' and value != '\\'
                {
                    .at = at + 1
                }
                else if value == '\r'
                {
                    .at = at + 1
                }
                else if value == '\\'
                {
                    if not isSplice(at)
                    {
                        .at = at + 1
                        return {.Unknown, flags, value, 0}
                    }

                    .at   = at + (at[1] == '\r' ? 3 : 2)
                    .line += 1
                }
                else
                {
                    .at = skipBlanks(at)
                }

            case .Punctuation:
                .at = at + 1
                return {Punctuation[value], flags, 0, 0}

            case .LineFeed:
                .at   = at + 1
                .line += 1
                return {.Newline, flags, 0, 0}

            case .Digit:
                return try .number(flags)

            case .Dot:
                if CharClasses[at[1]] == .Digit
                {
                    return try .number(flags)
                }

                .at = at + 1
                return {.Dot, flags, 0, 0}

            case .Slash:
                if at[1] == '\\' and isSplice(at + 1)
                {
                    return try .splicedOperator(flags)
                }

                if at[1] == '/'
                {
                    flags = .Spaced
                    .skipLineComment()
                }
                else if at[1] == '*'
                {
                    flags = .Spaced
                    try .skipBlockComment(at + 2)
                }
                else
                {
                    return try .operator(flags)
                }

            case .Operator:
                return try .operator(flags)

            case .Quote:
                return try .text(flags)

            case .End:
                if at > .limit
                {
                    return {.EndOfFile, flags, 0, 0}
                }

                .at = at + 1
                return {.Unknown, flags, 0, 0}

            case .Unknown:
                .at = at + 1
                return {.Unknown, flags, value, 0}
            }
        }
    }

    // Skips the rest of the line, then its end.
    mtd skipLine() fail
        where ends any TokenStream.names.entries
        where ends any TokenStream.names.slots
        where ends any TokenStream.wide
    {
        while true
        {
            let token = try .next()
            if token.kind == .Newline or token.kind == .EndOfFile
            {
                return
            }
        }
    }

    // Moves after the `#` of the next line that is a directive, wherever this line stops, or to the
    // end of the text and returns false.
    mtd seekDirective()->bool fail
    {
        let hashes     = Simd.splatWide('#'_u8)
        let slashes    = Simd.splatWide('/'_u8)
        let stars      = Simd.splatWide('*'_u8)
        let feeds      = Simd.splatWide('\n'_u8)
        var at         = .at
        var commentEnd = at     // Text before it is out of the way.
        while at < .limit
        {
            let block    = Simd.loadWide(at)
            let comments = (block == slashes) & (Simd.loadWide(at + 1) == stars)
            let found    = Simd.bitmask((block == hashes) | comments)
            let lines    = Simd.bitmask(block == feeds)
            if not found
            {
                .line += Math.countOnes(lines)
                at    += 32
                continue
            }

            let place = at + Math.trailingZeros(found)
            .line += Math.countOnes(lines & ((found & (0 - #wrap found)) - 1))
            at    = place + 1
            if place[0] == '#'
            {
                if startsLine(place)
                {
                    .at = at
                    return true
                }

                continue
            }

            if isInLineComment(place, commentEnd)
            {
                .at = at
                .skipLineComment()
                at         = .at
                commentEnd = at
                continue
            }

            try .skipBlockComment(place + 2)
            at         = .at
            commentEnd = at
            let next = skipBlanks(at)
            if next[0] == '#' and startsLine(place)
            {
                .at = next + 1
                return true
            }
        }

        .at = .limit
        return false
    }

    // Moves to the line feed that ends the comment. A backslash carries it to the next line.
    mtd skipLineComment()
    {
        var end = lineEnd(.at)
        while end != .limit and endsWithSplice(end)
        {
            .line += 1
            end   = lineEnd(end + 1)
        }

        .at = end
    }

    // Moves after the comment whose text starts at `from`.
    mtd skipBlockComment(from: [*] const u8) fail
        where .at keeps from
    {
        let line = .line
        let end  = blockCommentEnd(from, .limit, ref .line)
        if not end
        {
            .line = line
            fail .error("the comment has no '*/'")
        }

        .at = end
    }
}

private impl Lexer
{
    // Reads a name of 16 characters or more, or one a backslash cuts.
    mtd longName(flags: TokenFlags)->Token fail
    {
        let start = .at
        let end   = nameEnd(start)
        if end[0] == '\\' and isSplice(end)
        {
            let text = try .splicedText()
            .moveAfterSplices(start, text.count)
            return {.Identifier, flags, .stream.names.intern(text), 0}
        }

        let length = end - start
        if length > MaxNameLength
        {
            fail .error("the name is too long")
        }

        .at = end
        let text = Swag.makeString(start, cast(u64, length))
        return {.Identifier, flags, .stream.names.findText(text), 0}
    }

    mtd number(flags: TokenFlags)->Token fail
    {
        let start   = .at
        var literal = readLiteral(start, .depth != 0)
        .at = literal.end
        if .at[0] == '\\' and isSplice(.at)
        {
            .at = start
            let text = try .splicedText()
            literal = readLiteral(text.buffer, .depth != 0)
            .moveAfterSplices(start, literal.end - text.buffer)
        }

        if literal.error.count
        {
            fail .error(literal.error)
        }

        var token = try .literalToken(literal)
        token.flags = flags
        token.line  = cast(u32, start - .begin)
        return token
    }

    mtd operator(flags: TokenFlags)->Token fail
    {
        let at = .at
        if at[1] == '\\' or (at[1] == at[0] and at[2] == '\\')
        {
            return try .splicedOperator(flags)
        }

        let {kind, length} = readOperator(at)
        .at = at + length
        return {kind, flags, 0, 0}
    }

    // Reads an operator, or a comment, that a backslash can cut.
    mtd splicedOperator(flags: TokenFlags)->Token fail
    {
        var bytes: [4] u8
        for index in 3
        {
            bytes[index] = .afterSplices(.at, index)[0]
        }

        if bytes[0] == '/' and (bytes[1] == '/' or bytes[1] == '*')
        {
            .moveAfterSplices(.at, 2)
            if bytes[1] == '/'
            {
                .skipLineComment()
            }
            else
            {
                try .skipBlockComment(.at)
            }

            var token = try .next()
            token.flags |= .Spaced
            return token
        }

        let {kind, length} = readOperator(bytes.buffer)
        .moveAfterSplices(.at, length)
        return {kind, flags, 0, 0}
    }

    // Returns the word or number at the current place without the ends of line that cut it.
    mtd splicedText()->string fail
    {
        var bytes: [MaxNameLength + 1] u8
        var count: u64
        var at = .at
        while true
        {
            while isSplice(at)
            {
                at += at[1] == '\r' ? 3 : 2
            }

            let kind = CharClasses[at[0]]
            let sign = (at[0] == '+' or at[0] == '-') and count and (bytes[count - 1] | 32) == 'e'
            if kind != .Letter and kind != .Digit and kind != .Dot and not sign
            {
                break
            }

            if kind == .Dot and CharClasses[bytes[0]] == .Letter
            {
                break
            }

            if count == MaxNameLength
            {
                fail .error("the name is too long")
            }

            bytes[count] = at[0]
            count        += 1
            at           += 1
        }

        bytes[count] = 0
        return .stream.names.texts.copy(Swag.makeString(bytes.buffer, count + 1))[0 until count]
    }

    // Returns the place `count` characters after `from`, over the cut lines around them.
    mtd afterSplices(from: [*] const u8, count: u64)->[*] const u8
    {
        var at = from
        for count
        {
            while isSplice(at)
            {
                at += at[1] == '\r' ? 3 : 2
            }

            at += 1
        }

        while isSplice(at)
        {
            at += at[1] == '\r' ? 3 : 2
        }

        return at
    }

    mtd moveAfterSplices(from: [*] const u8, count: u64)
    {
        .at   = .afterSplices(from, count)
        .line += countLines(from, .at)
    }

    // Reads the text between quotes. Only a directive or an extension has a use for it.
    mtd text(flags: TokenFlags)->Token fail
    {
        let start = .at + 1
        var end   = start
        while end[0] != '"'
        {
            if end[0] == '\n' or end >= .limit
            {
                fail .error("the text has no closing quote")
            }

            end += end[0] == '\\' and end[1] != '\n' and end[1] != '\r' ? 2 : 1
        }

        .at = end + 1
        return {.StringLiteral, flags, .stream.names.intern(Swag.makeString(start, end - start)), 0}
    }
}

impl Lexer
{
    // Returns the text of a number the lexer has read.
    mtd literalText(token: Token)->string fail
    {
        let at = .at
        .at = .begin + token.line
        let text = try .splicedText()
        .at = at
        return text[0 until readLiteral(text.buffer, true).end - text.buffer]
    }

    // Returns the token of a number, whose wide bits go to the stream.
    mtd literalToken(literal: Literal)->Token fail
        where ends any TokenStream.wide
    {
        switch literal.kind
        {
        case .IntLiteral, .UIntLiteral:
            return {kind: literal.kind, value: cast(u32, literal.bits)}

        case .Int16Literal:
            try .requireLiteral(.ExplicitTypes | .ExplicitTypesInt16, "16-bit integer")
            return {kind: literal.kind, value: cast(u32, ((literal.bits & 0xFFFF ^ 0x8000) - #wrap 0x8000) & 0xFFFFFFFF)}

        case .UInt16Literal:
            try .requireLiteral(.ExplicitTypes | .ExplicitTypesInt16, "16-bit integer")
            return {kind: literal.kind, value: cast(u32, literal.bits & 0xFFFF)}

        case .Int64Literal, .UInt64Literal:
            try .requireLiteral(.ExplicitTypes | .ExplicitTypesInt64 | .GpuShaderInt64, "64-bit integer")

        case .Float16Literal:
            try .requireLiteral(.ExplicitTypes | .ExplicitTypesFloat16, "16-bit float")

        default:
            break
        }

        .stream.wide.add(literal.bits)
        return {kind: literal.kind, value: cast(u32, .stream.wide.count - 1)}
    }

    private mtd requireLiteral(extensions: Extensions, name: string) fail
    {
        if .depth == 0 and not (.stream.extensions & extensions)
        {
            fail .error(Format.toString("a % literal needs an extension the shader does not enable", name))
        }
    }
}

private func countLines(from, end: [*] const u8)->u32
{
    var count: u32
    for index in end - from
    {
        count += from[index] == '\n' ? 1 : 0
    }

    return count
}

// Returns whether only blanks precede `place` on its line.
private func startsLine(place: [*] const u8)->bool
{
    var at = place - 1
    while at[0] == ' ' or at[0] == '\t'
    {
        at -= 1
    }

    return at[0] == 0 or (at[0] == '\n' and not endsWithSplice(at))
}

// Returns whether a `//` between the start of the line and `place` hides it. Nothing before
// `floor` counts.
private func isInLineComment(place, floor: [*] const u8)->bool
{
    var at = place
    while at > floor
    {
        at -= 1
        if at[0] == '\n' and not endsWithSplice(at)
        {
            return false
        }

        if at[0] == '/' and at[1] == '/'
        {
            return true
        }
    }

    return false
}

// Returns whether the line feed at `end` follows a backslash.
#[Swag.Inline]
private func endsWithSplice(end: [*] const u8)->bool
{
    let last = end - 1
    return last[0] == '\\' or (last[0] == '\r' and (last - 1)[0] == '\\')
}

// An operator and the operators it becomes with a second or third character.
private struct OperatorForms
{
    single:     TokenKind
    withEqual:  TokenKind     // Followed by `=`.
    doubled:    TokenKind     // Written twice.
    twiceEqual: TokenKind     // Written twice, then `=`.
}

private const Operators = #run
{
    var result: [128] OperatorForms
    result['+'_u8] = {.Plus, .PlusEqual, .PlusPlus, .EndOfFile}
    result['-'_u8] = {.Minus, .MinusEqual, .MinusMinus, .EndOfFile}
    result['*'_u8] = {.Star, .StarEqual, .EndOfFile, .EndOfFile}
    result['/'_u8] = {.Slash, .SlashEqual, .EndOfFile, .EndOfFile}
    result['%'_u8] = {.Percent, .PercentEqual, .EndOfFile, .EndOfFile}
    result['<'_u8] = {.Less, .LessEqual, .LeftShift, .LeftShiftEqual}
    result['>'_u8] = {.Greater, .GreaterEqual, .RightShift, .RightShiftEqual}
    result['='_u8] = {.Equal, .EqualEqual, .EndOfFile, .EndOfFile}
    result['!'_u8] = {.Bang, .BangEqual, .EndOfFile, .EndOfFile}
    result['&'_u8] = {.Ampersand, .AndEqual, .AndAnd, .EndOfFile}
    result['|'_u8] = {.Pipe, .OrEqual, .OrOr, .EndOfFile}
    result['^'_u8] = {.Caret, .XorEqual, .XorXor, .EndOfFile}
    return result
}

// Reads the longest operator at `at`.
#[Swag.Inline]
func readOperator(at: [*] const u8)->{ kind: TokenKind, length: u64 }
{
    let forms = ref Operators[at[0]]
    if at[1] == '='
    {
        return {forms.withEqual, 2}
    }

    if at[1] == at[0] and forms.doubled != .EndOfFile
    {
        if at[2] == '=' and forms.twiceEqual != .EndOfFile
        {
            return {forms.twiceEqual, 3}
        }

        return {forms.doubled, 2}
    }

    return {forms.single, 1}
}
