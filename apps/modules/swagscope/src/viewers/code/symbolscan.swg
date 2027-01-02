#global internal
#global namespace Viewers.Code

using Core, Gui

private
{
    // Nested scopes and conditional branches followed exactly. Deeper ones are only counted.
    const ScopeLimit  = 512_u64
    const BranchLimit = 64_u64

    // Tokens kept for one statement. A longer one keeps its beginning and its last token.
    const HeadLimit = 128_u64

    const TitleLimit = 160_u64
    const TabColumns = 4_u32
}

// One open brace, or the indented block of a Python declaration.
struct SymbolScope
{
    kind:       SymbolScopeKind
    symbol:     u64  = Swag.U64.Max     // The symbol its declaration made.
    indent:     u32     // Column of the line its declaration starts on.
    closer:     rune = '}'
    expression: bool     // Whether the statement around it goes on after it closes.
    unbraced:   bool     // Whether it lasts to the end of its parent, as a C# file-scoped namespace.
    typeGroup:  bool     // Whether it holds a parenthesized Go type list.
    named:      bool     // Whether the name of its symbol follows its closing brace.
    groups:     u32      // Parentheses and square brackets open in the current statement.
    head:       Array!{SymbolToken}     // The current statement.
}

// Finds the declarations of one source in a single pass over its lexed lines.
//
// The lexers of the editor tell code from comments and literals, so a symbol is never read
// where the viewer shows a string. Statements then collect at each scope, and
// `DeclarationHead` names the ones that declare something.
struct SymbolScan
{
    source:      string      = ""
    language:    SourceLanguage
    family:      SymbolFamily
    swag:        bool
    encoding:    Text.Encoding
    recover:     bool     // Whether indentation closes what the braces leave open.
    malformed:   bool
    generic:     GenericLexer
    swagLexer:   RichEditLexerSwag
    scopes:      Array!{SymbolScope}
    branches:    Array!{Array!{SymbolScope}}     // Scopes as each open preprocessor conditional found them.
    skipped:     u64     // Conditionals nested past `BranchLimit`.
    overflow:    u64     // Braces nested past `ScopeLimit`.
    previous:    SymbolToken = {}
    previousEnd: u64     // File offset after the previous token.
    unnamed:     u64         = Swag.U64.Max     // C type waiting for the name after its body.
    position:    u64     // Decoded position matching `fileOffset`.
    fileOffset:  u64
    symbols:     Array!{SourceSymbol}
    prototypes:  Array!{bool}     // For each symbol, whether a definition replaces it.
    partial:     bool
}

private func familyOf(language: SourceLanguage, swag: bool)->SymbolFamily
{
    if swag
    {
        return .Swag
    }

    switch language
    {
    case .CSharp, .Java: return .Managed
    case .JavaScript, .TypeScript: return .JavaScript
    case .Go:            return .Go
    case .Rust:          return .Rust
    case .Python:        return .Python
    case .Kotlin:        return .Kotlin
    case .Swift:         return .Swift
    case .Php:           return .Php
    default:             return .CLike
    }
}

// Collapses the blanks of a title taken from the source and bounds its length.
private func compactTitle(source: string)->String
{
    var result: #returntype
    var space:  bool
    Utf8.visitRunes(source)
    {
        if result.count >= TitleLimit
        {
            result += "…"
            break
        }

        if Unicode.isSpace(c)
        {
            space = not result.isEmpty()
            continue
        }

        if space
        {
            result += ' '
        }

        result.append(c)
        space = false
    }

    return result
}

impl SymbolScan
{
    func create(source: string, language: SourceLanguage, swag: bool, encoding: Text.Encoding, contentStart: u64, recover: bool)->SymbolScan
    {
        with var result = SymbolScan{}
        {
            .source     = source
            .language   = language
            .family     = familyOf(language, swag)
            .swag       = swag
            .encoding   = encoding
            .recover    = recover
            .fileOffset = contentStart
            .scopes.add(SymbolScope{kind: .Space, unbraced: true})
        }

        if swag
        {
            result.swagLexer.initialize()
        }
        else
        {
            result.generic.configure(language)
        }

        return result
    }

    // Reads every line, then ends what the source leaves open.
    mtd run()
        where ends .scopes
    {
        var previousLine: RichEditLine
        var first     = 0_u64
        var number    = 0_u64
        var directive = false
        while first < .source.count and .symbols.count < SymbolLimit
        {
            number += 1
            if number % 256 == 0 and Swag.isCancelled()
            {
                return
            }

            let feed = Math.min(Utf8.indexOf(.source, '\n'_rune, first), .source.count)
            let end  = feed > first and .source[feed - 1] == '\r'_u8 ? feed - 1 : feed
            let text = .source[first until end]

            var line    = RichEditLine.fromText(text)
            let resumes = previousLine.lexerState() != 0
            if .swag
            {
                let lexer: IRichEditLexer = ref .swagLexer
                lexer.compute(ref previousLine, ref line, null)
            }
            else
            {
                discard line.setLexerState(.generic.computeLine(ref line, previousLine.lexerState()))
            }

            // A directive ends with its line, unless a backslash carries it to the next one.
            if directive or (not resumes and .readDirective(text, first))
            {
                directive = Utf8.endsWith(text, "\\")
            }
            else
            {
                .readLine(text, first, ref line, resumes)
            }

            previousLine = #move line
            first        = feed + 1
        }

        .partial = .symbols.count >= SymbolLimit
        .endStatement()
        for entry, index in .scopes where index
        {
            .malformed = .malformed or (not entry.unbraced and .family != .Python)
        }

        .malformed = not .partial and (.malformed or .scopes.backPtr().groups != 0)

        let last = .offsetAt(Math.min(first, .source.count))
        for ref symbol in .symbols
        {
            symbol.end = Math.min(symbol.end, last)
        }
    }

    // Returns the symbols, without the types that never found a name and the prototypes a
    // definition of the same scope repeats. Children of a dropped type move to its parent.
    mtd finish()->SourceSymbols
    {
        var definitions: HashSet!{String}
        for symbol, index in .symbols where not .prototypes[index]
        {
            discard definitions.add(Format.toString("%/%", symbol.parent, symbol.title))
        }

        var result: #returntype
        var kept:   Array!{u64}
        kept.reserve(.symbols.count)
        for symbol, index in .symbols
        {
            let parent   = symbol.parent == Swag.U64.Max ? symbol.parent : kept[symbol.parent]
            let repeated = .prototypes[index] and definitions.contains(Format.toString("%/%", symbol.parent, symbol.title))
            if symbol.title.isEmpty() or repeated
            {
                kept.add(parent)
                continue
            }

            kept.add(result.items.count)
            let level = parent == Swag.U64.Max ? 1 : result.items[parent].level + 1
            result.items.add({title: symbol.title,
                              parent: parent,
                              level: level,
                              start: symbol.start,
                              offset: symbol.offset,
                              length: symbol.length,
                              end: symbol.end})
        }

        result.partial = .partial
        return result
    }
}

// Lines and tokens.
private impl SymbolScan
{
    // Returns the file offset of the decoded `position`. Positions only move forward.
    mtd offsetAt(position: u64)->u64
    {
        if position > .position
        {
            .fileOffset += Viewer.sourceByteCount(.source[.position until position], .encoding)
            .position   = position
        }

        return .fileOffset
    }

    mtd isCode(style: RichEditStyleRef)->bool
    {
        return .swag ? style != cast(RichEditStyleRef, RichEditLexerSwag.Style.Comment) and
                       style != cast(RichEditStyleRef, RichEditLexerSwag.Style.String) and
                       style != cast(RichEditStyleRef, RichEditLexerSwag.Style.Character) :
               style != cast(RichEditStyleRef, GenericLexer.Style.Comment) and
               style != cast(RichEditStyleRef, GenericLexer.Style.String)
    }

    mtd isComment(style: RichEditStyleRef)->bool
    {
        return style == (.swag ? cast(RichEditStyleRef, RichEditLexerSwag.Style.Comment) : cast(RichEditStyleRef, GenericLexer.Style.Comment))
    }

    // Reads the tokens of one line. A literal the line only resumes starts no statement.
    mtd readLine(text: string, base: u64, line: *RichEditLine, resumes: bool)
    {
        // Returns the operator the runes `c` and `next` make together, or zero.
        func compound(c, next: rune)->rune
        {
            if next == '>'
            {
                return c == '-' ? ArrowOperator : c == '=' ? FatArrowOperator : 0
            }

            return c == ':' and next == ':' ? QualifierOperator : 0
        }

        let sharpWords = .swag or .family == .JavaScript
        let count      = line.length()
        var indent, column: u32
        var leads      = not resumes or text.count == 0 or .isCode(line.styleAt(0)) or .isComment(line.styleAt(0))
        var index, scan:    u64
        while index < count
        {
            let c     = line.runeAt(index)
            let style = line.styleAt(index)
            if Unicode.isSpace(c) or .isComment(style)
            {
                column += c == '\t' ? TabColumns - column % TabColumns : 1
                index  += 1
                scan   += Utf8.countBytesAt(text[scan to])
                continue
            }

            if leads
            {
                indent = column
            }

            let next  = index + 1 < count ? line.runeAt(index + 1) : 0
            var token = SymbolToken{}
            token.char   = c
            token.first  = base + scan
            token.start  = .offsetAt(token.first)
            token.indent = indent
            token.leads  = leads
            leads        = false

            var end = index + 1
            if not .isCode(style)
            {
                token.kind = .Literal
                while end < count and line.styleAt(end) == style
                {
                    end += 1
                }
            }
            else if isSymbolRune(c) or (sharpWords and c == '#' and isSymbolRune(next))
            {
                token.kind = Unicode.isNumber(c) ? .Literal : .Word
                while end < count and isSymbolRune(line.runeAt(end)) and .isCode(line.styleAt(end))
                {
                    end += 1
                }
            }
            else
            {
                token.kind = .Punctuation
                let both = compound(c, next)
                if both
                {
                    token.char = both
                    end        += 1
                }
            }

            while index < end
            {
                scan  += Utf8.countBytesAt(text[scan to])
                index += 1
            }

            token.text  = text[token.first - base until scan]
            token.label = token.leads and labelFollows(line, end)
            if .family == .Python
            {
                .acceptPython(token)
            }
            else
            {
                .accept(token)
            }

            .previous    = token
            .previousEnd = .offsetAt(base + scan)
        }
    }

    // Follows a C, C++ or C# directive. Returns false for any other line.
    //
    // Both branches of a conditional start from the scopes found before it, so a function whose
    // opening line exists in two versions still opens one brace.
    mtd readDirective(text: string, base: u64)->bool
    {
        if .family != .CLike and .language != .CSharp
        {
            return false
        }

        let blank = text.count - Tokenize.eatSpaces(text).count
        if blank == text.count or text[blank] != '#'
        {
            return false
        }

        let words = Tokenize.splitAny(text[blank + 1 to], [' ', '\t'])
        if words.isEmpty()
        {
            return true
        }

        switch words[0]
        {
        case "if", "ifdef", "ifndef":
            if .branches.count < BranchLimit
            {
                .branches.add(.scopes)
            }
            else
            {
                .skipped += 1
            }

        case "else", "elif", "elifdef", "elifndef":
            if not .skipped and .branches.count
            {
                .restoreScopes(.offsetAt(base))
            }

        case "endif":
            if .skipped
            {
                .skipped -= 1
            }
            else if .branches.count
            {
                .branches.removeBack()
            }

        case "define":

            // A macro with parameters is called like a function. A plain constant is not listed.
            if words.count > 1 and .scopes.backPtr().kind != .Body
            {
                let open = Utf8.indexOf(words[1], '('_rune)
                if open != Swag.U64.Max and open
                {
                    let name = words[1][until open]
                    .addMark(Format.toString("%()", name), name, base + text.count)
                }
            }

        case "region":
            if words.count > 1
            {
                .addRegion(text, words[1], base)
            }

        case "pragma":
            if words.count > 2 and (words[1] == "region" or words[1] == "mark")
            {
                .addRegion(text, words[2], base)
            }
        }

        return true
    }

    // Adds a symbol without a body, named by `name`, a part of the source, at the current scope.
    mtd addMark(title: string, name: string, last: u64)
    {
        let first  = cast(u64, name.buffer - .source.buffer)
        let offset = .offsetAt(first)
        .addSymbol({title: compactTitle(title),
                    parent: .scopes.backPtr().symbol,
                    start: offset,
                    offset: offset,
                    length: Viewer.sourceByteCount(name, .encoding),
                    end: .offsetAt(last)})
    }

    // Adds the title of a marked region, from its first word to the end of the directive.
    mtd addRegion(text: string, first: string, base: u64)
    {
        let title = Latin1.trim(text[cast(u64, first.buffer - text.buffer) to])
        let mark  = Utf8.startsWith(title, "- ") ? title[2 to] : title
        if mark.count and mark != "-"
        {
            .addMark(mark, mark, base + text.count)
        }
    }

    mtd addSymbol(symbol: SourceSymbol, prototype = false)
    {
        .symbols.add(symbol)
        .prototypes.add(prototype)
    }
}

// Reports whether a colon that is not part of `::` comes next on `line`, as after a label.
private func labelFollows(line: *RichEditLine, from: u64)->bool
{
    for at in from until line.length() where not Unicode.isSpace(line.runeAt(at))
    {
        return line.runeAt(at) == ':' and (at + 1 == line.length() or line.runeAt(at + 1) != ':')
    }

    return false
}

private func isSymbolRune(c: rune)->bool => Unicode.isLetterOrDigit(c) or c == '_' or c == '$'

// Statements and scopes.
private impl SymbolScan
{
    mtd accept(token: SymbolToken)
    {
        if token.leads and .recover and not .closeByIndentation(token)
        {
            return
        }

        if .startsStatement(token)
        {
            .endStatement()
        }

        // The opening tag of a PHP file is no part of the declaration after it.
        if .family == .Php and token.isWord("php") and .previous.isPunctuation('?')
        {
            .scopes.backPtr().head.clear()
            return
        }

        if token.kind != .Punctuation
        {
            .addToHead(token)
            return
        }

        let current = .scopes.backPtr()
        switch token.char
        {
        case '(', '[':
            .openGroup(token)

        case ')', ']':
            if current.groups
            {
                .closeGroup(token)
            }
            else if current.closer == token.char
            {
                .endStatement()
                .closeScope(token)
            }
            else
            {
                .malformed = true
            }

        case '{':
            .openBrace(token)

        case '}':
            .closeBrace(token)

        case ';':
            if not current.groups
            {
                .endStatement(terminated: true)
            }

        case ':':

            // An access label stands before the next member without a separator.
            let label = .family == .CLike and
                        current.kind == .Type and
                        not current.groups and
                        current.head.count == 1
            if label
            {
                current.head.clear()
            }
            else
            {
                .addToHead(token)
            }

        default:
            .addToHead(token)
        }
    }

    // Python declares on one line and ends a block with the first line indented less.
    mtd acceptPython(token: SymbolToken)
    {
        let declares = token.isWord("def") or
                       token.isWord("class") or
                       token.isWord("async") or
                       token.isPunctuation('@')
        let abandoned = .recover and token.leads and declares
        if abandoned
        {
            .scopes.backPtr().groups = 0
        }

        if token.leads and not .scopes.backPtr().groups and not .previous.isPunctuation('\\')
        {
            while .scopes.count > 1 and .scopes.backPtr().indent >= token.indent
            {
                .popScope(.previousEnd)
            }

            .scopes.backPtr().head.clear()
        }

        if token.isPunctuation('(') or token.isPunctuation('[') or token.isPunctuation('{')
        {
            .openGroup(token)
            return
        }

        if token.isPunctuation(')') or token.isPunctuation(']') or token.isPunctuation('}')
        {
            if .scopes.backPtr().groups
            {
                .closeGroup(token)
            }

            return
        }

        .addToHead(token)
        let current = .scopes.backPtr()
        if token.kind != .Word or
           current.groups or
           current.head.count > 3 or
           .scopes.count >= ScopeLimit
        {
            return
        }

        var head        = .headOf(brace: false, terminated: false)
        let declaration = head.declare()
        if declaration.found
        {
            let symbol = .addDeclaration(declaration)
            let indent = .scopes.backPtr().head.front().indent
            .scopes.backPtr().head.clear()
            .scopes.add(SymbolScope{kind: declaration.body, symbol: symbol, indent: indent})
        }
    }

    // Reports whether `token` starts a new statement without a semicolon before it.
    //
    // The languages that allow it end a statement with its line, unless the line stops at an
    // operator or the next one starts with a word that goes on.
    mtd const startsStatement(token: SymbolToken)->bool
    {
        const Continuations = ["extends", "implements", "where", "when", "and", "or", "orelse", "in", "is", "as",
                               "instanceof", "of", "satisfies", "to", "until", "else", "fail"]
        let current = .scopes.backPtr()
        let lines = .family == .Swag or
                    .family == .JavaScript or
                    .family == .Go or
                    .family == .Kotlin or
                    .family == .Swift
        if not token.leads or not lines or current.groups or current.head.isEmpty()
        {
            return false
        }

        let previous = ref .previous
        let ended    = previous.kind == .Literal or
                       (previous.kind == .Word and not isAnyWord(previous.text, Continuations)) or
                       previous.isPunctuation(')') or
                       previous.isPunctuation(']') or
                       previous.isPunctuation('}')
        if not ended
        {
            return false
        }

        switch token.kind
        {
        case .Word:    return not isAnyWord(token.text, Continuations)
        case .Literal: return true
        default:       break
        }

        return token.char == '#' or
               token.char == '@' or
               (current.kind == .Type and (token.char == '*' or token.char == '['))
    }

    mtd addToHead(token: SymbolToken)
    {
        let current = .scopes.backPtr()
        if current.groups
        {
            // Only the name a function pointer declares matters inside parentheses.
            if token.kind == .Word and
               current.groups == 1 and
               .previous.isPunctuation('*') and
               current.head.count
            {
                let group = current.head.backPtr()
                if group.kind == .Group and
                   not group.pointee.count and
                   group.first + 1 == .previous.first
                {
                    group.pointee = token.text
                }
            }

            return
        }

        if current.head.count < HeadLimit
        {
            current.head.add(token)
        }
        else
        {
            deref current.head.backPtr() = token
        }
    }

    mtd openGroup(token: SymbolToken)
    {
        let current = .scopes.backPtr()
        let listed  = .family == .Go and not current.groups and current.head.count == 1 and token.char == '('
        if listed and current.head[0].isWord("type")
        {
            current.head.clear()
            .scopes.add(SymbolScope{kind: .Space, symbol: .scopes.backPtr().symbol, indent: token.indent, closer: ')', typeGroup: true})
            return
        }

        var group = token
        group.kind = .Group
        .addToHead(group)
        .scopes.backPtr().groups += 1
    }

    mtd closeGroup(token: SymbolToken)
    {
        let current = .scopes.backPtr()
        current.groups -= 1
        if not current.groups and current.head.count
        {
            let group = current.head.backPtr()
            if group.kind == .Group
            {
                group.text = .source[group.first until token.first + token.text.count]
            }
        }
    }

    mtd headOf(brace, terminated: bool)->DeclarationHead
    {
        let current = .scopes.backPtr()
        return DeclarationHead{family: .family,
                               language: .language,
                               source: .source,
                               tokens: current.head,
                               container: current.kind,
                               owner: current.symbol == Swag.U64.Max ? "" : .symbols[current.symbol].title.toString(),
                               brace: brace,
                               terminated: terminated,
                               typeGroup: current.typeGroup}
    }

    // Records a declaration that starts with the current statement and returns its index. It
    // reaches the end of the source until its closing brace is read.
    mtd addDeclaration(declaration: Declaration)->u64
    {
        let current = .scopes.backPtr()
        .addSymbol({title: compactTitle(declaration.title),
                    parent: current.symbol,
                    start: current.head.front().start,
                    offset: declaration.name.start,
                    length: Viewer.sourceByteCount(declaration.name.text, .encoding),
                    end: Swag.U64.Max},
                   declaration.prototype)
        return .symbols.count - 1
    }

    // Ends the current statement, which may declare something without a body.
    mtd endStatement(terminated = false)
    {
        let current = .scopes.backPtr()
        let unnamed = .unnamed
        .unnamed = Swag.U64.Max
        if current.head.isEmpty()
        {
            return
        }

        if unnamed != Swag.U64.Max
        {
            for token in current.head where token.kind == .Word and not Utf8.startsWith(token.text, "__")
            {
                .symbols[unnamed].title = token.text
                break
            }

            current.head.clear()
            return
        }

        if .family == .Python
        {
            current.head.clear()
            return
        }

        var head        = .headOf(brace: false, terminated: terminated)
        let declaration = head.declare()
        if declaration.found and not declaration.title.isEmpty()
        {
            let symbol = .addDeclaration(declaration)
            .symbols[symbol].end = .previousEnd

            // A C# or PHP namespace without braces holds the rest of the file.
            if (.language == .CSharp or .language == .Php) and declaration.body == .Space and .scopes.count == 1
            {
                .symbols[symbol].end = Swag.U64.Max
                .scopes.backPtr().head.clear()
                .scopes.add(SymbolScope{kind: .Space, symbol: symbol, unbraced: true})
                return
            }
        }

        .scopes.backPtr().head.clear()
    }

    // Reports whether an opening brace belongs to a value or a type inside the statement
    // instead of opening its body.
    mtd const continuesStatement()->bool
    {
        let current  = .scopes.backPtr()
        let previous = ref .previous
        if current.groups or previous.isPunctuation('=')
        {
            return true
        }

        switch .family
        {
        case .Swag:
            // `->struct {` writes the type a function returns: its braces are not the body.
            if previous.isWord("struct") or previous.isWord("union")
            {
                for token in current.head where token.isPunctuation(ArrowOperator)
                {
                    return true
                }
            }

            return previous.isPunctuation('!') or
                   previous.isPunctuation(ArrowOperator) or
                   previous.isPunctuation(FatArrowOperator)

        case .JavaScript:
            return previous.isPunctuation(':') or
                   previous.isPunctuation('|') or
                   previous.isPunctuation('&') or
                   previous.isPunctuation('<') or
                   previous.isPunctuation(',') or
                   previous.isWord("extends") or
                   previous.isPunctuation('?')

        case .Go:

            // `interface{}` and `struct{}` are types in the result of a function.
            return current.head.count > 1 and
                   current.head[0].isWord("func") and
                   (previous.isWord("interface") or previous.isWord("struct"))

        case .CLike:

            // `Type() : member{value} {` initializes a member before the body.
            if previous.kind != .Word and not previous.isPunctuation('>')
            {
                return false
            }

            var parameters: bool
            var angles = 0_s32
            for token in current.head
            {
                if token.isWord("class") or token.isWord("struct") or token.isWord("union")
                {
                    return false
                }

                if token.isPunctuation('<') or token.isPunctuation('>')
                {
                    angles += token.char == '<' ? 1 : -1
                }
                else if token.isGroup('(') and angles <= 0
                {
                    parameters = true
                }
                else if parameters and token.isPunctuation(':')
                {
                    return true
                }
            }

            return false

        default:
            return false
        }
    }

    mtd openBrace(token: SymbolToken)
    {
        if .scopes.count >= ScopeLimit
        {
            .overflow += 1
            return
        }

        let current = .scopes.backPtr()
        let head    = current.head.isEmpty() ? token : current.head.front()
        if .continuesStatement()
        {
            .scopes.add(SymbolScope{kind: .Body, symbol: current.symbol, indent: token.indent, expression: true})
            return
        }

        .unnamed = Swag.U64.Max
        var opened = SymbolScope{kind: .Body, symbol: current.symbol, indent: head.indent}
        if not current.head.isEmpty()
        {
            var statement   = .headOf(brace: true, terminated: false)
            let declaration = statement.declare()
            opened.kind  = declaration.body
            opened.named = declaration.named
            if declaration.found
            {
                opened.symbol = .addDeclaration(declaration)
            }
        }

        .scopes.backPtr().head.clear()
        .scopes.add(opened)
    }

    mtd closeBrace(token: SymbolToken)
    {
        if .overflow
        {
            .overflow -= 1
            return
        }

        if .scopes.backPtr().unbraced
        {
            .malformed = true
            return
        }

        if .scopes.backPtr().groups or .scopes.backPtr().closer != '}'
        {
            .malformed = true
            .scopes.backPtr().groups = 0
        }

        .endStatement()
        while .scopes.backPtr().closer != '}' and .scopes.count > 2
        {
            .popScope(token.start)
        }

        .closeScope(token)
    }

    // Closes the innermost scope with `token`, then resumes or ends the statement around it.
    mtd closeScope(token: SymbolToken)
    {
        let current    = .scopes.backPtr()
        let expression = current.expression
        let named      = current.named
        let symbol     = current.symbol
        .popScope(.offsetAt(token.first + token.text.count))
        if expression
        {
            var group = token
            group.kind = .Group
            group.char = '{'
            .addToHead(group)
        }
        else if named
        {
            .unnamed = symbol
        }
    }

    // Goes back to the scopes the open conditional started from. The declarations its last
    // branch left open end at `end`.
    mtd restoreScopes(end: u64)
    {
        let kept = .branches.back()
        while .scopes.count > kept.count
        {
            .popScope(end)
        }

        .scopes = kept
    }

    mtd popScope(end: u64)
    {
        let symbol = .scopes.backPtr().symbol
        .scopes.removeBack()
        if symbol != Swag.U64.Max and symbol != .scopes.backPtr().symbol
        {
            .symbols[symbol].end = end
        }
    }

    // Ends the scopes an unbalanced source leaves open, from the column where a line starts.
    //
    // A closing brace belongs to the declaration it is aligned with. A statement never starts
    // left of the body holding it, except for a label. Returns false for a closing brace that is
    // aligned with nothing open, which is then ignored.
    mtd closeByIndentation(token: SymbolToken)->bool
    {
        if token.isPunctuation('}')
        {
            for index in reversed(.scopes.count) where index
            {
                if .scopes[index].indent != token.indent
                {
                    continue
                }

                while .scopes.count > index + 1
                {
                    .popScope(token.start)
                }

                .scopes.backPtr().groups = 0
                return true
            }

            return false
        }

        if token.kind == .Word and not token.label and not token.isWord("case")
        {
            while .scopes.count > 1 and
                  .scopes.backPtr().kind == .Body and
                  .scopes.backPtr().indent >= token.indent
            {
                .popScope(token.start)
            }

            let current = .scopes.backPtr()
            if current.groups and current.head.count and token.indent <= current.head.front().indent
            {
                current.groups = 0
                current.head.clear()
            }
        }

        return true
    }
}
