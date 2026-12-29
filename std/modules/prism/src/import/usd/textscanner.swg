#global #[Swag.StrictSafety]
#global namespace Usd

using Core, Core.Errors

// Reads the lexical elements of USDA text, skipping the spaces and comments before each one.
struct TextScanner
{
    text:           string
    offset:         u64
    remainingBytes: u64     // Decoded bytes the document can still take, from the limits of the reader.
    maxDepth:       u32     // Deepest nesting of prims and dictionaries.
}

// Reports whether `byte` can be in an identifier. Every byte of a multi-byte UTF-8 character can:
// the letters of other scripts are not told apart from their punctuation.
#[Swag.Inline]
func isIdentifierByte(byte: u8)->bool
{
    let lower = byte | 32
    return (lower >= 'a' and lower <= 'z') or byte == '_' or Latin1.isDigit(byte) or byte >= 0x80
}

// Reports whether `name` is an identifier or, when `namespaced`, several joined by `:`.
func isIdentifier(name: string, namespaced = false)->bool
{
    var isFirst = true
    for index in name.count
    {
        let byte = name[index]
        if namespaced and byte == ':' and not isFirst
        {
            isFirst = true
            continue
        }

        if not isIdentifierByte(byte) or (isFirst and Latin1.isDigit(byte))
        {
            return false
        }

        isFirst = false
    }

    return not isFirst and Utf8.isValid(name)
}

impl TextScanner
{
    // Builds the failure of an invalid document, with the line of the current position.
    mtd const error(format: string, values: ...)->InvalidFormatError
    {
        var line = 1_u64
        for index in Math.min(.offset, .text.count) where .text[index] == '\n'
        {
            line += 1
        }

        return invalidError("USD text line %: %", line, Format.toString(format, values))
    }

    // Counts `size` decoded bytes against the budget.
    mtd charge(size: u64) fail
    {
        if size > .remainingBytes
        {
            fail limitError("USD text holds more values than the limit of the reader")
        }

        .remainingBytes -= size
    }

    // Skips spaces, line ends and comments: `#` and `//` up to the end of the line, and `/* */`.
    mtd skipSpace() fail
    {
        while .offset < .text.count
        {
            let byte = .text[.offset]
            if byte == ' ' or byte == '\n' or byte == '\t' or byte == '\r'
            {
                .offset += 1
                continue
            }

            let next = .offset + 1 < .text.count ? .text[.offset + 1] : 0_u8
            if byte == '/' and next == '*'
            {
                let end = Utf8.indexOf(.text, "*/", .offset + 2)
                if end == Swag.U64.Max
                {
                    fail .error("a comment has no end")
                }

                .offset = end + 2
                continue
            }

            if byte != '#' and (byte != '/' or next != '/')
            {
                return
            }

            while .offset < .text.count and .text[.offset] != '\n'
            {
                .offset += 1
            }
        }
    }

    // Returns the first byte of the next element, zero at the end of the text.
    #[Swag.Inline]
    mtd peek()->u8 fail
    {
        // Spaces and comments start with a byte up to `/`.
        if .offset >= .text.count or .text[.offset] <= '/'
        {
            try .skipSpace()
        }

        return .offset < .text.count ? .text[.offset] : 0_u8
    }

    mtd isAtEnd()->bool fail
    {
        try .skipSpace()
        return .offset >= .text.count
    }

    // Skips the next element when it is the punctuation `byte`.
    #[Swag.Inline]
    mtd accept(byte: u8)->bool fail
    {
        let next = try .peek()
        if next != byte
        {
            return false
        }

        .offset += 1
        return true
    }

    // Skips the punctuation `byte`, which `context` needs.
    #[Swag.Inline]
    mtd require(byte: u8, context: string) fail
    {
        let next = try .peek()
        if next != byte
        {
            fail .error("'%' is missing in %", cast(rune, byte), context)
        }

        .offset += 1
    }

    // Returns the identifier at the current position without skipping it, empty when there is none.
    mtd peekWord()->string fail
    {
        let first = try .peek()
        if not isIdentifierByte(first) or Latin1.isDigit(first)
        {
            return ""
        }

        var end = .offset + 1
        while end < .text.count and isIdentifierByte(.text[end])
        {
            end += 1
        }

        return .text[.offset until end]
    }

    // Skips the next identifier when it is `word`.
    mtd acceptWord(word: string)->bool fail
    {
        let next = try .peekWord()
        if next != word
        {
            return false
        }

        .offset += word.count
        return true
    }

    // Reads an identifier, or several joined by `separator` without spaces, as in `primvars:st`.
    mtd readName(what: string, separator: u8 = 0)->string fail
    {
        let start = try .peekWord()
        if not start.count
        {
            fail .error("% is expected", what)
        }

        let first = .offset
        .offset += start.count
        while separator and .offset < .text.count and .text[.offset] == separator
        {
            .offset += 1
            if .offset == .text.count or
               not isIdentifierByte(.text[.offset]) or
               Latin1.isDigit(.text[.offset])
            {
                fail .error("% has an empty or invalid part", what)
            }

            while .offset < .text.count and isIdentifierByte(.text[.offset])
            {
                .offset += 1
            }
        }

        let name = .text[first until .offset]
        if not Utf8.isValid(name)
        {
            fail .error("% is not valid UTF-8", what)
        }

        return name
    }

    // Reports whether the next element is a quoted string.
    #[Swag.Inline]
    mtd isAtString()->bool fail
    {
        let next = try .peek()
        return next == '"' or next == '\''
    }

    // Reads a string between single, double or tripled quotes. Only the tripled ones hold line ends.
    //
    // Text that is not UTF-8 is read as Latin-1, which old exporters wrote in documentation strings.
    mtd readString(what: string)->String fail
    {
        if not try .isAtString()
        {
            fail .error("% must be a quoted string", what)
        }

        // The quotes.
        let quote    = .text[.offset]
        let isTriple = .offset + 2 < .text.count and
                       .text[.offset + 1] == quote and
                       .text[.offset + 2] == quote
        let width = isTriple ? 3_u64 : 1_u64
        let start = .offset + width
        var end   = start
        for
        {
            if end + width > .text.count or (not isTriple and .text[end] == '\n')
            {
                fail .error("% has no closing quote", what)
            }

            if .text[end] == quote and (not isTriple or (.text[end + 1] == quote and .text[end + 2] == quote))
            {
                break
            }

            end += .text[end] == '\\' ? 2 : 1
        }

        // Tripled quotes may hold quotes at their very end.
        while isTriple and end + 3 < .text.count and .text[end + 3] == quote
        {
            end += 1
        }

        .offset = end + width
        try .charge(end - start)
        return unescape(.text[start until end])
    }

    // Reads an asset path between `@`, or between `@@@` where `\@@@` stands for three signs.
    mtd readAssetPath()->String fail
    {
        try .require('@', "an asset path")
        let isTriple = Utf8.startsWith(.text[.offset to], "@@")
        let closing  = isTriple ? "@@@" : "@"
        if isTriple
        {
            .offset += 2
        }

        var result: String
        var start = .offset
        for
        {
            let byte = .offset < .text.count ? .text[.offset] : 0_u8
            if byte < ' '
            {
                fail .error("an asset path has no closing '@'")
            }

            if isTriple and byte == '\\' and Utf8.startsWith(.text[.offset + 1 to], "@@@")
            {
                result  += .text[start until .offset]
                start   = .offset + 1
                .offset += 4
                continue
            }

            if byte == '@' and Utf8.startsWith(.text[.offset to], closing)
            {
                break
            }

            .offset += 1
        }

        // A path can end with `@` before the closing signs.
        while isTriple and .offset + 3 < .text.count and .text[.offset + 3] == '@'
        {
            .offset += 1
        }

        result  += .text[start until .offset]
        .offset += closing.count
        try .charge(result.count)
        if not Utf8.isValid(result.toSlice())
        {
            fail .error("an asset path is not valid UTF-8")
        }

        return result
    }

    // Reads the text of a path between `<` and `>`.
    mtd readPath()->string fail
    {
        try .require('<', "a path")
        let start = .offset
        while .offset < .text.count and .text[.offset] != '>' and .text[.offset] >= ' '
        {
            .offset += 1
        }

        let result = .text[start until .offset]
        if .offset == .text.count or .text[.offset] != '>' or not Utf8.isValid(result)
        {
            fail .error("a path is not valid")
        }

        .offset += 1
        return result
    }

    // Skips one value of unknown type and returns its source: a word, a number, a string, an asset
    // path, or everything between matching brackets.
    mtd readRaw()->string fail
    {
        let first = try .peek()
        let start = .offset
        if first == '(' or first == '[' or first == '{'
        {
            var depth = 0_u64
            for
            {
                let next = try .peek()
                switch next
                {
                case 0:
                    fail .error("a bracket is not closed")

                case '(', '[', '{':
                    .offset += 1
                    depth   += 1

                case ')', ']', '}':
                    .offset += 1
                    depth   -= 1

                case '"', '\'':
                    discard try .readString("a string")

                case '@':
                    discard try .readAssetPath()

                default:
                    .offset += 1
                }

                if not depth
                {
                    break
                }
            }
        }
        else if first == '"' or first == '\''
        {
            discard try .readString("a string")
        }
        else if first == '@'
        {
            discard try .readAssetPath()
        }
        else if first == '<'
        {
            discard try .readPath()
        }
        else
        {
            while .offset < .text.count and
                  (isIdentifierByte(.text[.offset]) or
                   .text[.offset] == '.' or
                   .text[.offset] == '-' or
                   .text[.offset] == '+')
            {
                .offset += 1
            }
        }

        let result = .text[start until .offset]
        if not result.count or not Utf8.isValid(result)
        {
            fail .error("a value is expected")
        }

        try .charge(result.count)
        return result
    }
}

// Replaces the escapes of the text between two quotes.
private func unescape(source: string)->String
{
    var result: String
    var start = 0_u64
    var at    = 0_u64
    while at < source.count
    {
        if source[at] != '\\' or at + 1 == source.count
        {
            at += 1
            continue
        }

        result += source[start until at]
        let code = source[at + 1]
        at += 2
        switch code
        {
        case 'a':
            result.append(7_u8)

        case 'b':
            result.append(8_u8)

        case 'f':
            result.append(12_u8)

        case 'n':
            result.append('\n'_u8)

        case 'r':
            result.append('\r'_u8)

        case 't':
            result.append('\t'_u8)

        case 'v':
            result.append(11_u8)

        case 'x':

            // Up to two hexadecimal digits.
            var value = 0_u32
            for _ in 2 where at < source.count and Latin1.isHexDigit(source[at])
            {
                let digit = source[at]
                value = value * 16 + (Latin1.isDigit(digit) ? digit - '0' : (digit | 32) - 'a' + 10)
                at    += 1
            }

            result.append(cast(u8, value))

        case '0', '1', '2', '3', '4', '5', '6', '7':

            // Up to three octal digits.
            var value = cast(u32, code - '0')
            for _ in 2 where at < source.count and source[at] >= '0' and source[at] <= '7'
            {
                value = value * 8 + (source[at] - '0')
                at    += 1
            }

            result.append(cast(u8, value & 255))

        default:
            result.append(code)
        }

        start = at
    }

    result += source[start to]
    if Utf8.isValid(result.toSlice())
    {
        return result
    }

    var latin: String
    for byte in result.toSlice()
    {
        latin.append(cast(rune, byte))
    }

    return latin
}
