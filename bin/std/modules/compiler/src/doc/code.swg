#global internal
#global namespace Doc

using Core

// Appends a block of plain text, without its first and its last blank lines. Nothing is left of a blank text.
func appendPlainBlock(html: *String, code: string)
{
    let range = filledLines(code)
    if range.first < range.last
    {
        html.append("<div class=\"code-block\"><span class=\"SCde\">")
        appendEscaped(html, cut(code, range.first, range.last))
        html.append("</span></div>\n")
    }
}

// Appends a block of Swag code, without its first and its last blank lines. Nothing is left of a blank text.
//
// Each word that looks like the name of a type or of a constant is a link when `links` knows it.
func appendCodeBlock(html: *String, code: string, links: *const LinkScope)
{
    appendColored(html, code, links, [], true)
}

// Appends the signature of a declaration, where `references` locate the words to link, in the order of the text.
func appendSignature(html: *String, code: string, links: *const LinkScope, references: [..] const CodeReference)
{
    appendColored(html, code, links, references, false)
}

private func appendColored(html: *String, code: string, links: *const LinkScope, references: [..] const CodeReference, asksNames: bool)
{
    let range = filledLines(code)
    if range.first < range.last
    {
        var painter = CodePainter{html, cut(code, 0, range.last), links, references, range.first, asksNames, false}
        painter.run()
    }
}

// Returns where the first line with a text starts, and where the last one ends.
private func filledLines(code: string)->{ first: u64, last: u64 }
{
    var result: #returntype
    for i in code.count where not isSpace(code[i])
    {
        result.last = i + 1
    }

    if result.last == 0
    {
        return result
    }

    for i in result.last
    {
        if code[i] == '\n'
        {
            result.first = i + 1
        }
        else if not isSpace(code[i])
        {
            break
        }
    }

    // The blanks after the last word stay.
    while result.last < code.count and code[result.last] != '\n'
    {
        result.last += 1
    }

    if code[result.last - 1] == '\r'
    {
        result.last -= 1
    }

    return result
}

private func colorOf(kind: TokenKind)->string
{
    switch kind
    {
    case .KwdMe: return "STpe"

    case .CompilerInclude, .CompilerCode, .CompilerType, .CompilerHasTag,
         .CompilerGetTag, .CompilerRunes, .CompilerSafety, .CompilerSanity:
        return "SItr"

    case .CompilerRun, .CompilerFuncTest, .CompilerFuncInit,
         .CompilerFuncDrop, .CompilerFuncMain, .CompilerFuncPreMain:
        return "SFct"

    case .CompilerDefined, .CompilerOffsetOf, .CompilerAlignOf,
         .CompilerSizeOf, .CompilerTypeOf, .CompilerKindOf, .CompilerStringOf:
        return "SItr"

    case .CompilerNameOf, .CompilerFullNameOf,
         .CompilerIsConstExpr, .CompilerLocation, .CompilerDeclType:
        return "SItr"

    default: break
    }

    if kind.isModifier() or kind.isCompilerUniq()
    {
        return "SItr"
    }

    if kind.isLogic()
    {
        return "SLgc"
    }

    if kind.isType()
    {
        return "STpe"
    }

    return kind.isKeyword() ? "SKwd" : kind.isCompiler() ? "SCmp" : ""
}

// Writes the words of a sample in the colors of their classes.
//
// It reads the text on its own, not through the lexer: a sample can hold anything, and its comments have a color.
private struct CodePainter
{
    html:       *String
    code:       string
    links:      *const LinkScope
    references: [..] const CodeReference     // Those that are not written yet
    at:         u64      // First byte that is not written yet
    asksNames:  bool     // No reference is known: ask for the names
    isColored:  bool     // The text goes in a span of its own color
}

private impl CodePainter
{
    mtd run()
    {
        while .references.count and .references[0].offset < .at
        {
            .references = .references[1 to]
        }

        const Open = "<span class=\"SCde\">"
        .html.append("<div class=\"code-block\">")
        let first = .html.length
        .html.append(Open)
        if .paint()
        {
            .html.append("</span>")
        }
        else
        {
            .html.remove(first, Open.count)
        }

        .html.append("</div>\n")
    }

    // Writes the text and returns whether a part of it has no color of its own.
    //
    // It stops at the first byte that is not a character, as the C++ compiler does.
    mtd paint()->bool
    {
        var hasPlainText = false
        while .at < .code.count
        {
            let start = .at
            let c     = .code[start]
            if hasAt(.code, start, "/*")
            {
                .paintUntil("SCmt", .endOfComment(start + 2))
            }
            else if hasAt(.code, start, "//")
            {
                .paintUntil("SCmt", .endOfLine(start + 2))
            }
            else if hasAt(.code, start, "#[")
            {
                .paintAttribute()
            }
            else if hasAt(.code, start, "#\"")
            {
                let stop = find(.code, "\"#", start + 1)
                .paintUntil("SStr", stop == Swag.U64.Max ? .code.count : stop + 2)
            }
            else if c == '"'
            {
                .paintUntil("SStr", .endOfString(start + 1))
            }
            else if isDigit(c)
            {
                .paintUntil("SNum", .endOfNumber(start))
            }
            else if isWordStart(c) or c == '#'
            {
                hasPlainText = .paintWord() or hasPlainText
            }
            else
            {
                let length = c < 0x80 ? cast(u64, c != 0) : sequenceLength(.code, start)
                if length == 0
                {
                    break
                }

                hasPlainText = true
                .writeUntil(start + length)
            }
        }

        return hasPlainText
    }

    // Writes the text up to `stop`, with the links of its known references.
    mtd writeUntil(stop: u64)
    {
        while .references.count and .references[0].offset < stop
        {
            let reference = ref .references[0]
            let first     = cast(u64, reference.offset)
            if first >= .at and first + reference.length <= .code.count
            {
                .appendText(first)
                .at = first + reference.length
                .links.appendNamedLink(.html, reference.name, cut(.code, first, .at))
            }

            .references = .references[1 to]
        }

        if .at < stop
        {
            .appendText(stop)
            .at = stop
        }
    }

    // Writes the text up to `stop`, which has no link.
    //
    // The C++ compiler encodes each byte of a colored text as a character, so a comment or a string that is not in
    // ASCII comes out unreadable. The pages have to be the same as long as both compilers write them.
    mtd appendText(stop: u64)
    {
        let first = .html.length
        appendEscaped(.html, cut(.code, .at, stop))
        if .isColored and not isAscii(cut(deref .html, first))
        {
            let text = String.from(cut(deref .html, first))
            .html.removeBack(text.length)
            for c in text
            {
                .html.append(cast(rune, c))
            }
        }
    }

    mtd open(color: string)
    {
        .html.append("<span class=\"")
        .html.append(color)
        .html.append("\">")
        .isColored = true
    }

    mtd close()
    {
        .html.append("</span>")
        .isColored = false
    }

    mtd paintUntil(color: string, stop: u64)
    {
        .open(color)
        .writeUntil(stop)
        .close()
    }

    // Writes a word, and returns whether it has no color.
    mtd paintWord()->bool
    {
        var stop = .at + 1
        while stop < .code.count and isWordPart(.code[stop])
        {
            stop += 1
        }

        let word  = cut(.code, .at, stop)
        let next  = stop < .code.count ? .code[stop] : 0_u8
        var color = colorOf(findReservedWord(word))
        if color.count == 0
        {
            color = word[0] == '#' ? "SInv" : ""
        }

        if color.count == 0
        {
            color = word == "Swag" and next == '.' ? "SNsp" : next == '(' or next == '\'' ? "SFct" : isUpper(word[0]) ? "SCst" : ""
        }

        if color.count == 0
        {
            .writeUntil(stop)
            return true
        }

        .open(color)
        if .asksNames and (color == "SCst" or color == "STpe") and .links.appendLink(.html, word)
        {
            .at = stop
        }
        else
        {
            .writeUntil(stop)
        }

        .close()
        return false
    }

    // Writes a list of attributes, where the name of the `Swag` namespace has its own color.
    mtd paintAttribute()
    {
        .open("SAtr")
        let first = .at + 2
        var at    = first
        var depth = 1_u32
        while depth and at < .code.count
        {
            let c = .code[at]
            if c == 'S' and hasAt(.code, at, "Swag.") and (at == first or not isWordPart(.code[at - 1]))
            {
                .writeUntil(at)
                .close()
                .paintUntil("SNsp", at + 4)
                at += 5
                .writeUntil(at)
                .open("SAtr")
                continue
            }

            if c == '"'
            {
                at = .endOfString(at + 1)
                continue
            }

            depth += c == '[' ? 1 : 0
            depth -= c == ']' ? 1 : 0
            at    += 1
        }

        .writeUntil(at)
        .close()
    }

    mtd const endOfLine(from: u64)->u64
    {
        for at in from until .code.count
        {
            if .code[at] == '\n' or .code[at] == '\r'
            {
                return at
            }
        }

        return .code.count
    }

    // Returns the end of a comment, which can hold others.
    mtd const endOfComment(from: u64)->u64
    {
        var at    = from
        var depth = 1_u32
        while at < .code.count
        {
            if hasAt(.code, at, "/*")
            {
                depth += 1
                at    += 2
            }
            else if hasAt(.code, at, "*/")
            {
                depth -= 1
                at    += 2
                if depth == 0
                {
                    break
                }
            }
            else
            {
                at += 1
            }
        }

        return at
    }

    mtd const endOfString(from: u64)->u64
    {
        var at = from
        while at < .code.count and .code[at] != '"'
        {
            at += .code[at] == '\\' ? 2 : 1
        }

        return Math.min(at + 1, .code.count)
    }

    mtd const endOfNumber(from: u64)->u64
    {
        func isHexDigit(c: u8)->bool => isDigit(c) or ((c | 0x20) - #wrap 'a') <= 5

        let code   = .code
        let prefix = from + 1 < code.count ? code[from + 1] | 0x20 : 0
        var at     = from
        if code[from] == '0' and (prefix == 'b' or prefix == 'x')
        {
            at += 2
            while at < code.count and (code[at] == '_' or (prefix == 'x' ? isHexDigit(code[at]) : code[at] == '0' or code[at] == '1'))
            {
                at += 1
            }

            return at
        }

        at = .endOfDigits(from)
        if at < code.count and code[at] == '.'
        {
            at = .endOfDigits(at + 1)
        }

        if at < code.count and code[at] | 0x20 == 'e'
        {
            at += 1
            at += at < code.count and (code[at] == '-' or code[at] == '+') ? 1 : 0
            at = .endOfDigits(at)
        }

        return at
    }

    mtd const endOfDigits(from: u64)->u64
    {
        var at = from
        while at < .code.count and (isDigit(.code[at]) or .code[at] == '_')
        {
            at += 1
        }

        return at
    }
}

// Returns the kind of a reserved word, or [[Compiler.TokenKind.Identifier]].
func findReservedWord(word: string)->TokenKind
{
    if word.count > KeywordTable.MaxLength
    {
        return .Identifier
    }

    var parts: [2] u64
    for i in word.count
    {
        parts[i / 8] |= cast(u64, word[i]) << cast(u32, (i % 8) * 8)
    }

    let kind = Keywords.slots[Keywords.slotOf(parts[0], parts[1])]
    return kind.spelling() == word ? kind : .Identifier
}
