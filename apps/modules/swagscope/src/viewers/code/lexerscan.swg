#global #[Swag.StrictSafety]
#global namespace Viewers.Code
#global private

using Core, Gui

alias State = GenericLexer.State
alias Style = GenericLexer.Style

// The low byte names the construct. The rest holds nesting depth or a delimiter length.
struct LineState
{
    kind:  State
    count: u32
}

struct CommentSyntax
{
    open:   string = ""
    close:  string = ""
    nested: bool
}

func runeAt(line: *RichEditLine, index: u64)->rune => index < line.length() ? line.runeAt(index) : 0

func matches(line: *RichEditLine, at: u64, text: string)->bool
{
    if at + text.count > line.length()
    {
        return false
    }

    for value, offset in text
    {
        if line.runeAt(at + offset) != value
        {
            return false
        }
    }

    return true
}

func runeAt(line: string, index: u64)->rune => index < line.count ? cast(rune, line[index]) : 0

func matches(line: string, at: u64, text: string)->bool =>
    at <= line.count and Utf8.startsWith(line[at to], text)

func paint(line: *RichEditLine, first, end: u64, style: Style)
{
    for index in first until end
    {
        line.setStyleAt(index, cast(RichEditStyleRef, style))
    }
}

func skipSpaces(line: *RichEditLine, first: u64)->u64
{
    var seek = first
    while Unicode.isSpace(runeAt(line, seek))
    {
        seek += 1
    }

    return seek
}

func isNameStart(c: rune)->bool => Unicode.isLetter(c) or c == '_' or c == '$' or c == '@' or c == '\\'
func isNameRune(c: rune)->bool  => isNameStart(c) or Unicode.isNumber(c)

// Returns the first rune after a run of `character`, including an empty run.
func runEnd(line: *RichEditLine, from: u64, character: rune)->u64
{
    var seek = from
    while runeAt(line, seek) == character
    {
        seek += 1
    }

    return seek
}

// Accepts the significant delimiter of a Lua long bracket. The number of equals signs can be zero.
func longBracketEnd(line: *RichEditLine, from: u64, bracket: rune)->u64
{
    if runeAt(line, from) != bracket
    {
        return from
    }

    let end = runEnd(line, from + 1, '=')
    return runeAt(line, end) == bracket ? end + 1 : from
}

private impl GenericLexer
{
    mtd slashComment()->bool
    {
        switch .language
        {
        case .C, .Cpp, .CSharp, .Java, .JavaScript, .TypeScript, .Go,
             .Rust, .Php, .Json, .Kotlin, .Swift, .Dart, .Shader, .Zig,
             .Scala, .Groovy, .Gradle, .Pascal, .D, .ObjectiveC, .Protobuf:
            return true

        default: return false
        }
    }

    mtd blockSyntax(alternate = false)->CommentSyntax
    {
        if alternate
        {
            return .language == .Pascal ? CommentSyntax{"(*", "*)"} : CommentSyntax{"/+", "+/", true}
        }

        switch .language
        {
        case .Haskell:    return {"{-", "-}", true}
        case .Julia:      return {"#=", "=#", true}
        case .Nim:        return {"#[", "]#", true}
        case .Pascal:     return {"{", "}"}
        case .PowerShell: return {"<#", "#>"}
        case .Matlab:     return {"%{", "%}"}
        case .Sql, .Rust, .Swift, .Kotlin, .Scala: return {"/*", "*/", true}
        case .Css, .Nix:  return {"/*", "*/"}
        default:          break
        }

        return .slashComment() and .language != .Zig ? CommentSyntax{"/*", "*/"} : CommentSyntax{}
    }

    mtd hashComment()->bool
    {
        switch .language
        {
        case .Python, .Ruby, .Shell, .PowerShell, .Perl, .R, .Php, .Yaml, .Toml, .Config, .CMake,
             .Nim, .Elixir, .Julia, .Tcl, .Awk, .GraphQl, .Makefile, .Dockerfile, .Nix, .Vim:
            return true

        default: return false
        }
    }

    mtd startsLineComment(line: *RichEditLine, at, first: u64)->bool
    {
        let value = line.runeAt(at)
        if value == '#' and .hashComment()
        {
            switch .language
            {
            case .Php:
                return runeAt(line, at + 1) != '['

            case .Tcl:
                var previous = at
                while previous > 0 and Unicode.isSpace(line.runeAt(previous - 1))
                {
                    previous -= 1
                }

                return previous == 0 or line.runeAt(previous - 1) == ';'

            case .Shell, .Yaml, .Vim:
                return at == first or
                       Unicode.isSpace(line.runeAt(at - 1)) or
                       (.language == .Shell and Utf8.contains(";|&()", line.runeAt(at - 1)))

            default:
                return true
            }
        }

        if .language == .Batch
        {
            let command = runeAt(line, first) == '@' ? first + 1 : first
            return at == command and
                   (matches(line, at, "::") or
                    (Unicode.toLower(runeAt(line, at)) == 'r' and
                     Unicode.toLower(runeAt(line, at + 1)) == 'e' and
                     Unicode.toLower(runeAt(line, at + 2)) == 'm' and
                     (at + 3 == line.length() or Unicode.isSpace(runeAt(line, at + 3)))))
        }

        return (value == '/' and .slashComment() and matches(line, at, "//")) or
               (value == '-' and
                (.language == .Sql or .language == .Lua or .language == .Haskell) and
                matches(line, at, "--")) or
               (value == ';' and
                (.language == .Assembly or
                 .language == .Clojure or
                 (.language == .Config and at == first))) or
               (value == '%' and (.language == .Erlang or .language == .Matlab or .language == .Latex)) or
               (value == '!' and .language == .Fortran) or
               (value == '\'' and .language == .VisualBasic) or
               (value == '"' and .language == .Vim and at == first)
    }

    mtd isCaseInsensitive()->bool
    {
        switch .language
        {
        case .Sql, .VisualBasic, .Batch, .Assembly, .Fortran,
             .Pascal, .Dockerfile, .PowerShell, .CMake, .Yaml, .Css:
            return true

        default: return false
        }
    }

    mtd hasDataKeys()->bool => .language == .Json or
                               .language == .Yaml or
                               .language == .Toml or
                               .language == .Config or
                               .language == .Css or
                               .language == .GraphQl

    mtd nameRune(value: rune)->bool
    {
        if isNameRune(value)
        {
            return true
        }

        switch .language
        {
        case .Css, .PowerShell: return value == '-'
        case .Haskell: return value == '\''
        case .Nix:     return value == '-' or value == '\''
        case .Clojure: return value == '-' or value == '?' or value == '!' or value == '*' or value == '+' or value == '/'
        default:       return false
        }
    }

    mtd paintWord(line: *RichEditLine, first, end, firstOnLine: u64)
    {
        var word: String
        for index in first until end
        {
            word += line.runeAt(index)
        }

        if .isCaseInsensitive()
        {
            word = word.toLower()
        }

        let next  = skipSpaces(line, end)
        let value = line.runeAt(first)
        let soft  = .language == .Python and (word == "match" or word == "case" or word == "type")
        if .keywords.tryFind(word) and (not soft or (first == firstOnLine and next > end and isNameStart(runeAt(line, next))))
        {
            paint(line, first, end, .Keyword)
        }
        else if runeAt(line, next) == '('
        {
            paint(line, first, end, .Function)
        }
        else if (Unicode.isLatin1(value) and Latin1.isUpper(cast(u8, value))) or
                (.hasDataKeys() and (runeAt(line, next) == ':' or runeAt(line, next) == '='))
        {
            paint(line, first, end, .Type)
        }
    }

    // Keeps a tag and its attribute quote across lines. A greater-than sign closes the tag only
    // outside a value, comment or CDATA section.
    mtd computeMarkup(line: *RichEditLine, state: *LineState)
    {
        var seek = 0_u64
        while seek < line.length()
        {
            let first = seek
            let value = line.runeAt(seek)
            switch state.kind
            {
            case .MarkupComment, .MarkupCdata:
                let comment = state.kind == .MarkupComment
                let close   = comment ? "-->" : "]]>"
                while seek < line.length() and not matches(line, seek, close)
                {
                    seek += 1
                }

                if seek < line.length()
                {
                    seek       += close.count
                    state.kind = .Default
                }

                paint(line, first, seek, comment ? .Comment : .String)

            case .MarkupTag:
                seek += 1
                if value == '"' or value == '\''
                {
                    state.kind = value == '"' ? .MarkupDoubleQuote : .MarkupSingleQuote
                    paint(line, first, seek, .String)
                }
                else
                {
                    paint(line, first, seek, .Keyword)
                    if value == '>'
                    {
                        state.kind = .Default
                    }
                }

            case .MarkupSingleQuote, .MarkupDoubleQuote:
                let quote = state.kind == .MarkupDoubleQuote ? '"' : '\''
                while seek < line.length() and line.runeAt(seek) != quote
                {
                    seek += 1
                }

                if seek < line.length()
                {
                    seek       += 1
                    state.kind = .MarkupTag
                }

                paint(line, first, seek, .String)

            default:
                let next = runeAt(line, seek + 1)
                if value == '<' and matches(line, seek, "<!--")
                {
                    seek       += 4
                    state.kind = .MarkupComment
                    paint(line, first, seek, .Comment)
                }
                else if value == '<' and matches(line, seek, "<![CDATA[")
                {
                    seek       += 9
                    state.kind = .MarkupCdata
                    paint(line, first, seek, .String)
                }
                else
                {
                    seek += 1
                    if value == '<' and (isNameStart(next) or next == '/' or next == '!' or next == '?')
                    {
                        state.kind = .MarkupTag
                        paint(line, first, seek, .Keyword)
                    }
                }
            }
        }
    }

    mtd tripleQuote(quote: rune)->bool
    {
        switch .language
        {
        case .Python, .Dart, .Groovy, .Gradle: return true
        case .Java, .CSharp, .Kotlin, .Swift, .Scala, .Nim, .Julia, .Toml: return quote == '"' or .language == .Toml
        default: return false
        }
    }

    mtd backtickString()->bool => .language == .JavaScript or .language == .TypeScript or .language == .Go or .language == .Shell

    // Paints a resumed construct and returns the first rune after it, or the end of the line.
    mtd continueRun(line: *RichEditLine, first: u64, state: *LineState, block, alternate: CommentSyntax)->u64
    {
        let close = state.kind
        var seek  = first
        switch close
        {
        case .BlockComment, .AlternateBlockComment:
            let syntax = close == .BlockComment ? block : alternate
            while seek < line.length()
            {
                let closes = matches(line, seek, syntax.close) and
                             (.language != .Matlab or
                              (seek == skipSpaces(line, 0) and
                               skipSpaces(line, seek + syntax.close.count) == line.length()))
                if closes
                {
                    seek        += syntax.close.count
                    state.count -= 1
                    if state.count == 0
                    {
                        state.kind = .Default
                        break
                    }
                }
                else if syntax.nested and matches(line, seek, syntax.open)
                {
                    seek        += syntax.open.count
                    state.count += 1
                }
                else
                {
                    seek += 1
                }
            }

            paint(line, first, seek, .Comment)

        case .LuaLongComment, .LuaLongString, .RustRawString:
            while seek < line.length()
            {
                if close == .RustRawString
                {
                    if line.runeAt(seek) == '"' and runEnd(line, seek + 1, '#') - seek - 1 >= state.count
                    {
                        seek       += 1 + state.count
                        state.kind = .Default
                        break
                    }
                }
                else
                {
                    let end = longBracketEnd(line, seek, ']')
                    if end > seek and end - seek - 2 == state.count
                    {
                        seek       = end
                        state.kind = .Default
                        break
                    }
                }

                seek += 1
            }

            paint(line, first, seek, close == .LuaLongComment ? .Comment : .String)

        case .CppRawString:
            while seek < line.length() and not matches(line, seek, ")\"")
            {
                seek += 1
            }

            if seek < line.length()
            {
                seek       += 2
                state.kind = .Default
            }

            paint(line, first, seek, .String)

        case .NixIndentedString:
            while seek < line.length()
            {
                if matches(line, seek, "''")
                {
                    seek += 2
                    if runeAt(line, seek) == '\'' or runeAt(line, seek) == '\\'
                    {
                        seek += 1
                        continue
                    }

                    if matches(line, seek, "${")
                    {
                        seek += 2
                        continue
                    }

                    state.kind = .Default
                    break
                }

                seek += 1
            }

            paint(line, first, seek, .String)

        case .PowerShellHereSingle, .PowerShellHereDouble:
            let marker = close == .PowerShellHereSingle ? "'@" : "\"@"
            if first == 0 and matches(line, first, marker)
            {
                state.kind = .Default
                seek       = 2
            }
            else
            {
                seek = line.length()
            }

            paint(line, first, seek, .String)

        default:
            let quote = close == .BacktickString ? '`' : close == .TripleSingleQuote ? '\'' : '"'
            let raw   = .language == .Go or
                        .language == .CSharp or
                        .language == .Kotlin or
                        .language == .Scala or
                        .language == .Nim or
                        (.language == .Toml and quote == '\'')
            while seek < line.length()
            {
                if line.runeAt(seek) == '\\' and not raw
                {
                    seek = Math.min(seek + 2, line.length())
                    continue
                }

                let end = runEnd(line, seek, quote)
                if end - seek >= state.count
                {
                    seek       += state.count
                    state.kind = .Default
                    break
                }

                seek = Math.max(seek + 1, end)
            }

            paint(line, first, seek, .String)
        }

        return seek
    }

    // Returns the end of the regular expression opening at `first`, or `first` when the slash
    // divides. A pattern can hold quotes and braces, which mean nothing outside it.
    mtd regexEnd(line: *RichEditLine, first: u64)->u64
    {
        if .language != .JavaScript and .language != .TypeScript
        {
            return first
        }

        var before = first
        while before and Unicode.isSpace(line.runeAt(before - 1))
        {
            before -= 1
        }

        let previous = before ? line.runeAt(before - 1) : 0
        if previous == '<' or
           previous == ')' or
           previous == ']' or
           previous == '}' or
           previous == '"' or
           previous == '\'' or
           previous == '`'
        {
            return first
        }

        // Only an operator word lets a pattern follow a name.
        if isNameRune(previous)
        {
            var word: String
            var start = before
            while start and isNameRune(line.runeAt(start - 1))
            {
                start -= 1
            }

            for index in start until before
            {
                word += line.runeAt(index)
            }

            if word != "return" and
               word != "typeof" and
               word != "case" and
               word != "in" and
               word != "of" and
               word != "await"
            {
                return first
            }
        }

        var bracket: bool
        var seek = first + 1
        while seek < line.length()
        {
            let value = line.runeAt(seek)
            seek += 1
            if value == '\\'
            {
                seek += 1
            }
            else if value == '[' or value == ']'
            {
                bracket = value == '['
            }
            else if value == '/' and not bracket
            {
                while isNameRune(runeAt(line, seek))
                {
                    seek += 1
                }

                return seek
            }
        }

        return first
    }

    mtd quotedEnd(line: *RichEditLine, first: u64, quote: rune)->u64
    {
        let doubled = .language == .Sql or
                      .language == .Pascal or
                      .language == .VisualBasic or
                      .language == .PowerShell
        let escape = .language == .PowerShell ? (quote == '"' ? '`' : 0) :
                     (.language == .Pascal or
                      .language == .VisualBasic or
                      (.language == .Toml and quote == '\'')) ? 0 : '\\'
        var seek = first + 1
        while seek < line.length()
        {
            let value = line.runeAt(seek)
            seek += 1
            if value == quote
            {
                if not doubled or runeAt(line, seek) != quote
                {
                    break
                }

                seek += 1
            }
            else if value == escape
            {
                seek = Math.min(seek + 1, line.length())
            }
        }

        return seek
    }

    mtd rustLiteral(line: *RichEditLine, from: u64, state: *LineState)->u64
    {
        let value = runeAt(line, from)
        let start = (value == 'b' or value == 'c') and runeAt(line, from + 1) == 'r' ? from + 1 : from
        if runeAt(line, start) == 'r'
        {
            let quote = runEnd(line, start + 1, '#')
            if runeAt(line, quote) == '"'
            {
                deref state = {.RustRawString, cast(u32, quote - start - 1)}
                paint(line, from, quote + 1, .String)
                return quote + 1
            }
        }

        // A lifetime has an identifier after the apostrophe and no terminating apostrophe.
        var seek    = from + 1
        let rawName = (value == '\'' or value == 'r') and matches(line, seek, value == '\'' ? "r#" : "#")
        if rawName
        {
            seek += value == '\'' ? 2 : 1
        }

        if (value == '\'' or rawName) and isNameStart(runeAt(line, seek))
        {
            while isNameRune(runeAt(line, seek))
            {
                seek += 1
            }

            if runeAt(line, seek) != '\''
            {
                return seek
            }
        }

        return from
    }

    mtd computeCode(line: *RichEditLine, state: *LineState)
    {
        let length    = line.length()
        let firstCode = skipSpaces(line, 0)
        let block     = .blockSyntax()
        let alternate = .language == .D or .language == .Pascal ? .blockSyntax(true) : CommentSyntax{}
        var seek      = 0_u64
        while seek < length
        {
            if state.kind != .Default
            {
                seek = .continueRun(line, seek, state, block, alternate)
                continue
            }

            let first = seek
            let value = line.runeAt(seek)
            if Unicode.isSpace(value)
            {
                seek += 1
                continue
            }

            let next        = runeAt(line, seek + 1)
            let nativeBlock = block.open.count and
                              value == block.open[0] and
                              matches(line, seek, block.open) and
                              (.language != .Matlab or (seek == firstCode and skipSpaces(line, seek + block.open.count) == length))
            if nativeBlock or
               (alternate.open.count and
                value == alternate.open[0] and
                matches(line, seek, alternate.open))
            {
                deref state = {nativeBlock ? .BlockComment : .AlternateBlockComment, 1}
                seek        += nativeBlock ? block.open.count : alternate.open.count
                paint(line, first, seek, .Comment)
                continue
            }

            if .language == .Lua and (value == '[' or (value == '-' and next == '-'))
            {
                let begin = seek + (value == '[' ? 0 : 2)
                let end   = longBracketEnd(line, begin, '[')
                if end > begin
                {
                    let comment = value == '-'
                    deref state = {comment ? .LuaLongComment : .LuaLongString, cast(u32, end - begin - 2)}
                    paint(line, first, end, comment ? .Comment : .String)
                    seek = end
                    continue
                }
            }

            if .startsLineComment(line, seek, firstCode)
            {
                paint(line, seek, length, .Comment)
                break
            }

            if .language == .Batch and value == '@' and seek == firstCode
            {
                seek += 1
                continue
            }

            if .language == .Rust and (value == 'r' or value == 'b' or value == 'c' or value == '\'')
            {
                seek = .rustLiteral(line, seek, state)
                if seek != first
                {
                    continue
                }
            }

            if (value == '\'' or value == '"') and
               next == value and
               runeAt(line, seek + 2) == value and
               .tripleQuote(value)
            {
                seek        = .language == .CSharp ? runEnd(line, seek, value) : seek + 3
                deref state = {value == '"' ? .TripleDoubleQuote : .TripleSingleQuote, cast(u32, seek - first)}
                paint(line, first, seek, .String)
            }
            else if value == '`' and .backtickString()
            {
                deref state = {.BacktickString, 1}
                seek        += 1
                paint(line, first, seek, .String)
            }
            else if value == 'R' and .language == .Cpp and matches(line, seek, "R\"(")
            {
                state.kind = .CppRawString
                seek       += 3
                paint(line, first, seek, .String)
            }
            else if value == '\'' and next == '\'' and .language == .Nix
            {
                state.kind = .NixIndentedString
                seek       += 2
                paint(line, first, seek, .String)
            }
            else if value == '@' and
                    .language == .PowerShell and
                    (next == '\'' or next == '"') and
                    skipSpaces(line, seek + 2) == length
            {
                state.kind = next == '\'' ? .PowerShellHereSingle : .PowerShellHereDouble
                paint(line, seek, length, .String)
                break
            }
            else if value == '/' and .regexEnd(line, seek) != seek
            {
                seek = .regexEnd(line, seek)
                paint(line, first, seek, .String)
            }
            else if value == '"' or (value == '\'' and .language != .Clojure and .language != .Nix)
            {
                seek = .quotedEnd(line, seek, value)
                let key = .hasDataKeys() and (runeAt(line, skipSpaces(line, seek)) == ':' or runeAt(line, skipSpaces(line, seek)) == '=')
                paint(line, first, seek, key ? .Type : .String)
            }
            else if Unicode.isNumber(value)
            {
                seek += 1
                while seek < length
                {
                    let c = line.runeAt(seek)
                    if c == '.' and runeAt(line, seek + 1) == '.'
                    {
                        break
                    }

                    let prior        = line.runeAt(seek - 1)
                    let exponentSign = (c == '+' or c == '-') and
                                       (prior == 'e' or prior == 'E') and
                                       Unicode.isNumber(runeAt(line, seek + 1))
                    let separator = c == '\'' and
                                    (.language == .C or .language == .Cpp) and
                                    Unicode.isLetterOrDigit(runeAt(line, seek + 1))
                    if not (Unicode.isLetterOrDigit(c) or c == '.' or c == '_' or exponentSign or separator)
                    {
                        break
                    }

                    seek += 1
                }

                paint(line, first, seek, .Number)
            }
            else if value == '#' and
                    seek == firstCode and
                    (.language == .C or
                     .language == .Cpp or
                     .language == .CSharp or
                     .language == .Shader or
                     .language == .ObjectiveC)
            {
                paint(line, seek, length, .Preprocessor)
                break
            }
            else if isNameStart(value) or (.language == .Css and value == '-' and next == '-')
            {
                seek += 1
                while .nameRune(runeAt(line, seek))
                {
                    seek += 1
                }

                .paintWord(line, first, seek, firstCode)
            }
            else
            {
                seek += 1
            }
        }
    }
}

// Remaining hunk lines fit in the two 15-bit fields of the lexer state.
const PatchRangeLimit = 0x7FFF_u32
const PatchMetadata   = ["index ", "old mode ", "new mode ", "new file mode ", "deleted file mode ",
                         "similarity index ", "dissimilarity index ", "rename from ", "rename to ", "copy from ", "copy to ",
                         "Binary files ", "GIT binary patch"]

struct PatchRange
{
    next:  u64
    count: u32
}

func patchRange!{Line}(line: Line, start: u64)->PatchRange
{
    var at = start
    while runeAt(line, at) >= '0' and runeAt(line, at) <= '9'
    {
        at += 1
    }

    if at == start
    {
        return {}
    }

    if runeAt(line, at) != ','
    {
        return {at, 1}
    }

    at += 1
    let first = at
    var count = 0_u32
    while runeAt(line, at) >= '0' and runeAt(line, at) <= '9'
    {
        count = cast(u32, Math.min(cast(u64, count) * 10 + cast(u64, runeAt(line, at) - '0'), Swag.U32.Max))
        at    += 1
    }

    return at == first ? PatchRange{} : PatchRange{at, count}
}

internal struct PatchHunk
{
    oldLines: u32
    newLines: u32
    valid:    bool
}

// Parses the same hunk header for highlighting and for source-offset navigation.
internal func patchHunk!{Line}(line: Line)->PatchHunk
{
    if not matches(line, 0, "@@ -")
    {
        return {}
    }

    let oldRange = patchRange(line, 4)
    if not oldRange.next or not matches(line, oldRange.next, " +")
    {
        return {}
    }

    let newRange = patchRange(line, oldRange.next + 2)
    if not newRange.next or not matches(line, newRange.next, " @@")
    {
        return {}
    }

    let suffix = runeAt(line, newRange.next + 3)
    return suffix == 0 or suffix == ' ' ? {oldRange.count, newRange.count, true} : {}
}

// Colors a unified patch in place, keeping patch line numbers and source text intact.
func paintPatchLine(line: *RichEditLine, previous: s32)->s32
{
    var oldLines = cast(u32, previous) >> 15
    var newLines = cast(u32, previous) & PatchRangeLimit
    var style    = Style.Default
    let mark     = runeAt(line, 0)
    if matches(line, 0, "@@ -")
    {
        let hunk = patchHunk(line)
        style    = hunk.valid ? .PatchHunk : .Default
        oldLines = Math.min(hunk.oldLines, PatchRangeLimit)
        newLines = Math.min(hunk.newLines, PatchRangeLimit)
    }
    else if matches(line, 0, "\\ No newline at end of file")
    {
        style = .Comment
    }
    else if (mark == '-' and oldLines) or
            (mark == '+' and newLines) or
            (mark == ' ' and oldLines and newLines)
    {
        if mark != '+'
        {
            oldLines -= 1
        }

        if mark != '-'
        {
            newLines -= 1
        }

        style = mark == '-' ? .PatchRemoved : mark == '+' ? .PatchAdded : .Default
    }
    else
    {
        oldLines = 0
        newLines = 0
        if matches(line, 0, "diff --git ") or
           matches(line, 0, "diff --no-index ") or
           matches(line, 0, "--- ") or
           matches(line, 0, "+++ ")
        {
            style = .PatchFile
        }
        else if mark == '+' or mark == '-'
        {
            // A paged window can start mid-hunk, before a range is available.
            style = mark == '+' ? .PatchAdded : .PatchRemoved
        }
        else
        {
            for prefix in PatchMetadata where matches(line, 0, prefix)
            {
                style = .Comment
                break
            }
        }
    }

    paint(line, 0, line.length(), style)
    return cast(s32, (oldLines << 15) | newLines)
}

internal impl GenericLexer
{
    mtd computeLine(line: *RichEditLine, previous: s32)->s32
    {
        if .language == .Diff
        {
            return paintPatchLine(line, previous)
        }

        paint(line, 0, line.length(), .Default)
        let bits  = cast(u32, previous)
        var state = LineState{cast(State, cast(s32, bits & 0xFF)), bits >> 8}
        switch .language
        {
        case .PlainText:  return 0
        case .Html, .Xml: .computeMarkup(line, ref state)
        default:          .computeCode(line, ref state)
        }

        return state.kind == .Default ? 0 : cast(s32, state.count << 8) | cast(s32, state.kind)
    }
}
