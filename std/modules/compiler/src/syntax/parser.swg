#global public
#global #[Swag.Safety(.Overflow, false)]

using Core

// Says how a source must be parsed.
struct ParseOptions
{
    public runtime:     bool           // The source is part of the runtime, which declares the intrinsics
    public maxNesting:  u32 = 1024     // Nested levels accepted, of which a block, a call or a function takes several; bounds the native stack
    public maxLinks:    u32 = 6144     // Operators, accesses and calls accepted in a chain such as `a + b + c`; bounds the depth of the tree
    public maxForwards: u32 = 6        // Functions with a `#fwd` parameter accepted one inside the other; bounds the size of the tree
}

// Builds the syntax tree of `tokens`, which come from `source`.
//
// `tree` is replaced. A source with syntax errors still gets a tree: the parser drops or completes
// what it cannot read, reports it once, and goes on with what follows.
//
// A thread with 512 KiB of stack is enough for any source, with the default options.
func parseTokens(source: *const SourceFile, tokens: *const TokenList, tree: *SyntaxTree, diagnostics: *DiagnosticList, options: ParseOptions = {})
    where ends tree.nodes
    where ends tree.pool
{
    var parser = SyntaxParser{source, tokens, tree, diagnostics, options, tokens.items.storage()}
    parser.last = cast(u32, tokens.items.count - 1)
    parser.kind = parser.items[0].kind
    tree.clear()
    tree.reserve(tokens.items.count)
    tree.root = parser.parseFile()
}

// Names the elements a delimited list can hold, which decides how each one is read and separated.
private enum ListKind: u8
{
    TopLevel
    Statements
    Enumeration
    Aggregate
    Interface
    Attributes
    Arguments
    NamedArguments
    GenericParams
    GenericArguments
    Captures
    LambdaParams
    LambdaTypeParams
    FunctionParams
}

// Names the syntactic contexts that change how something is read.
#[Swag.EnumFlags]
private enum Context: u8
{
    Zero          = 0x00
    Defined       = 0x01     // Inside `#defined(...)`
    CallArgument  = 0x02     // Inside the arguments of a call
    Attribute     = 0x04     // Inside an attribute
    Capture       = 0x08     // Inside a capture list
    WrittenType   = 0x10     // Inside the written type of a declaration
    UsingMember   = 0x20     // Inside a `using` field
    FunctionParam = 0x40     // Inside a function parameter
    Namespace     = 0x80     // Inside a namespace
}

// Holds the delimiter nesting of a position.
private struct Depth
{
    paren:   u32
    bracket: u32
    curly:   u32
}

// Matches no position: no source nests that deep.
private const NoDepth = Depth{Swag.U32.Max, Swag.U32.Max, Swag.U32.Max}

// Holds the list being read, whose opening delimiter can be far from an error in it.
private struct OpenList
{
    kind:  ListKind
    first: TokenId     // Token after the opening delimiter
    depth: Depth       // Depth of its elements
}

// Completes a message with what the position of the error does not tell.
private struct Details
{
    list:     string    = ""     // What the error is in
    expected: TokenKind = .Invalid
    symbol:   TokenId   = NoToken
    name:     string    = ""
    value:    string    = ""
    needed:   u32
    actual:   u32
    counted:  bool
    atLeast:  bool
    element:  bool     // The token is where an element of the list must start
}

// First words of the clauses of a signature. `keeps` comes after the place that keeps, and `apart from` after the one that ends.
private const ClauseWords: [..] const string = ["result", "ends", "drops", "lends", "holds", "locks", "waits", "on", "never"]

// Holds what an `if` or a `while` tests.
private struct FlowTest
{
    node:       NodeId     // The condition, or the declaration
    constraint: NodeId     // What follows `where`, or zero
    isBinding:  bool
}

private struct SyntaxParser
{
    source:      *const SourceFile
    tokens:      *const TokenList
    tree:        *SyntaxTree
    diagnostics: *DiagnosticList
    options:     ParseOptions
    items:       [*] const Token
    scratch:     Array!{u32}     // Lists under construction, innermost last
    index:       u32             // Current token
    last:        u32             // Final token, the end of the file
    kind:        TokenKind       // Kind of the current token
    context:     Context
    depth:       Depth     // Delimiters open around the current token
    parallelRangeDepth: Depth = NoDepth     // Where a range after a capture initializer needs a grouped OR
    headerDepth: Depth = NoDepth     // Where a `{` opens the body of a control statement
    withDepth:    Depth = NoDepth     // Where a `{` opens the statement of a with header
    captureStop: Depth = NoDepth     // Where a `|` can close a capture list
    resultDepth: Depth = NoDepth     // Where a function type needs parentheses in a return type
    list:        OpenList

    lastStatement:   NodeId                // Previous statement of the list being read
    lastStatementAt: TokenId               // Its first token
    lastError:       TokenId = NoToken     // A token reports one error, however many rules reject it
    silenced:        bool                  // The last error was not reported, so its notes are not either
    parenTypeInner:  TokenId = NoToken     // First token of the parenthesized type being read
    operandFirst:    TokenId = NoToken     // Tokens of the last operand of a type constructor
    operandLast:     TokenId = NoToken
    topLevelAccess:  TokenId = NoToken     // Access word that applies here
    isPublicFile:    bool                 // A '#global' directive gives declarations public access
    inStatement:     bool                 // A function declared here belongs to a local scope
    memberAccess:    TokenId = NoToken
    memberReadOnly:  TokenId = NoToken
    topLevelStorage: u16     // Storage words that apply here
    memberStorage:   u16
    legacyGenerics:  bool     // Inside a generic list written before the name

    // A declaration with a `#fwd` parameter is read twice, once per form.
    forwardMove:    bool     // This pass builds the `#move` form
    forwardActive:  bool     // Inside the body of such a function
    forwardIsMove:  bool     // Form the enclosing function has
    forwardSeen:    bool     // The parameter list being read has a `#fwd` parameter
    inMethodParams: bool     // The parameter list being read is the one of a `mtd`
    forwardTrigger: bool     // The statement being read must be read again
    nesting:        u32      // Rules under way that a source can nest without bound
    links:          u32      // Links of the longest chains of the expression being read, one in the first operand of the other
    abandoned:      bool     // The source nests too deep: the rest of it is not read
    forwardDepth:   u32      // Second passes under way, which report nothing
    forwardCount:   u32      // Functions with a `#fwd` parameter that hold what is read
}

private impl SyntaxParser
{
    ////////////////////////////////////////////////////////////////////////////////////////////////
    // Tokens

    #[Swag.Inline]
    {
        mtd const next()->TokenKind   => .index >= .last ? .EndOfFile : .items[.index + 1].kind
        mtd const nextIs(kind: TokenKind)->bool => .index < .last and .items[.index + 1].kind == kind
        mtd const flags()->TokenFlags => .items[.index].flags
        mtd const startsLine()->bool  => (.items[.index].flags & .EolBefore) != .Zero
        mtd const spaced()->bool      => (.items[.index].flags & (.EolBefore | .BlankBefore)) != .Zero
        mtd const blankBefore()->bool => (.items[.index].flags & .BlankBefore) != .Zero
        mtd const atEnd()->bool       => .index >= .last

        // Takes the current token and returns it.
        mtd consume()->TokenId
        {
            let result = .index
            if .index >= .last
            {
                return NoToken
            }

            if (.kind >= .SymLeftParen and .kind <= .SymRightCurly) or .kind == .SymAttrStart
            {
                .trackDelimiter()
            }

            .index += 1
            .kind  = .items[.index].kind
            return result
        }

        // Takes the current token if it is of `kind`.
        mtd accept(kind: TokenKind)->bool
        {
            if .kind != kind
            {
                return false
            }

            discard .consume()
            return true
        }

        mtd add(kind: AstKind, token: TokenId, a = 0_u32, b = 0_u32, flags = 0_u8, modifiers = 0_u16)->NodeId
        {
            return .tree.add(kind, token, a, b, flags, modifiers)
        }
    }

    mtd trackDelimiter()
    {
        switch .kind
        {
        case .SymLeftParen:    .depth.paren += 1
        case .SymRightParen:   .depth.paren -= 1
        case .SymLeftBracket, .SymAttrStart: .depth.bracket += 1
        case .SymRightBracket: .depth.bracket -= 1
        case .SymLeftCurly:    .depth.curly += 1
        case .SymRightCurly:   .depth.curly -= 1
        default: break
        }
    }

    mtd acceptToken(kind: TokenKind)->TokenId => .kind == kind ? .consume() : NoToken

    mtd const kindAt(token: TokenId)->TokenKind => .items[token].kind

    mtd const touchesAfter(token: TokenId, kind: TokenKind)->bool
    {
        return token < .last and .kindAt(token + 1) == kind and
               (.items[token + 1].flags & (.BlankBefore | .EolBefore)) == .Zero
    }

    mtd const textOf(token: TokenId)->string => .source.slice(.items[token].start, .tokens.lengthOf(token))

    mtd const sameDepth(depth: *const Depth)->bool
    {
        return .depth.paren == depth.paren and
               .depth.bracket == depth.bracket and
               .depth.curly == depth.curly
    }

    // Closes the list started at `mark` in the scratch storage.
    mtd takeList(mark: u64)->u32
    {
        let result = .tree.addList(.scratch.toSlice()[mark until .scratch.count])
        .scratch.resize(mark)
        return result
    }

    mtd pushNode(node: NodeId)
    {
        if node != 0
        {
            .scratch.add(node)
        }
    }

    ////////////////////////////////////////////////////////////////////////////////////////////////
    // Errors

    mtd error(id: DiagnosticId, token: TokenId, details: Details = {})
    {
        let item = .items[token]
        .errorAt(id, token, item.start, .tokens.lengthOf(token), details)
    }

    // Reports an error over all the tokens of a node.
    mtd errorNode(id: DiagnosticId, node: NodeId, details: Details = {})
    {
        if node == 0
        {
            .error(id, .index, details)
            return
        }

        var first, last = .tree.nodes[node].token
        .extendRange(node, ref first, ref last)
        let start = .items[first].start
        .errorAt(id, .tree.nodes[node].token, start, .items[last].start + .tokens.lengthOf(last) - start, details)
    }

    mtd extendRange(node: NodeId, first, last: *TokenId)
    {
        var children: Array!{NodeId}
        .tree.children(node, ref children)
        for child in children
        {
            let token = .tree.nodes[child].token
            deref first = Math.min(deref first, token)
            deref last  = Math.max(deref last, token)
            .extendRange(child, first, last)
        }
    }

    #[Swag.NoInline]
    mtd errorAt(id: DiagnosticId, token: TokenId, start, length: u32, details: Details)
    {
        .silenced  = token == .lastError or .forwardDepth != 0 or .abandoned
        .lastError = token
        if .silenced
        {
            return
        }

        var expected = details.expected
        var value    = details.value
        if id == .ParserErrUnexpectedToken
        {
            expected = .missingOpening(token)
        }
        else if id == .ParserErrCstyleLogicalOp
        {
            switch .kindAt(token)
            {
            case .SymAmpersandAmpersand: value = "and"
            case .SymPipePipe: value = "or"
            default: value = "not"
            }
        }

        let list = .distantList(id, token, details.element)
        var full = details
        full.list = list
        .emit(id, token, start, length, full, expected, value)
        switch id
        {
        case .ParserErrCstyleLogicalOp:
            .diagnostics.edit(length, .kindAt(token) == .SymBang ? "not " : value)

        case .ParserErrInterfaceMethodMustUseMtd:
            .diagnostics.edit(length, "mtd")

        case .ParserErrAnonymousStructNeedsKeyword:
            .diagnostics.edit(0, "struct ")

        case .ParserErrReturnTypeNeedsArrow:
            .diagnostics.edit(length, length == 0 ? "-> " : "->")

        case .ParserErrReturnFunctionNeedsParentheses:
            .diagnostics.edit(0, "(")
            .closeReturnedFunction(start + length)

        case .ParserErrSpacedPostfix where start != .items[token].start:
            .diagnostics.edit(length, "")

        case .ParserErrScopeSpelling:
            .diagnostics.edit(length, ".")

        case .ParserErrElifSpelling:
            .diagnostics.edit(length, "else if")

        case .ParserErrHashIfSpelling:
            .diagnostics.edit(length, "#static if")

        case .ParserErrCaseBrace:
            .diagnostics.edit(length, ": scope")

        case .ParserErrConstraintIntroducer:
            .diagnostics.edit(length, "when")

        case .ParserErrMemberSemicolon:
            .diagnostics.edit(length, ",")

        case .ParserErrSliceSpelling where .kind == .SymRightBracket:
            .diagnostics.edit(length, " until ")

        case .ParserErrVarStruct, .ParserErrDuplicatedModifier where not .kindAt(token).isModifier():
            let next = .items[token + 1].start
            var last = start + length
            while last < next and (.source.text()[last] == ' ' or .source.text()[last] == '\t')
            {
                last += 1
            }

            .diagnostics.edit(last - start, "")

        default:
            break
        }

        if id == .ParserErrUnexpectedToken and expected != .Invalid
        {
            .place(.ParserNoteNoMatchingOpening, token, {expected: expected})
        }
        else if list.count != 0
        {
            .place(.ParserNoteListStartsHere, .list.first - 1, {list: list})
        }
    }

    // A group of nested return types can end at one byte. Keep those closers in one source edit.
    mtd closeReturnedFunction(end: u32)
    {
        let items = ref .diagnostics.items
        var close = DiagnosticEdit{end, 0, ")"}
        if items.count > 1
        {
            let previous = ref items[items.count - 2]
            if previous.id == .ParserErrReturnFunctionNeedsParentheses and
               previous.edits.count == 2 and previous.edits[1].start == end
            {
                close = previous.edits.popBack()
                close.text.append(")")
            }
        }

        items.backPtr().edits.add(#move close)
    }

    // Returns the name of the list that `token` is in, or nothing when the source around the token shows it.
    mtd const distantList(id: DiagnosticId, token: TokenId, isElement: bool)->string
    {
        switch id
        {
        case .ParserErrUnexpectedToken, .ParserErrExpectedToken, .ParserErrExpectedTokenBefore,
             .ParserErrExpectedTokenFam, .ParserErrExpectedTokenFamBefore, .ParserErrInvalidType:
            break

        default: return ""
        }

        // The error can be in other delimiters, inside of an element.
        let first = .list.first
        if first == 0 or token < first or not .sameDepth(ref .list.depth)
        {
            return ""
        }

        // Far enough, the line does not matter.
        const Near = 64_u32
        if token - first < Near
        {
            var isDistant: bool
            for i in first to token where (.items[i].flags & .EolBefore) != .Zero
            {
                isDistant = true
                break
            }

            if not isDistant
            {
                return ""
            }
        }

        // An expression or a type in a block is wrong by itself, but not what starts a member or a statement: the block can be
        // the one that lost its end.
        let isMember = .list.kind == .Aggregate and
                       id == .ParserErrExpectedTokenFamBefore and
                       (.items[token].flags & .EolBefore) != .Zero
        if .list.kind <= .Interface and not isElement and not isMember
        {
            return ""
        }

        let open = .kindAt(first - 1)
        switch .list.kind
        {
        case .Attributes:            return "attribute list"
        case .Arguments:             return open == .SymLeftBracket ? "array literal" : "argument list"
        case .NamedArguments:        return open == .SymLeftCurly ? "initializer list" : "argument list"
        case .GenericParams:         return "generic parameter list"
        case .GenericArguments:      return "generic argument list"
        case .Captures:              return "capture list"
        case .LambdaParams, .LambdaTypeParams, .FunctionParams: return "parameter list"
        case .Enumeration:           return open == .SymLeftCurly ? "enum body" : ""
        case .Aggregate:             return open == .SymLeftCurly ? "struct or union body" : ""
        case .Interface:             return open == .SymLeftCurly ? "interface body" : ""
        case .TopLevel, .Statements: return open == .SymLeftCurly ? "block" : ""
        }
    }

    // Completes the error just reported with another place of the source.
    mtd note(id: DiagnosticId, token: TokenId, details: Details = {})
    {
        if not .silenced
        {
            .emit(id, token, .items[token].start, .tokens.lengthOf(token), details, details.expected, details.value)
        }
    }

    // Marks a place of the error just reported, which the reader sees next to it.
    mtd place(id: DiagnosticId, token: TokenId, details: Details = {})
    {
        if not .silenced
        {
            .note(id, token, details)
            .diagnostics.foldLast()
        }
    }

    // Returns the delimiter that would explain a closing one nothing opened.
    mtd const missingOpening(token: TokenId)->TokenKind
    {
        switch .kindAt(token)
        {
        case .SymRightParen:   return .depth.paren == 0 ? .SymLeftParen : .Invalid
        case .SymRightBracket: return .depth.bracket == 0 ? .SymLeftBracket : .Invalid
        case .SymRightCurly:   return .depth.curly == 0 ? .SymLeftCurly : .Invalid
        default: return .Invalid
        }
    }

    mtd emit(id: DiagnosticId, token: TokenId, start, length: u32, details: Details, expected: TokenKind, value: string)
    {
        // Every argument a template may name, from the token and its neighbors.
        // The texts outlive the list that borrows them.
        var tok, previous, following, symbol, what, count, actual, because: String
        var list: Array!{DiagnosticArgument}
        let kind = .kindAt(token)
        if kind != .EndOfFile
        {
            tok = shorten(.textOf(token))
            list.add({"tok", tok})
        }

        list.add({"tok-fam", familyOf(kind)})
        list.add({"a-tok-fam", articleOf(kind)})
        if token > 0
        {
            previous = shorten(.textOf(token - 1))
            list.add({"prev-tok", previous})
            list.add({"prev-tok-fam", familyOf(.kindAt(token - 1))})
            list.add({"prev-a-tok-fam", articleOf(.kindAt(token - 1))})
        }

        if token < .last
        {
            following = shorten(.textOf(token + 1))
            list.add({"next-tok", following})
            list.add({"next-tok-fam", familyOf(.kindAt(token + 1))})
            list.add({"next-a-tok-fam", articleOf(.kindAt(token + 1))})
        }

        if expected != .Invalid
        {
            list.add({"expect-tok", expected.spelling()})
            list.add({"expect-tok-fam", familyOf(expected)})
            list.add({"expect-a-tok-fam", articleOf(expected)})
        }

        if details.list.count != 0
        {
            because = String.join("in this ", details.list)
            list.add({"because", because})
            list.add({"what", details.list})
        }

        if details.symbol != NoToken or details.name.count != 0
        {
            symbol = details.symbol != NoToken ? shorten(.textOf(details.symbol)) : String.from(details.name)
            list.add({"sym", symbol})
        }

        if details.counted
        {
            let form = details.atLeast ? "at least % %" : "% %"
            what   = Format.toString(form, details.needed, details.needed == 1 ? "argument" : "arguments")
            count  = Format.toString("%", details.needed)
            actual = Format.toString("%", details.actual)
            list.add({"what", what})
            list.add({"count", count})
            list.add({"value", actual})
        }
        else if value.count != 0
        {
            list.add({"value", value})
        }

        .diagnostics.report(id, start, length, list.toSlice())
    }

    // Reports a modifier that conflicts with an earlier one.
    mtd errorRepeated(id: DiagnosticId, token, previous: TokenId)
    {
        .error(id, token)
        .place(.ParserNoteOtherDef, previous)
    }

    mtd errorCount(id: DiagnosticId, callee, token: TokenId, node: NodeId, needed, actual: u32, atLeast = false)
    {
        let details = Details{symbol: callee, needed: needed, actual: actual, counted: true, atLeast: atLeast}
        if node != 0
        {
            .errorNode(id, node, details)
        }
        else
        {
            .error(id, token, details)
        }
    }

    ////////////////////////////////////////////////////////////////////////////////////////////////
    // Recovery

    // Skips to one of `targets` outside of any nested delimiters, or to the next line if `lineOnly`.
    mtd skipTo(lineOnly: bool, targets: TokenKind...)->bool
    {
        let start  = .index
        var nested = 0_u32
        while not .atEnd()
        {
            if lineOnly and .startsLine() and .index != start
            {
                return false
            }

            if nested == 0
            {
                for target in targets where target == .kind
                {
                    return true
                }
            }

            switch .kind
            {
            case .SymLeftParen, .SymLeftBracket, .SymLeftCurly, .SymAttrStart: nested += 1
            case .SymRightParen, .SymRightBracket, .SymRightCurly: nested -= nested != 0 ? 1_u32 : 0
            default: break
            }

            discard .consume()
        }

        return false
    }

    // Takes a token of `kind`, or reports `id` and takes nothing.
    mtd expectToken(kind: TokenKind, id: DiagnosticId)->TokenId
    {
        if .kind == kind
        {
            return .consume()
        }

        .error(id, .index, {expected: kind})
        if kind == .Identifier
        {
            if .kind == .KwdUnnamed
            {
                .place(.ParserNoteUnnamedNotAName, .index)
                .note(.ParserHelpUnnamedNotAName, .index)
            }
            else if .kind == .SymQuestion
            {
                .place(.ParserNoteQuestionNotABinding, .index)
                .note(.ParserHelpQuestionNotABinding, .index)
            }
            else if .kind.isKeyword() or .kind.isCompiler() or .kind.isType() or .kind.isModifier()
            {
                .place(.ParserNoteReservedIdentifier, .index)
            }
        }

        return NoToken
    }

    // Takes the token that closes what `open` opened. Otherwise reports it and skips to it, or to
    // `stop` if that comes first.
    mtd expectClosing(kind: TokenKind, open: TokenId, stop = TokenKind.SymSemiColon, otherStop = TokenKind.SymLeftCurly)->bool
    {
        if .accept(kind)
        {
            return true
        }

        if open <= .last and matchingDelimiter(.kindAt(open)) == kind
        {
            .error(.ParserErrExpectedClosingBefore, .index, {expected: kind})
            .place(.ParserNoteInsertMissingClosing, .index, {expected: kind})
            .place(.ParserNoteOpening, open, {expected: kind})
        }

        discard .skipTo(true, stop, otherStop, kind)
        discard .accept(kind)
        return false
    }

    mtd expectEndStatement()
    {
        if .startsLine() or .kind == .EndOfFile or
           (.index > 0 and .lastError == .index - 1 and .kindAt(.lastError) == .SymSemiColon)
        {
            return
        }

        switch .kind
        {
        case .SymRightCurly, .SymRightParen, .SymRightBracket:
            return

        case .CompilerCode:
            return     // Code given to the call before it

        case .SymSemiColon:
            .reportStatementSemicolon()
            return

        case .SymComma:

            // A comma cannot start the next statement.
            .error(.ParserErrUnexpectedToken, .index)

        default:
            let previous = .index - 1
            .errorAt(.ParserErrExpectedSepStmt, previous, .items[previous].start + .tokens.lengthOf(previous) - 1, 1, {})
            if not .silenced
            {
                .diagnostics.label(.items[previous].start + .tokens.lengthOf(previous), 1, "")
            }

            .place(.ParserNoteNextStatement, .index)
        }

        discard .skipTo(true, .SymRightCurly, .SymRightParen, .SymRightBracket, .SymSemiColon)
    }

    // Treats an old statement separator as a boundary so the next statement still parses.
    mtd reportStatementSemicolon()
    {
        let token = .consume()
        .error(.ParserErrStatementSemicolon, token)
        if not .silenced
        {
            .diagnostics.edit(1, .startsLine() or .atEnd() ? "" : "\n")
        }
    }

    // Finds the block that is really left open when a file ends inside one.
    //
    // A block that lost its `}` takes the one of its parent, so the outermost brace is the one found
    // open. The guilty one shows itself by a `}` that does not line up with its own first line.
    mtd const findMisalignedBlock(open: TokenId)->TokenId
    {
        var opens:   Array!{TokenId}
        var indents: Array!{u32}
        var indent = 0_u32
        for i in open + 1 to .last
        {
            let kind      = .kindAt(i)
            let lineStart = (.items[i].flags & .EolBefore) != .Zero
            if lineStart
            {
                indent = .columnOf(i)
            }

            if kind == .SymLeftCurly
            {
                opens.add(i)
                indents.add(indent)
            }
            else if kind == .SymRightCurly and not opens.isEmpty()
            {
                let inner       = opens.popBack()
                let innerIndent = indents.popBack()
                if lineStart and indent != innerIndent
                {
                    return inner
                }
            }
        }

        return NoToken
    }

    mtd const columnOf(token: TokenId)->u32
    {
        let bytes = .source.start()
        let start = .items[token].start
        var at    = start
        while at > 0 and bytes[at - 1] != '\n' and bytes[at - 1] != '\r'
        {
            at -= 1
        }

        return start - at
    }

    ////////////////////////////////////////////////////////////////////////////////////////////////
    // Lists

    mtd parseElement(kind: ListKind)->NodeId
    {
        if not .enter()
        {
            return 0
        }

        defer .nesting -= 1
        switch kind
        {
        case .TopLevel:         return .parseTopLevelStatement()
        case .Statements:       return .parseStatement()
        case .Enumeration:      return .parseEnumValue()
        case .Aggregate:        return .parseMember()
        case .Interface:        return .parseInterfaceMember()
        case .Attributes:       return .parseAttribute()
        case .Arguments:        return .parseExpression()
        case .NamedArguments:   return .parseNamedArgument()
        case .GenericParams:    return .parseGenericParam()
        case .GenericArguments: return .parseGenericArgument()
        case .Captures:         return .parseCapture()
        case .LambdaParams:     return .parseLambdaParam(false)
        case .LambdaTypeParams: return .parseLambdaParam(true)
        case .FunctionParams:   return .parseFunctionParam()
        }
    }

    // Returns whether the current token ends a list closed by `close`. A `#static switch` section
    // also ends at the next one.
    mtd const atListEnd(close: TokenKind, section: bool)->bool
    {
        return .kind == close or (section and (.kind == .KwdCase or .kind == .KwdDefault))
    }

    // Reads what separates two elements. Returns false when the list must stop there.
    mtd parseSeparator(kind: ListKind, close: TokenKind, section: bool)->bool
    {
        switch kind
        {
        case .TopLevel:
            if not .accept(.SymComma)
            {
                .expectEndStatement()
            }

            return true

        case .Statements:
            if not .acceptLocalDeclarationComma(.lastStatement)
            {
                .expectEndStatement()
            }

            return true

        case .Enumeration, .Aggregate, .Interface:
            if .kind == .SymSemiColon
            {
                .error(.ParserErrMemberSemicolon, .consume())
                return true
            }

            if .accept(.SymComma) or .atListEnd(close, section) or .startsLine()
            {
                return true
            }

        default:
            if .accept(.SymComma) or .atListEnd(close, section)
            {
                return true
            }
        }

        .error(.ParserErrExpectedTokenBefore, .index, {expected: .SymComma})
        let paren   = .depth.paren != 0 ? TokenKind.SymRightParen : .SymComma
        let bracket = .depth.bracket != 0 ? TokenKind.SymRightBracket : .SymComma
        let curly   = .depth.curly != 0 ? TokenKind.SymRightCurly : .SymComma
        let word    = section ? TokenKind.KwdCase : .SymComma
        let other   = section ? TokenKind.KwdDefault : .SymComma
        discard .skipTo(false, .SymComma, close, paren, bracket, curly, word, other)
        return not .atOuterClosing()
    }

    // A comma can separate local declarations without changing how other statements end.
    mtd acceptLocalDeclarationComma(node: NodeId)->bool
    {
        if .kind != .SymComma
        {
            return false
        }

        let kind = .tree.kindOf(node)
        if kind != .SingleVarDecl and kind != .MultiVarDecl and kind != .VarDeclDestructuring
        {
            return false
        }

        switch .next()
        {
        case .KwdVar, .KwdConst, .KwdLet, .KwdLate, .KwdTls, .KwdGroupShared, .KwdGlobal,
             .SymRightCurly, .KwdCase, .KwdDefault:
            discard .consume()
            return true

        default:
            return false
        }
    }

    mtd const atOuterClosing()->bool
    {
        switch .kind
        {
        case .SymRightParen:   return .depth.paren != 0
        case .SymRightBracket: return .depth.bracket != 0
        case .SymRightCurly:   return .depth.curly != 0
        default: return false
        }
    }

    // Reads elements up to `close`, which is not taken.
    mtd parseListUntil(kind: ListKind, close: TokenKind, section = false)->u32
    {
        let mark          = .scratch.count
        let forwards      = kind <= .Statements or kind == .Aggregate or kind == .Interface
        let lastStatement = .lastStatement
        let list          = .list
        .lastStatement = 0
        .list = {kind, .index, .depth}
        while not .atEnd() and not .atListEnd(close, section)
        {
            let start = .index
            if forwards
            {
                .parseForwarding(kind)
            }
            else
            {
                .pushNode(.parseElement(kind))
            }

            if not .parseSeparator(kind, close, section)
            {
                break
            }

            if .index == start
            {
                discard .consume()
            }
        }

        .lastStatement = lastStatement
        .list = list
        return .takeList(mark)
    }

    // Reads one declaration, and reads it again when it has a `#fwd` parameter: the first form copies
    // it, the second one moves it.
    mtd parseForwarding(kind: ListKind)
    {
        let start   = .index
        let depth   = .depth
        let move    = .forwardMove
        let trigger = .forwardTrigger
        .forwardMove    = false
        .forwardTrigger = false
        let node = .parseElement(kind)
        .pushNode(node)
        if .forwardTrigger and node != 0 and .index != start and not .abandoned
        {
            let after      = .index
            let afterDepth = .depth
            .seek(start, depth)
            .forwardMove    = true
            .forwardTrigger = false
            .forwardDepth   += 1
            .pushNode(.parseElement(kind))
            .forwardDepth -= 1
            .seek(after, afterDepth)
        }

        .forwardMove    = move
        .forwardTrigger = trigger
    }

    // Enters a rule that can contain itself. Every success is paired with a decrement of `nesting`.
    //
    // Past the limit, one error replaces whatever the end of the source would report.
    #[Swag.Inline]
    mtd enter()->bool
    {
        .nesting += 1
        return .nesting <= .options.maxNesting or .abandon(.ParserErrNestingTooDeep, .options.maxNesting)
    }

    // Starts to count the links of an expression, and returns what [[endChain]] needs.
    #[Swag.Inline]
    mtd startChain()->u32
    {
        let outer = .links
        .links = 0
        return outer
    }

    #[Swag.Inline]
    mtd endChain(outer: u32) { .links = Math.max(outer, .links) }

    // Adds one link to a chain, after its operand.
    #[Swag.Inline]
    mtd addLink()
    {
        .links += 1
        if .links > .options.maxLinks
        {
            discard .abandon(.ParserErrChainTooLong, .options.maxLinks)
        }
    }

    // Reports what goes past `limit`, and skips the rest of the source.
    #[Swag.NoInline]
    mtd abandon(id: DiagnosticId, limit: u32)->bool
    {
        let text = Format.toString("%", limit)
        .error(id, .index, {value: text})
        .abandoned = true
        .index     = .last
        .kind      = .EndOfFile
        return false
    }

    mtd seek(index: u32, depth: Depth)
    {
        .index = index
        .kind  = .items[index].kind
        .depth = depth
    }

    // Reads a list and its two delimiters.
    mtd parseList(kind: ListKind, open: TokenKind)->u32
    {
        let openToken = .index
        if not .accept(open)
        {
            discard .expectToken(open, .ParserErrExpectedTokenBefore)
            if not .skipTo(false, open)
            {
                return 0
            }

            discard .consume()
        }

        // What holds a block takes more of the stack than an expression does.
        const BlockWeight = 2_u32
        let nesting = .nesting
        if open == .SymLeftCurly
        {
            .nesting += BlockWeight
            if .nesting > .options.maxNesting
            {
                discard .abandon(.ParserErrNestingTooDeep, .options.maxNesting)
            }
        }

        let close  = matchingDelimiter(open)
        let result = .parseListUntil(kind, close)
        .nesting = nesting
        if not .accept(close)
        {
            .error(.ParserErrExpectedClosing, openToken, {expected: close})
            .place(.ParserNoteOpening, openToken, {expected: close})
            if close == .SymRightCurly and .kind == .EndOfFile and not .silenced
            {
                let inner = .findMisalignedBlock(openToken)
                if inner != NoToken
                {
                    .note(.ParserNoteUnclosedCandidate, inner)
                }
            }
        }

        return result
    }

    mtd parseBlock(node: AstKind, kind: ListKind)->NodeId
    {
        let token = .index
        return .add(node, token, .parseList(kind, .SymLeftCurly))
    }

    mtd parseCodeBlock()->NodeId => .parseBlock(.EmbeddedBlock, .Statements)

    mtd parseBlockOf(kind: ListKind)->NodeId
    {
        switch kind
        {
        case .TopLevel:    return .parseBlock(.TopLevelBlock, kind)
        case .Enumeration: return .parseBlock(.EnumBody, kind)
        case .Aggregate:   return .parseBlock(.AggregateBody, kind)
        case .Interface:   return .parseBlock(.InterfaceBody, kind)
        default:           return .parseBlock(.EmbeddedBlock, kind)
        }
    }

    ////////////////////////////////////////////////////////////////////////////////////////////////
    // Expressions

    mtd parseExpression()->NodeId
    {
        if not .enter()
        {
            return 0
        }

        defer .nesting -= 1
        let outer = .startChain()
        defer .endChain(outer)

        // Most expressions have no operator.
        let start = .index
        let first = .parsePrefix()
        if not isOperator(.kind)
        {
            return first
        }

        // The conditional forms read their right side recursively, so they bind to the right.
        let left = .parseLogicalAfter(.parseComparisonAfter(.parseBinaryAfter(first, start, 0), start, 0), 0)
        if .kind == .KwdAs and not .startsLine() and .next().isType()
        {
            let token = .consume()
            .error(.ParserErrInfixCastSpelling, token)
            return .add(.CastExpr, token, .parseWrittenType(), left, NodeFlag.CastExplicit)
        }

        if .kind == .KwdOrElse
        {
            let token = .consume()
            return .add(.NullCoalescingExpr, token, left, .parseFallback(token))
        }

        if .kind == .SymQuestion
        {
            let token = .consume()
            let yes   = .parseExpression()
            discard .expectToken(.SymColon, .ParserErrExpectedTokenBefore)
            let no = .parseExpression()
            return .tree.addWide(.ConditionalExpr, token, 0, 0, left, yes, no)
        }

        return left
    }

    // Reads an exit or an expression whose operators bind tighter than `orelse`.
    mtd parseFallback(token: TokenId)->NodeId
    {
        switch .kind
        {
        case .KwdReturn:   return .parseReturn(fallback: true)
        case .KwdBreak:    return .parseBreak()
        case .KwdContinue: return .add(.ContinueStmt, .consume())
        case .KwdFail:     return .parseFail()
        default:           break
        }

        let start    = .index
        let fallback = .parseExpression()
        let kind = .tree.kindOf(fallback)
        if .isComparisonNode(fallback) or kind == .LogicalExpr or kind == .ConditionalExpr
        {
            .errorOperand(.ParserErrOrElseBeforeOperator, start, .index - 1, token)
        }

        return fallback
    }

    // Reads `and` and `or`.
    mtd parseLogical(minimum: s32)->NodeId => .parseLogicalAfter(.parseComparison(0), minimum)

    // Reads what follows the first operand of `and` and `or`.
    mtd parseLogicalAfter(first: NodeId, minimum: s32)->NodeId
    {
        var left = first
        while left != 0
        {
            let precedence = .kind == .KwdAnd ? 2 : .kind == .KwdOr ? 1 : -1
            if precedence < minimum
            {
                if .kind == .SymAmpersandAmpersand or .kind == .SymPipePipe
                {
                    .error(.ParserErrCstyleLogicalOp, .index)
                }

                break
            }

            let token = .consume()
            let links = .startChain()
            let right = .parseLogical(precedence + 1)
            .endChain(links)
            .addLink()
            if right == 0
            {
                return 0
            }

            left = .add(.LogicalExpr, token, left, right)
        }

        return left
    }

    // Reads comparisons, type tests, and membership tests.
    mtd parseComparison(minimum: s32)->NodeId
    {
        let start = .index
        return .parseComparisonAfter(.parseBinary(0), start, minimum)
    }

    // Reads what follows the first operand of a comparison, which starts at `start`.
    //
    // A comparison never compares another one without parentheses.
    mtd parseComparisonAfter(first: NodeId, start: TokenId, minimum: s32)->NodeId
    {
        var left = first
        while left != 0
        {
            let kind = .kind
            let isNotIn = kind == .KwdNot and .nextIs(.KwdIn)
            let precedence = comparisonPrecedence(isNotIn ? .KwdIn : kind)
            if precedence < minimum
            {
                break
            }

            let token = .consume()
            .checkNotOperand(left, start, token)
            if .isComparisonNode(left)
            {
                .errorOperand(.ParserErrChainedComparison, start, token - 1, token)
            }

            if kind == .KwdIn or isNotIn
            {
                if isNotIn
                {
                    discard .consume()
                }

                .addLink()
                left = .parseMembership(left, token)
                continue
            }

            if kind == .KwdIs
            {
                .addLink()
                let negation = .acceptToken(.KwdNot)

                // A leading dot names a case of a tagged union.
                var target: NodeId
                if .kind == .SymDot
                {
                    target = .parseAutoMember()
                }
                else if .kind == .Identifier or .kind == .SymLeftParen
                {
                    target = .parseDynamicType()
                }
                else
                {
                    target = .parseType()
                }

                left = .add(.IsTypeExpr, token, left, target)
                if negation != NoToken
                {
                    .addLink()
                    left = .add(.UnaryExpr, negation, left)
                }

                continue
            }

            let rightStart = .index
            let links      = .startChain()
            let right      = .parseComparison(precedence + 1)
            .endChain(links)
            .addLink()
            if right == 0
            {
                return 0
            }

            if .isComparisonNode(right)
            {
                .errorOperand(.ParserErrChainedComparison, rightStart, .index - 1, token)
            }

            left = .add(.RelationalExpr, token, left, right)
        }

        return left
    }

    // Reads a nonempty parenthesized list of values and ranges.
    mtd parseMembership(value: NodeId, token: TokenId)->NodeId
    {
        let open = .expectToken(.SymLeftParen, .ParserErrExpectedTokenBefore)
        if open == NoToken
        {
            return 0
        }

        let mark = .scratch.count
        if .kind == .SymRightParen
        {
            .error(.ParserErrEmptyMembership, .index)
        }
        else
        {
            for
            {
                .pushNode(.parseRange())
                if not .accept(.SymComma) or .kind == .SymRightParen
                {
                    break
                }
            }
        }

        let items = .takeList(mark)
        discard .expectClosing(.SymRightParen, open)
        return .add(.MembershipExpr, token, value, items)
    }

    // Reads the arithmetic and bitwise operators by precedence climbing.
    mtd parseBinary(minimum: s32)->NodeId
    {
        let start = .index
        return .parseBinaryAfter(.parsePrefix(), start, minimum)
    }

    // Reads what follows the first operand of an operator, which starts at `start`.
    //
    // A shift or a bit operator never takes an arithmetic operand without parentheses.
    mtd parseBinaryAfter(first: NodeId, start: TokenId, minimum: s32)->NodeId
    {
        var left = first
        while left != 0
        {
            let precedence = binaryPrecedence(.kind)
            if precedence < minimum
            {
                break
            }

            if .kind == .SymPipe
            {
                if .sameDepth(ref .captureStop)
                {
                    break
                }

                if .sameDepth(ref .parallelRangeDepth)
                {
                    .error(.ParserErrParallelRangeOr, .index)
                }
            }

            if .startsLine()
            {
                .checkLineStartOperator()
            }

            if (.kind == .SymPlus or .kind == .SymMinus) and not .blankBefore() and .touchesAfter(.index, .kind) and .endsUpdate()
            {
                let add   = .kind == .SymPlus
                let token = .consume()
                discard .consume()
                .errorAt(.ParserErrPostfixUpdate, token, .items[token].start, 2, {value: add ? "+= 1" : "-= 1"})
                break
            }

            let token = .consume()
            .checkNotOperand(left, start, token)
            let modifiers  = .parseModifiers()
            let rightStart = .index
            let links      = .startChain()
            let right      = .parseBinary(precedence + 1)
            .endChain(links)
            .addLink()
            if right == 0
            {
                return 0
            }

            // Shifts and bit operators bind looser than arithmetic.
            if precedence < ArithmeticPrecedence
            {
                if .isArithmeticNode(left)
                {
                    .errorOperand(.ParserErrMixedBitArithmetic, start, token - 1, token)
                }

                if .isArithmeticNode(right)
                {
                    .errorOperand(.ParserErrMixedBitArithmetic, rightStart, .index - 1, token)
                }
            }

            left = .add(.BinaryExpr, token, left, right, 0, modifiers)
        }

        return left
    }

    // Distinguishes a postfix update from a binary operator followed by a sign.
    mtd const endsUpdate()->bool
    {
        let after = .items[.index + 2]
        return (after.flags & .EolBefore) != .Zero or
               after.kind == .EndOfFile or after.kind == .SymSemiColon or
               after.kind == .SymRightCurly or after.kind == .SymRightParen or
               after.kind == .SymRightBracket or after.kind == .SymComma or
               (after.kind == .SymLeftCurly and .sameDepth(ref .headerDepth))
    }

    mtd const isComparisonNode(node: NodeId)->bool
    {
        let kind = .tree.kindOf(node)
        return kind == .RelationalExpr or kind == .MembershipExpr or kind == .IsTypeExpr or
               (kind == .UnaryExpr and .tree.kindOf(.tree.slot(node, 0)) == .IsTypeExpr)
    }

    mtd const isArithmeticNode(node: NodeId)->bool => .tree.kindOf(node) == .BinaryExpr and binaryPrecedence(.kindAt(.tree.nodes[node].token)) >= ArithmeticPrecedence

    // Refuses `not` as the left operand of `operator`: `not a == b` compares `not a`.
    mtd checkNotOperand(operand: NodeId, start, operator: TokenId)
    {
        if .tree.kindOf(operand) == .UnaryExpr and .kindAt(.tree.nodes[operand].token) == .KwdNot and not .isComparisonNode(operand)
        {
            .errorOperand(.ParserErrNotBeforeOperator, start, operator - 1, operator)
        }
    }

    // Refuses the tokens from `first` to `last`, which `operator` takes or leaves as one operand
    // where a reader can expect another reading. The message gives the parentheses that keep it.
    mtd errorOperand(id: DiagnosticId, first, last, operator: TokenId)
    {
        let start  = .items[first].start
        let length = .items[last].start + .tokens.lengthOf(last) - start
        let value  = shorten(.source.slice(start, length))
        .errorAt(id, first, start, length, {symbol: operator, value: value})
    }

    // `-x` or `&x` at the start of a line reads as a prefix, but it goes on with the line above.
    mtd checkLineStartOperator()
    {
        let kind = .kind
        if (kind == .SymPlus or kind == .SymMinus or kind == .SymAmpersand) and
           (.items[.index + 1].flags & (.BlankBefore | .EolBefore)) == .Zero
        {
            .error(.ParserErrLineStartOperator, .index)
        }
    }

    mtd parsePrefix()->NodeId
    {
        if not .enter()
        {
            return 0
        }

        defer .nesting -= 1
        switch .kind
        {
        case .KwdUnwrap:
            return .parseErrorExpression()

        case .ModifierCopy, .ModifierMove, .KwdRef, .KwdDeref:
            let token = .consume()
            return .add(.UnaryExpr, token, .parsePrefix())

        case .SymAmpersand:
            .error(.ParserErrPrefixAmpersand, .index)
            discard .consume()
            return .parsePrefix()

        case .ModifierFwd:

            // `#move` in one form of the function, and nothing in the other one.
            if not .forwardActive
            {
                .error(.ParserErrFwdOutside, .index)
            }

            let token = .consume()
            if .forwardActive and .forwardIsMove
            {
                return .add(.UnaryExpr, token, .parsePrefix())
            }

            return .parsePrefix()

        case .KwdUnnamed:
            .error(.ParserErrUnnamedRead, .index)
            discard .consume()
            return 0

        case .SymBang:
            .error(.ParserErrCstyleLogicalOp, .index)
            discard .consume()
            return .parsePrefix()

        case .SymPlus, .SymMinus, .KwdNot, .SymTilde:
            let token = .consume()
            if .kind == .SymPlus or .kind == .SymMinus or .kind == .KwdNot or .kind == .SymTilde
            {
                .error(.ParserErrUnexpectedToken, .index)
                discard .consume()
            }

            return .add(.UnaryExpr, token, .parsePrefix())

        default:
            return .parsePostfix()
        }
    }

    // Reads an expression and the accesses, calls and indexes glued to it.
    mtd parsePostfix()->NodeId
    {
        let outer = .startChain()
        defer .endChain(outer)
        var node = .parsePrimary()
        if node == 0
        {
            return 0
        }

        var last     = node
        var optional = NoToken
        scope(chain)
        {
            for
            {
                if node != last
                {
                    last = node
                    .addLink()
                }

                switch .kind
                {
                case .SymBang:
                    let isGeneric = .nextIs(.SymLeftCurly)
                    if .spaced()
                    {
                        if .startsLine() or not isGeneric
                        {
                            break to chain
                        }

                        .reportSpacedPostfix()
                    }

                    if isGeneric
                    {
                        node = .parseGenericSuffix(node)
                        continue
                    }

                    let token = .consume()
                    if (.kind != .SymDot or .startsLine()) and ((.kind != .SymLeftBracket and .kind != .SymLeftParen) or .spaced())
                    {
                        .error(.ParserErrTerminalBang, token)
                    }

                    node = .tree.addWide(.ErrorManagementExpr, token, 0, 0, node, 0, 0, NoToken)

                case .SymDot, .SymQuestionDot:
                    if .startsLine()
                    {
                        break to chain
                    }

                    if .kind == .SymDot and .isRemovedErrorRead(node)
                    {
                        discard .consume()
                        .error(.ParserErrSwagErrRemoved, .index)
                        node = .parseName()
                        continue
                    }

                    let isOptional = .kind == .SymQuestionDot
                    let token      = .consume()
                    if not isOptional and .kindAt(.tree.nodes[node].token) == .NumberInteger and
                       (.atEnd() or .atOuterClosing() or .kind == .SymComma or .kind == .SymSemiColon)
                    {
                        .error(.ParserErrNumericDotNeedsMember, token)
                        break to chain
                    }

                    if isOptional and optional == NoToken
                    {
                        optional = token
                    }

                    node = .add(.MemberAccessExpr, token, node, .parseName(), isOptional ? NodeFlag.MemberOptional : 0_u8)

                case .SymColon:
                    if .startsLine() or not .touchesAfter(.index, .SymColon)
                    {
                        break to chain
                    }

                    node = .add(.MemberAccessExpr, .takeForeignScope(), node, .parseName())

                case .SymLeftBracket:
                    if .blankBefore()
                    {
                        break to chain
                    }

                    node = .parseIndex(node)

                case .SymLeftParen:
                    if .blankBefore()
                    {
                        if .startsLine()
                        {
                            break to chain
                        }

                        .reportSpacedPostfix()
                    }

                    node = .parseCall(node)

                case .SymLess:
                    if .blankBefore()
                    {
                        break to chain
                    }

                    let close = .flatAngleListEnd()
                    if close == NoToken or not .touchesAfter(close, .SymLeftParen)
                    {
                        break to chain
                    }

                    node = .parseForeignGeneric(node, close)

                case .SymLeftCurly:
                    if .blankBefore() or .sameDepth(ref .headerDepth)
                    {
                        break to chain
                    }

                    node = .parseInitializerList(node)

                default:
                    break to chain
                }
            }
        }

        // One node wraps the whole chain, which is what a null receiver skips.
        return optional != NoToken ? .add(.OptionalChainExpr, optional, node) : node
    }

    mtd takeForeignScope()->TokenId
    {
        let token = .consume()
        discard .consume()
        .errorAt(.ParserErrScopeSpelling, token, .items[token].start, 2, {})
        return token
    }

    // A space or tab can be removed, but a comment in the gap needs a manual edit.
    mtd reportSpacedPostfix()
    {
        let previous = .index - 1
        let start = .items[previous].start + .tokens.lengthOf(previous)
        let length = .items[.index].start - start
        for byte in .source.slice(start, length) where byte != ' ' and byte != '\t'
        {
            .error(.ParserErrSpacedPostfix, .index)
            return
        }

        .errorAt(.ParserErrSpacedPostfix, .index, start, length, {})
    }

    mtd parsePrimary()->NodeId
    {
        switch .kind
        {
        case .Identifier:
            return .parseGenericName()

        case .KwdMe, .CompilerUniq0, .CompilerUniq1, .CompilerUniq2, .CompilerUniq3, .CompilerUniq4,
             .CompilerUniq5, .CompilerUniq6, .CompilerUniq7, .CompilerUniq8, .CompilerUniq9:
            return .parseName()

        case .NumberInteger, .NumberBin, .NumberHex, .NumberFloat, .Character:
            return .parseSuffixedLiteral()

        case .StringLine, .StringMultiLine, .KwdTrue, .KwdFalse, .KwdNull:
            return .parseLiteral()

        case .CompilerFile, .CompilerModule, .CompilerLine, .CompilerSwcVersion,
             .CompilerSwcRevision, .CompilerSwcBuildNum, .CompilerBuildCfg,
             .CompilerCommand, .CompilerCallerLocation, .CompilerOs, .CompilerArch,
             .CompilerCpu, .CompilerSwagOs, .CompilerScopeName, .CompilerCurLocation:
            return .parseLiteral()

        case .ModifierRaw:
            return .parseRawString()

        case .KwdCast:
            return .parseCast()

        case .SymDot:
            return .parseAutoMember()

        case .SymLeftParen:
            return .parseParenthesized()

        case .SymLeftCurly:
            return .parseStructLiteral()

        case .KwdFunc, .KwdMtd:
            return .parseLambda()

        case .KwdAssume, .KwdTry, .KwdCatch, .KwdExpect:
            return .parseErrorExpression()

        case .SymLeftBracket:
            let token = .index
            return .add(.ArrayLiteral, token, .parseList(.Arguments, .SymLeftBracket))

        case .TypeAny, .TypeCString, .TypeString, .TypeTypeInfo, .TypeVoid,
             .TypeBool, .TypeS8, .TypeS16, .TypeS32, .TypeS64, .TypeU8, .TypeU16,
             .TypeU32, .TypeU64, .TypeRune, .TypeF32, .TypeF64, .KwdConst,
             .KwdStruct, .KwdUnion, .SymAsterisk, .KwdMaybe, .ModifierSimd:
            return .parseType()

        case .CompilerType:
            return .parseCompilerType()

        case .CompilerTypeOf, .CompilerKindOf:
            return .parseTypeOf()

        case .CompilerGetTag:
            return .parseCompilerCall(3, 3)

        case .CompilerStringOf:
            return .parseCompilerCall(1, Swag.U32.Max)

        case .CompilerRun:
            return .parseRun()

        case .CompilerCode:
            return .parseCode()

        case .CompilerSizeOf, .CompilerAlignOf, .CompilerOffsetOf,
             .CompilerDeclType, .CompilerNameOf, .CompilerFullNameOf, .CompilerRunes,
             .CompilerIsConstExpr, .CompilerDefined, .CompilerInclude, .CompilerSafety,
             .CompilerSanity, .CompilerHasTag, .CompilerInject, .CompilerLocation:
            return .parseCompilerCallOne()

        default:
            .error(.ParserErrUnexpectedToken, .index)
            return 0
        }
    }

    // Reads an expression whose `{` at the same depth opens a body.
    mtd parseHeader()->NodeId
    {
        let saved = .headerDepth
        .headerDepth = .depth
        defer .headerDepth = saved
        return .parseExpression()
    }

    mtd parseRange()->NodeId
    {
        let low = .kind == .KwdTo or .kind == .KwdUntil ? 0_u32 : .parseExpression()
        if .kind == .KwdTo or .kind == .KwdUntil or .kind == .SymDotDot
        {
            let flags = .kind == .KwdTo ? NodeFlag.RangeInclusive : 0_u8
            let token = .consume()
            if .kindAt(token) == .SymDotDot
            {
                .error(.ParserErrRangeSpelling, token)
            }

            return .add(.RangeExpr, token, low, .parseExpression(), flags)
        }

        return low
    }

    mtd parseIndex(value: NodeId)->NodeId
    {
        let open = .consume()
        if .kind == .SymRightBracket
        {
            // `value[]` was the dereference. The operand alone keeps the rest of the source readable.
            .error(.ParserErrPostfixDeref, open)
            discard .consume()
            return value
        }

        let first = .index
        let low   = .kind == .KwdTo or .kind == .KwdUntil or .kind == .SymColon ? 0_u32 : .parseExpression()
        if .kind == .KwdTo or .kind == .KwdUntil or .kind == .SymColon
        {
            let flags     = .kind == .KwdTo ? NodeFlag.RangeInclusive : 0_u8
            let separator = .consume()
            let high      = .kind == .SymRightBracket ? 0_u32 : .parseExpression()
            if .kindAt(separator) == .SymColon
            {
                .error(.ParserErrSliceSpelling, separator)
            }

            let range = .add(.RangeExpr, first, low, high, flags)
            discard .expectClosing(.SymRightBracket, open)
            return .add(.IndexExpr, first, value, range)
        }

        if not .accept(.SymComma) or .kind == .SymRightBracket
        {
            discard .expectClosing(.SymRightBracket, open)
            return .add(.IndexExpr, first, value, low)
        }

        let mark = .scratch.count
        .pushNode(low)
        for
        {
            let index = .parseExpression()
            if index == 0
            {
                .scratch.resize(mark)
                return 0
            }

            .pushNode(index)
            if not .accept(.SymComma) or .kind == .SymRightBracket
            {
                break
            }
        }

        discard .expectClosing(.SymRightBracket, open)
        return .add(.IndexListExpr, first, value, .takeList(mark))
    }

    mtd parseInitializerList(what: NodeId)->NodeId
    {
        let token = .index
        return .add(.StructInitializerList, token, what, .parseList(.NamedArguments, .SymLeftCurly))
    }

    mtd parseParenthesized()->NodeId
    {
        let open  = .consume()
        let first = .parseExpression()
        if .kind == .SymComma
        {
            let mark = .scratch.count
            .pushNode(first)
            while .accept(.SymComma) and .kind != .SymRightParen and not .atEnd()
            {
                .pushNode(.parseExpression())
            }

            discard .expectClosing(.SymRightParen, open)
            return .add(.StructLiteral, open, .takeList(mark))
        }

        if first == 0
        {
            discard .skipTo(true, .SymRightParen)
        }

        .skipMisplacedBinding()
        discard .expectClosing(.SymRightParen, open)
        return .add(.ParenExpr, open, first)
    }

    // `as name` binds only right after the type test of an `if`, a `while` or a `case`: anywhere else the name
    // would outlive the test.
    mtd skipMisplacedBinding()
    {
        if .kind == .KwdAs
        {
            .error(.ParserErrTypePatternBindingPosition, .index)
            discard .consume()
            discard .accept(.Identifier)
        }
    }

    mtd parseStructLiteral()->NodeId
    {
        let token = .index
        let list  = .parseList(.NamedArguments, .SymLeftCurly)

        // A bare name stands for a field and a value of that name.
        let mark = .scratch.count
        var bare = false
        for item in .tree.list(list)
        {
            .scratch.add(item)
            bare = bare or .tree.nodes[item].kind == .Identifier
        }

        if not bare
        {
            .scratch.resize(mark)
            return .add(.StructLiteral, token, list)
        }

        for i in mark until .scratch.count
        {
            let item = .scratch[i]
            if .tree.nodes[item].kind == .Identifier
            {
                .scratch[i] = .add(.NamedArgument, .tree.nodes[item].token, item, 0, NodeFlag.ArgumentShorthand)
            }
        }

        return .add(.StructLiteral, token, .takeList(mark))
    }

    mtd parseNamedArgument()->NodeId
    {
        if .kind == .Identifier and .nextIs(.SymColon) and not .touchesAfter(.index + 1, .SymColon)
        {
            let name = .consume()
            discard .consume()
            return .add(.NamedArgument, name, .parseExpression())
        }

        return .parseExpression()
    }

    mtd parseAutoMember()->NodeId
    {
        let token = .consume()
        let flags = (.context & .CallArgument) != .Zero ? NodeFlag.MemberArgument : 0_u8
        return .add(.AutoMemberAccessExpr, token, .parseName(), 0, flags)
    }

    mtd parseLiteral()->NodeId
    {
        var kind: AstKind
        switch .kind
        {
        case .NumberInteger:      kind = .IntegerLiteral
        case .NumberBin:          kind = .BinaryLiteral
        case .NumberHex:          kind = .HexaLiteral
        case .NumberFloat:        kind = .FloatLiteral
        case .StringLine, .StringMultiLine: kind = .StringLiteral
        case .Character:          kind = .CharacterLiteral
        case .KwdTrue, .KwdFalse: kind = .BoolLiteral
        case .KwdNull:            kind = .NullLiteral
        default:                  kind = .CompilerLiteral
        }

        return .add(kind, .consume())
    }

    mtd parseSuffixedLiteral()->NodeId
    {
        let literal = .parseLiteral()
        if .kind != .SymLiteralSuffixStart
        {
            return literal
        }

        let marker = .consume()
        var suffix: NodeId
        switch .kind
        {
        case .Identifier:
            suffix = .parseName()

        case .TypeF32, .TypeF64, .TypeS8, .TypeS16, .TypeS32, .TypeS64,
             .TypeU8, .TypeU16, .TypeU32, .TypeU64, .TypeRune, .TypeBool:
            suffix = .parseType()

        case .TypeAny, .TypeCString, .TypeString, .TypeTypeInfo, .TypeVoid:
            .error(.ParserErrInvalidLiteralSuffix, .index)
            discard .consume()

        default:
            .error(.ParserErrEmptyLiteralSuffix, marker)
        }

        return .add(.SuffixLiteral, marker, literal, suffix)
    }

    // The lexer already applied `#raw`, so it leaves no node.
    mtd parseRawString()->NodeId
    {
        discard .consume()
        if .kind != .StringLine and .kind != .StringMultiLine
        {
            .error(.ParserErrRawNeedsString, .index)
            return .parsePrimary()
        }

        return .parseLiteral()
    }

    mtd parseCast()->NodeId
    {
        let token     = .consume()
        let modifiers = .parseModifiers()
        if .kind != .SymLeftParen
        {
            // A name was meant: read it as one, so that what follows still parses.
            .error(.ParserErrKeywordCastAsName, token)
            return .add(.Identifier, token)
        }

        let open = .consume()
        var first = .index
        while .kindAt(first) == .SymLeftParen
        {
            first += 1
        }

        let firstKind = .kindAt(first)
        let dynamic   = firstKind == .Identifier
        let type      = dynamic or .canStartCastType(firstKind)
        var target: NodeId
        if dynamic
        {
            target = .parseDynamicType()
        }
        else if type
        {
            target = .parseType()
        }
        else if .kind != .SymRightParen
        {
            // Recover the operand of the retired one-argument form.
            target = .parseExpression()
        }

        if not .accept(.SymComma)
        {
            .error(.ParserErrCastRequiresTarget, token)
            discard .skipTo(true, .SymRightParen, .SymRightCurly, .SymRightBracket)
            discard .accept(.SymRightParen)
            return target
        }

        if not type
        {
            .error(.ParserErrInvalidType, first)
        }

        let value = .parseExpression()
        discard .accept(.SymComma)
        discard .expectClosing(.SymRightParen, open)
        return .add(.CastExpr, token, target, value, NodeFlag.CastExplicit, modifiers)
    }

    mtd const canStartCastType(kind: TokenKind)->bool
    {
        if kind.isType()
        {
            return true
        }

        switch kind
        {
        case .KwdMaybe, .KwdConst, .KwdStruct, .KwdUnion, .KwdFunc, .KwdMtd,
             .SymAsterisk, .SymLeftBracket, .SymLeftCurly, .SymDotDotDot,
             .ModifierMove, .ModifierFwd, .ModifierSimd, .CompilerDeclType,
             .CompilerReturnType, .CompilerCode:
            return true

        default:
            return false
        }
    }

    mtd parseModifiers()->u16
    {
        if not .kind.isModifier()
        {
            return 0
        }

        let first  = .index
        var result = 0_u16
        for
        {
            var bit = 0_u16
            switch .kind
            {
            case .ModifierBit:
                bit = NodeModifier.Bit

            case .ModifierUnConst:
                bit = NodeModifier.UnConst

            case .ModifierFail:
                bit = NodeModifier.Fail

            case .ModifierNoFail:
                bit = NodeModifier.NoFail

            case .ModifierPromote:
                bit = NodeModifier.Promote

            case .ModifierWrap:
                bit = NodeModifier.Wrap

            case .ModifierNoDrop:
                bit = NodeModifier.NoDrop

            case .ModifierComplete:
                bit = NodeModifier.Complete

            case .ModifierMove:
                bit = NodeModifier.Move

            case .ModifierRelocate:
                bit = NodeModifier.Relocate

            case .ModifierFwd:
                if not .forwardActive
                {
                    .error(.ParserErrFwdOutside, .index)
                }

                if not .forwardActive or not .forwardIsMove
                {
                    discard .consume()
                    continue
                }

                bit = NodeModifier.Move

            default:
                break
            }

            if bit == 0
            {
                break
            }

            if (result & bit) != 0
            {
                // Point at the nearest previous one.
                var previous = .index - 1
                while previous > first and .kindAt(previous) != .kind
                {
                    previous -= 1
                }

                .errorRepeated(.ParserErrDuplicatedModifier, .index, previous)
            }

            result |= bit
            discard .consume()
        }

        return result
    }

    // Reads what follows `=`, whose modifiers need a node of their own.
    mtd parseInitializer(assign: TokenId)->NodeId
    {
        let modifiers = .parseModifiers()
        let value     = .parseExpression()
        return modifiers == 0 ? value : .add(.InitializerExpr, assign, value, 0, 0, modifiers)
    }

    ////////////////////////////////////////////////////////////////////////////////////////////////
    // Error management

    mtd parseErrorExpression()->NodeId
    {
        let isCatch = .kind == .KwdCatch
        let token   = .consume()
        let value   = .parsePrefix()
        var capture, handler: NodeId
        var name    = NoToken
        if isCatch
        {
            .parseCatchBinding(ref name, ref capture)
            if .kind == .KwdElse
            {
                .error(.ParserErrCatchElse, .index)
                discard .consume()
                handler = .kind == .SymLeftCurly ? .parseCodeBlock() : .parseExpression()
            }
            else if .kind == .KwdOrElse
            {
                handler = .parseFallback(.consume())
            }
            else if .kind == .SymLeftCurly and not .sameDepth(ref .headerDepth) and not .sameDepth(ref .withDepth)
            {
                handler = .parseCodeBlock()
            }
        }

        return .tree.addWide(.ErrorManagementExpr, token, 0, 0, value, capture, handler, name)
    }

    mtd parseErrorStatement()->NodeId
    {
        let isCatch = .kind == .KwdCatch
        let token   = .consume()
        var body, capture, handler: NodeId
        var name    = NoToken
        if .kind == .SymLeftCurly
        {
            body = .parseCodeBlock()
        }
        else if .kind == .KwdParallel
        {
            body = .parseParallelFor(true)
        }
        else
        {
            body = .parseExpression()
        }

        if isCatch
        {
            .parseCatchBinding(ref name, ref capture)
            if .kind == .KwdElse
            {
                .error(.ParserErrCatchElse, .index)
                discard .consume()
                handler = .parseControlBlock()
            }
            else if .kind == .SymLeftCurly
            {
                handler = .parseControlBlock()
            }
        }

        return .tree.addWide(.ErrorManagementStmt, token, 0, 0, body, capture, handler, name)
    }

    // Reads `as name`, which names the error in the handler, and `into owner`, which keeps it.
    mtd parseCatchBinding(name: *TokenId, capture: *NodeId)
    {
        if .accept(.KwdAs)
        {
            let next = .index < .last and (.items[.index + 1].flags & .EolBefore) == .Zero ? .next() : .EndOfFile
            if .kind == .Identifier and
               next != .SymDot and
               next != .SymQuestionDot and
               next != .SymLeftBracket and
               next != .SymLeftParen
            {
                deref name = .consume()
            }
            else
            {
                .error(.ParserErrCatchAsOwner, .index)
                deref capture = .parsePrefix()
            }
        }

        // `into` is a word here only.
        if deref capture == 0 and
           .kind == .Identifier and
           not .startsLine() and
           .textOf(.index) == "into"
        {
            discard .consume()
            deref capture = .parsePrefix()
        }
    }

    // `Swag.err` was how a handler read its error.
    mtd const isRemovedErrorRead(left: NodeId)->bool
    {
        if .tree.nodes[left].kind != .Identifier or not .nextIs(.Identifier)
        {
            return false
        }

        return .textOf(.index + 1) == "err" and
               .textOf(.tree.nodes[left].token) == "Swag" and
               (.index + 2 > .last or .kindAt(.index + 2) != .SymLeftParen)
    }

    ////////////////////////////////////////////////////////////////////////////////////////////////
    // Names

    mtd parseName()->NodeId
    {
        let token = .kind == .Identifier or .kind == .KwdMe or .kind.isCompilerUniq() ? .consume() : .expectToken(.Identifier, .ParserErrExpectedTokenFam)
        if token == NoToken
        {
            return 0
        }

        var flags = 0_u8
        if (.context & (.Defined | .Capture)) != .Zero
        {
            flags = (.context & .Defined) != .Zero ? NodeFlag.NameInDefined : 0_u8
            flags |= (.context & .Capture) != .Zero ? NodeFlag.NameInCapture : 0_u8
        }

        return .add(.Identifier, token, 0, 0, flags)
    }

    // Reads `name` or `name!{arguments}`.
    mtd parseGenericName(allowAngles = false)->NodeId
    {
        let name = .parseName()
        if name != 0
        {
            if .atGenericList()
            {
                return .parseGenericSuffix(name)
            }

            if allowAngles and .kind == .SymLess and not .startsLine()
            {
                let close = .flatAngleListEnd()
                if close != NoToken
                {
                    return .parseForeignGeneric(name, close)
                }
            }
        }

        return name
    }

    // Only simple type names are unambiguous in angle brackets. Leave other '<' tokens to the
    // normal grammar, which also handles comparisons.
    mtd const flatAngleListEnd()->TokenId
    {
        var next = .index + 1
        while next < .last
        {
            let item = .items[next]
            if (item.flags & .EolBefore) != .Zero or (item.kind != .Identifier and not item.kind.isType())
            {
                break
            }

            next += 1
            if .kindAt(next) == .SymGreater
            {
                return next
            }

            if .kindAt(next) != .SymComma
            {
                break
            }

            next += 1
        }

        return NoToken
    }

    mtd parseForeignGeneric(what: NodeId, close: TokenId)->NodeId
    {
        let open = .consume()
        .error(.ParserErrAngleGeneric, open)
        if not .silenced
        {
            let start = .items[open].start
            let end   = .items[close].start
            let replacement = Format.toString("!{%}", .source.slice(start + 1, end - start - 1))
            .diagnostics.edit(end - start + 1, replacement)
        }

        let mark = .scratch.count
        while .index < close
        {
            .pushNode(.parseWrittenType())
            if not .accept(.SymComma)
            {
                break
            }
        }

        discard .consume()
        .markCallee(what)
        return .add(.GenericArgListExpr, open, what, .takeList(mark))
    }

    mtd const atGenericList()->bool => .kind == .SymBang and not .spaced() and .nextIs(.SymLeftCurly)

    mtd parseGenericSuffix(what: NodeId)->NodeId
    {
        let token = .consume()
        .markCallee(what)
        return .add(.GenericArgListExpr, token, what, .parseList(.GenericArguments, .SymLeftCurly))
    }

    mtd parseGenericArgument()->NodeId
    {
        return .kind == .SymLeftCurly or .kind == .KwdFunc or .kind == .KwdMtd ? .parseType() : .parseExpression()
    }

    // Reads `A.B!{C}.D`.
    mtd parseQualifiedName()->NodeId
    {
        let outer = .startChain()
        defer .endChain(outer)
        var left = .parseGenericName(true)
        while left != 0 and not .startsLine() and
              (.kind == .SymDot or (.kind == .SymColon and .touchesAfter(.index, .SymColon)))
        {
            .addLink()
            let token = .kind == .SymDot ? .consume() : .takeForeignScope()
            let right = .parseGenericName(true)
            if right == 0
            {
                return 0
            }

            left = .add(.MemberAccessExpr, token, left, right)
        }

        return left
    }

    mtd markCallee(node: NodeId)
    {
        let callee = ref .tree.nodes[node]
        if callee.kind == .Identifier
        {
            callee.flags |= NodeFlag.NameCallee
        }
        else if callee.kind == .MemberAccessExpr or callee.kind == .AutoMemberAccessExpr
        {
            callee.flags |= NodeFlag.MemberCallee
        }
    }

    ////////////////////////////////////////////////////////////////////////////////////////////////
    // Calls

    mtd parseCall(callee: NodeId)->NodeId
    {
        .markCallee(callee)
        let token   = .index
        let context = .context
        .context |= .CallArgument
        let list = .parseList(.NamedArguments, .SymLeftParen)
        .context = context

        let intrinsic = .intrinsicOf(callee)
        if intrinsic != .None
        {
            return .addIntrinsicCall(intrinsic, .tree.slot(callee, 1), token, list)
        }

        return .add(.CallExpr, token, callee, list, .callFlags())
    }

    mtd const callFlags()->u8 => (.context & .Attribute) != .Zero ? NodeFlag.CallAttribute : 0_u8

    // Returns the intrinsic that `callee` spells `Swag.name`.
    mtd const intrinsicOf(callee: NodeId)->IntrinsicKind
    {
        let node = ref .tree.nodes[callee]
        if node.kind != .MemberAccessExpr
        {
            return .None
        }

        let left  = ref .tree.nodes[.tree.slot(callee, 0)]
        let right = ref .tree.nodes[.tree.slot(callee, 1)]
        if left.kind != .Identifier or right.kind != .Identifier or .textOf(left.token) != "Swag"
        {
            return .None
        }

        return IntrinsicKind.fromName(.textOf(right.token))
    }

    mtd addIntrinsicCall(intrinsic: IntrinsicKind, nameNode: NodeId, callToken: TokenId, list: u32)->NodeId
    {
        let name   = .tree.nodes[nameNode].token
        let count  = cast(u32, .tree.list(list).count)
        let needed = intrinsic.requiredCount(count)
        if count < needed
        {
            .errorCount(.ParserErrTooFewArguments, name, callToken, 0, needed, count, intrinsic == .Print)
        }
        else if count > needed
        {
            .errorCount(.ParserErrTooManyArguments, name, callToken, .tree.list(list)[needed], needed, count)
        }

        var first, second: NodeId
        if count > 0
        {
            first = .tree.list(list)[0]
        }

        if count > 1
        {
            second = .tree.list(list)[1]
        }

        switch intrinsic
        {
        case .KindOf, .MakeAny, .MakeSlice, .MakeString, .MakeInterface, .TableOf, .ShaderOf, .ShaderLink:
            return .add(.IntrinsicCall, name, cast(u32, intrinsic), list)

        case .Init:
            let arguments = .kind == .SymLeftParen ? .parseList(.Arguments, .SymLeftParen) : 0_u32
            return .tree.addWide(.IntrinsicInit, name, 0, 0, first, second, arguments)

        case .Drop:
            return .add(.IntrinsicDrop, name, first, second)

        case .PostCopy:
            return .add(.IntrinsicPostCopy, name, first, second)

        case .PostMove:
            return .add(.IntrinsicPostMove, name, first, second)

        default:
            .markCallee(nameNode)
            return .tree.addWide(.IntrinsicCallExpr, name, .callFlags(), 0, cast(u32, intrinsic), nameNode, list)
        }
    }

    ////////////////////////////////////////////////////////////////////////////////////////////////
    // Functions as values

    // Reads one capture: `name`, `ref name`, `const name`, `var name`, `#move name`, `name = value` or `reduce name with +`.
    mtd parseCapture()->NodeId
    {
        let token = .index
        if .nextIs(.Identifier) and .textOf(token) == "reduce" and .kind == .Identifier
        {
            discard .consume()
            let around = .context
            .context |= .Capture
            let reduced = .parseQualifiedName()
            .context = around
            discard .expectToken(.KwdWith, .ParserErrExpectedTokenBefore)
            return .add(.ClosureArgument, token, .consume(), reduced, NodeFlag.CaptureReduce | NodeFlag.CaptureAddress)
        }

        var flags = 0_u8
        if .accept(.KwdVar)
        {
            flags |= NodeFlag.CaptureVar
        }

        if .accept(.KwdRef)
        {
            flags |= NodeFlag.CaptureAddress
        }
        else if flags == 0 and .accept(.KwdConst)
        {
            flags |= NodeFlag.CaptureConst
        }
        else if flags == 0 and .accept(.ModifierMove)
        {
            flags = NodeFlag.CaptureMove
        }

        let context = .context
        .context |= .Capture
        var renamed = NoToken
        var value: NodeId
        if .kind == .Identifier and .nextIs(.SymEqual)
        {
            // A `|` at this depth closes the list. An operator needs a nested expression.
            renamed = .consume()
            discard .consume()
            let stop = .captureStop
            .captureStop = .depth
            value        = .parseExpression()
            .captureStop = stop
        }
        else
        {
            value = .parseQualifiedName()
        }

        .context = context
        return .add(.ClosureArgument, token, renamed, value, flags)
    }

    // Returns the token that closes the `open` at `first`, or the last token.
    mtd const findClosing(first: TokenId, open, close: TokenKind)->TokenId
    {
        var nested = 0_u32
        for i in first until .last
        {
            let kind = .kindAt(i)
            if kind == open
            {
                nested += 1
            }
            else if kind == close
            {
                nested -= 1
                if nested == 0
                {
                    return i
                }
            }
        }

        return .last
    }

    mtd parseLambdaParam(inType: bool)->NodeId
    {
        let start  = .index
        var token  = start
        var flags  = 0_u8
        var type: NodeId
        let isName = .kind == .Identifier or .kind == .KwdUnnamed
        if .kind == .CompilerType
        {
            type = .parseCompilerType()
        }
        else if isName and .nextIs(.SymColon)
        {
            token = .consume()
            flags = NodeFlag.LambdaParamNamed
            discard .consume()
            type = .parseType()
        }
        else if isName and (not inType or .nextIs(.SymEqual))
        {
            token = .consume()
            flags = NodeFlag.LambdaParamNamed
        }
        else if inType or .kind != .SymEqual
        {
            type = .parseType()
        }

        let assign = .acceptToken(.SymEqual)
        let value  = assign != NoToken ? .parseInitializer(assign) : 0_u32
        return .add(.LambdaParam, token, type, value, flags)
    }

    mtd parseLambda()->NodeId
    {
        let isMethod = .kind == .KwdMtd
        let token    = .consume()
        var flags    = isMethod ? NodeFlag.FuncMethod : 0_u8
        var captures = 0_u32
        if .kind == .SymPipe
        {
            flags    |= NodeFlag.FuncClosure
            captures = .parseList(.Captures, .SymPipe)
        }
        else if .accept(.SymPipePipe)
        {
            flags |= NodeFlag.FuncClosure
        }
        else if isMethod
        {
            .error(.ParserErrMtdMissingCapture, token)
            flags |= NodeFlag.FuncClosure
        }

        let params     = .parseList(.LambdaParams, .SymLeftParen)
        let returnType = .accept(.SymMinusGreater) ? .parseCallableResult() : 0_u32
        if .accept(.KwdFail)
        {
            flags |= NodeFlag.FuncFallible
        }

        var body: NodeId
        if .kind == .SymLeftCurly
        {
            body = .parseCodeBlock()
        }
        else
        {
            discard .expectToken(.SymEqualGreater, .ParserErrExpectedTokenBefore)
            body = .parseExpression()
        }

        if (flags & NodeFlag.FuncClosure) != 0
        {
            return .tree.addWide(.ClosureExpr, token, flags, 0, captures, params, returnType, body)
        }

        return .tree.addWide(.FunctionExpr, token, flags, 0, params, returnType, body)
    }

    ////////////////////////////////////////////////////////////////////////////////////////////////
    // Types

    // The result type shares the signature's delimiters until it opens its own.
    mtd parseCallableResult()->NodeId
    {
        let previous = .resultDepth
        .resultDepth = .depth
        defer .resultDepth = previous
        return .parseWrittenType()
    }

    // A type in a declaration cannot take an initializer glued after it.
    mtd parseWrittenType()->NodeId
    {
        let saved = .context
        .context |= .WrittenType
        defer .context = saved
        return .parseType()
    }

    mtd parseType()->NodeId
    {
        switch .kind
        {
        case .CompilerReturnType:
            let node = .add(.CurrentReturnType, .consume())
            return .atGluedInitializer() ? .parseInitializerList(node) : node

        case .CompilerCode:
            let token  = .consume()
            let params = .kind == .SymLeftParen ? .parseCodeParams() : 0_u32
            let result = .accept(.SymMinusGreater) ? .parseType() : 0_u32
            return .add(.CodeType, token, params, result)

        case .SymDotDotDot:
            return .add(.VariadicType, .consume())

        default:
            let type = .parseSubType(true)
            return .kind == .SymDotDotDot ? .add(.TypedVariadicType, .consume(), type) : type
        }
    }

    // Returns whether a `{` glued to a type initializes a value of that type.
    mtd const atGluedInitializer()->bool
    {
        return .kind == .SymLeftCurly and (.context & .WrittenType) == .Zero and
               not .blankBefore() and not .sameDepth(ref .headerDepth)
    }

    mtd acceptConst()->TokenId
    {
        let result = .acceptToken(.KwdConst)
        while .kind == .KwdConst
        {
            .error(.ParserErrDuplicateTypeQualifier, .index)
            discard .consume()
        }

        return result
    }

    mtd const atTypeConstructor()->bool => .kind == .SymAsterisk or .kind == .SymLeftBracket or .kind == .ModifierMove

    mtd wrapConst(type: NodeId, token: TokenId)->NodeId
    {
        return token == NoToken ? type : .add(.QualifiedType, token, type, 0, NodeFlag.TypeConst)
    }

    // Reads a type and its qualifiers. `suffix` says whether the retired `T?` may end it.
    mtd parseSubType(suffix: bool)->NodeId
    {
        if not .enter()
        {
            return 0
        }

        defer .nesting -= 1
        let start = .index
        if .kind == .KwdMaybe
        {
            let token = .consume()
            while .kind == .KwdMaybe
            {
                .error(.ParserErrDuplicateTypeQualifier, .index)
                discard .consume()
            }

            let type = .parseSubType(false)
            return type == 0 ? 0 : .add(.QualifiedType, token, type, 0, NodeFlag.TypeMaybe)
        }

        let constToken  = .acceptConst()
        let constBefore = constToken != NoToken and .atTypeConstructor()
        var type        = .parseUnqualifiedType()
        if type == 0
        {
            return 0
        }

        if constBefore
        {
            .errorConstBeforeConstructor(constToken)
        }

        type = .wrapConst(type, constToken)
        if suffix and .kind == .SymQuestion and not .blankBefore()
        {
            type = .parseNullableSuffix(start, type)
            while .kind == .SymQuestion and not .blankBefore()
            {
                .error(.ParserErrDuplicateTypeQualifier, .index)
                discard .consume()
            }
        }

        return type
    }

    // Reads the type a constructor applies to. A `const` there qualifies the operand, which the tree
    // states above the constructor.
    mtd parseOperand(constToken: *TokenId)->NodeId
    {
        deref constToken = .acceptConst()
        let constBefore = deref constToken != NoToken and .atTypeConstructor()
        let first       = .index
        var type        = .parseSubType(false)
        if type == 0
        {
            return 0
        }

        let end = .index - 1
        if constBefore
        {
            .errorConstBeforeConstructor(deref constToken)
            type = .wrapConst(type, deref constToken)
            deref constToken = NoToken
        }

        .operandFirst = first
        .operandLast  = end
        return type
    }

    mtd parsePointee(kind: AstKind, token: TokenId, dimensions = 0_u32)->NodeId
    {
        var constToken: TokenId
        let type = .parseOperand(ref constToken)
        if type == 0
        {
            return 0
        }

        let node = kind == .ArrayType ? .add(kind, token, dimensions, type) : .add(kind, token, type)
        return .wrapConst(node, constToken)
    }

    mtd parseUnqualifiedType()->NodeId
    {
        if .kind.isType()
        {
            let kind = .kind
            return .add(.BuiltinType, .consume(), cast(u32, kind))
        }

        switch .kind
        {
        case .Identifier:
            let token = .index
            let name  = .parseQualifiedName()
            return .atGluedInitializer() ? .parseInitializerList(name) : .add(.NamedType, token, name)

        case .SymAsterisk:
            return .parsePointee(.ValuePointerType, .consume())

        case .ModifierMove:
            return .parsePointee(.MoveRefType, .consume())

        case .SymLeftBracket:
            return .parseBracketType()

        case .ModifierFwd:
            return .parseForwardType()

        case .ModifierSimd:
            let token = .consume()
            if .kind != .SymLeftBracket
            {
                .error(.ParserErrSimdExpectedArray, .index)
                return .parseSubType(true)
            }

            let array = .parseSubType(false)
            return array == 0 ? 0 : .add(.SimdType, token, array)

        case .KwdStruct:
            let token = .consume()
            return .add(.AnonymousStructDecl, token, .parseAnonymousBody())

        case .KwdUnion:
            let token = .consume()
            let tag   = .parseUnionTag()
            return .add(.AnonymousUnionDecl, token, tag, .parseAnonymousBody())

        case .SymLeftCurly:
            let token = .index
            .error(.ParserErrAnonymousStructNeedsKeyword, token)
            return .add(.AnonymousStructDecl, token, .parseAnonymousBody())

        case .KwdFunc, .KwdMtd:
            return .parseLambdaType()

        case .CompilerDeclType:
            return .parseCompilerCallOne()

        case .SymLeftParen:
            return .parseTupleType()

        default:
            .error(.ParserErrInvalidType, .index)
            return 0
        }
    }

    // Reads `#fwd T`: the parameter copies its argument in one form of the function and moves it in
    // the other one.
    mtd parseForwardType()->NodeId
    {
        let token   = .consume()
        let inParam = (.context & .FunctionParam) != .Zero
        if inParam
        {
            .forwardSeen = true
        }
        else
        {
            .error(.ParserErrFwdParamOnly, token)
        }

        let type = .parseSubType(false)
        return type != 0 and inParam and .forwardMove ? .add(.MoveRefType, token, type) : type
    }

    mtd parseBracketType()->NodeId
    {
        let open  = .consume()
        let first = .index
        var kind  = AstKind.Invalid
        switch .kind
        {
        case .SymAsterisk:
            kind = .BlockPointerType

        case .SymDotDot:
            kind = .SliceType

        case .SymQuestion:
            kind = .ArrayType

        case .SymRightBracket:
            .error(.ParserErrExpectedArrayDim, .consume())
            .note(.ParserHelpEmptyArrayDim, first)
            return 0

        default:
            break
        }

        if kind != .Invalid
        {
            discard .consume()
            return .expectClosing(.SymRightBracket, open) ? .parsePointee(kind, first) : 0
        }

        let mark = .scratch.count
        for
        {
            let dimension = .parseExpression()
            if dimension == 0
            {
                .scratch.resize(mark)
                return 0
            }

            .pushNode(dimension)
            if not .accept(.SymComma) or .kind == .SymRightBracket
            {
                break
            }
        }

        let dimensions = .takeList(mark)
        return .expectClosing(.SymRightBracket, open) ? .parsePointee(.ArrayType, first, dimensions) : 0
    }

    mtd parseTupleType()->NodeId
    {
        let open  = .consume()
        let inner = .parenTypeInner
        .parenTypeInner = .index
        let first = .parseType()
        .parenTypeInner = inner
        if .kind != .SymComma
        {
            return .expectClosing(.SymRightParen, open) ? first : 0
        }

        let mark = .scratch.count
        .pushNode(first)
        while .accept(.SymComma) and .kind != .SymRightParen and not .atEnd()
        {
            .pushNode(.parseType())
        }

        discard .expectClosing(.SymRightParen, open)
        return .add(.TupleType, open, .takeList(mark))
    }

    mtd parseLambdaType()->NodeId
    {
        let needsParentheses = .sameDepth(ref .resultDepth)
        let isMethod         = .kind == .KwdMtd
        let token            = .consume()
        var flags            = isMethod ? NodeFlag.FuncMethod : 0_u8
        if .accept(.SymPipePipe)
        {
            flags |= NodeFlag.FuncClosure
        }
        else if isMethod
        {
            .error(.ParserErrMtdMissingCapture, token)
            flags |= NodeFlag.FuncClosure
        }

        let params     = .parseList(.LambdaTypeParams, .SymLeftParen)
        let returnType = .accept(.SymMinusGreater) ? .parseCallableResult() : 0_u32
        if .accept(.KwdFail)
        {
            flags |= NodeFlag.FuncFallible
        }

        if needsParentheses
        {
            let last  = .index - 1
            let start = .items[token].start
            let end   = .items[last].start + .tokens.lengthOf(last)
            .errorAt(.ParserErrReturnFunctionNeedsParentheses, token, start, end - start, {})
        }

        return .add(.LambdaType, token, params, returnType, flags)
    }

    mtd parseCodeParams()->u32
    {
        let open = .consume()
        let mark = .scratch.count
        while not .atEnd() and .kind != .SymRightParen
        {
            let flags = .accept(.KwdVar) ? NodeFlag.CodeParamVar : 0_u8
            let name  = .expectToken(.Identifier, .ParserErrExpectedTokenBefore)
            if name == NoToken
            {
                break
            }

            let type = .accept(.SymColon) ? .parseType() : 0_u32
            .pushNode(.add(.CodeParam, name, name, type, flags))
            if .kind != .SymRightParen and .expectToken(.SymComma, .ParserErrExpectedTokenBefore) == NoToken
            {
                break
            }
        }

        discard .expectClosing(.SymRightParen, open)
        return .takeList(mark)
    }

    // Reads a type given as an expression that can yield one at run time.
    mtd parseDynamicType()->NodeId
    {
        let start = .index
        return .parseNullableSuffix(start, .parsePostfix())
    }

    // Recovers the retired `T?` in a type position and suggests the `maybe` prefix.
    mtd parseNullableSuffix(start: TokenId, type: NodeId)->NodeId
    {
        if .kind != .SymQuestion or .blankBefore()
        {
            return type
        }

        let question = .consume()
        let result   = .add(.QualifiedType, question, type, 0, NodeFlag.TypeMaybe)
        .error(.ParserErrNullableSuffix, question)
        .note(.ParserNoteMaybeGoesHere, start)

        // Parentheses that only wrapped the nullable type go away with the suffix.
        if .parenTypeInner == start and .kind == .SymRightParen
        {
            .note(.ParserNoteMaybeParens, start - 1)
            .note(.ParserNoteMaybeParens, .index)
        }

        if .kindAt(start) == .SymLeftParen
        {
            let close = .findClosing(start, .SymLeftParen, .SymRightParen)
            if close + 1 == question and not .isTuple(start, close)
            {
                .note(.ParserNoteMaybeParens, start)
                .note(.ParserNoteMaybeParens, close)
            }
        }

        return result
    }

    mtd const isTuple(open, close: TokenId)->bool
    {
        var nested = 0_u32
        for i in open until close
        {
            switch .kindAt(i)
            {
            case .SymLeftParen, .SymLeftBracket, .SymLeftCurly:
                nested += 1

            case .SymRightParen, .SymRightBracket, .SymRightCurly:
                nested -= 1

            case .SymComma:
                if nested == 1
                {
                    return true
                }

            default:
                break
            }
        }

        return false
    }

    // Reports the retired `const *T`, with the exact edit.
    mtd errorConstBeforeConstructor(token: TokenId)
    {
        .error(.ParserErrConstBeforeConstructor, token)
        .note(.ParserNoteConstMovesHere, .operandFirst)
        .note(.ParserNoteConstOperandEndsHere, .operandLast)
    }

    ////////////////////////////////////////////////////////////////////////////////////////////////
    // Declarations

    mtd parseFile()->NodeId
    {
        let token = .index
        let mark  = .scratch.count
        while .kind == .CompilerGlobal
        {
            let directive = .parseGlobal()
            let mode      = .tree.slot(directive, cast(u32, Slot.CompilerGlobal.Mode))
            if mode == cast(u32, GlobalMode.Public) or mode == cast(u32, GlobalMode.Export)
            {
                .isPublicFile = true
            }

            .pushNode(directive)
        }

        let globals = .takeList(mark)
        while .kind == .KwdUsing
        {
            .pushNode(.parseUsing())
        }

        let usings = .takeList(mark)
        let body   = .parseListUntil(.TopLevel, .Invalid)
        return .tree.addWide(.File, token, 0, 0, globals, usings, body)
    }

    mtd parseTopLevelStatement()->NodeId
    {
        switch .kind
        {
        case .CompilerAssert, .CompilerError, .CompilerWarning, .CompilerPrint:
            return .parseCompilerDiagnostic()

        case .CompilerStatic:
            return .parseStatic(.TopLevel)

        case .SymRightCurly:
            .error(.ParserErrUnexpectedToken, .index)
            return 0

        case .SymSemiColon:
            .reportStatementSemicolon()
            return 0

        case .CompilerFuncTest, .CompilerFuncMain, .CompilerFuncPreMain,
             .CompilerFuncInit, .CompilerFuncDrop, .CompilerRun:
            return .parseCompilerFunc()

        case .KwdPublic, .KwdPrivate, .KwdInternal:
            return .parseAccess()

        case .KwdLate, .KwdTls, .KwdGroupShared, .KwdGlobal:
            return .parseTopLevelStorage()

        case .KwdReadOnly:
            .error(.ParserErrReadonlyOutsideAggregate, .index)
            discard .consume()
            return .parseDeclaration()

        case .KwdUsing:
            return .parseUsing()

        case .CompilerLoad, .CompilerForeignLib:
            return .parseCompilerCallOne()

        case .CompilerImport:
            return .parseImport()

        case .CompilerGlobal:
            .error(.ParserErrMisplacedGlobal, .index)
            return .parseGlobal()

        case .Identifier:
            if .atForeignFunctionKeyword()
            {
                // `fn name(...)`, written by habit: the rest is the declaration it is meant to be.
                .error(.ParserErrForeignFunctionKeyword, .index)
                return .parseFunction(false)
            }

            let token  = .index
            let callee = .parseQualifiedName()
            return .add(.CallExpr, token, callee, .parseList(.NamedArguments, .SymLeftParen))

        case .EndOfFile:
            return 0

        default:
            return .parseDeclaration()
        }
    }

    mtd const atForeignFunctionKeyword()->bool
    {
        if not .nextIs(.Identifier)
        {
            return false
        }

        let word = .textOf(.index)
        return word == "fn" or word == "fun" or word == "function" or word == "def"
    }

    // Reads what an access word can apply to.
    mtd parseDeclaration()->NodeId
    {
        switch .kind
        {
        case .SymLeftCurly:
            return .parseBlockOf(.TopLevel)

        case .KwdImpl:
            return .parseImpl()

        case .KwdEnum:
            return .parseEnum()

        case .KwdUnion:
            return .parseAggregate(.UnionDecl)

        case .KwdStruct:
            return .parseAggregate(.StructDecl)

        case .KwdInterface:
            return .parseAggregate(.InterfaceDecl)

        case .KwdNamespace:
            return .parseNamespace()

        case .SymAttrStart:
            return .parseAttributed(.TopLevel)

        case .KwdFunc, .KwdMtd:
            return .parseFunction(false)

        case .KwdAttr:
            return .parseAttributeDecl()

        case .KwdAlias:
            return .parseAlias()

        case .KwdConst, .KwdVar:
            return .parseVar(false)

        case .KwdLate, .KwdTls, .KwdGroupShared, .KwdGlobal:
            return .parseTopLevelStorage()

        default:
            .error(.ParserErrUnexpectedToken, .index, {element: true})
            .skipLine()
            return 0
        }
    }

    // Gives up on the rest of a declaration.
    mtd skipLine()
    {
        discard .skipTo(true, .SymSemiColon, .SymRightCurly)
    }

    mtd parseAccess()->NodeId
    {
        let kind  = .kind
        let token = .consume()
        if .topLevelAccess != NoToken and .kindAt(.topLevelAccess) == kind
        {
            .errorRepeated(.ParserErrDuplicatedModifier, token, .topLevelAccess)
        }

        if .kind == .KwdPublic or .kind == .KwdInternal or .kind == .KwdPrivate
        {
            .errorRepeated(.kind == kind ? DiagnosticId.ParserErrDuplicatedModifier : DiagnosticId.ParserErrDuplicateModifier, .index, token)
            .skipLine()
            return 0
        }

        let saved = .topLevelAccess
        .topLevelAccess = token
        let what = .parseDeclaration()
        .topLevelAccess = saved
        return .add(.AccessModifier, token, what)
    }

    mtd parseTopLevelStorage()->NodeId
    {
        // The storage word belongs to the variable unless it opens a block of them.
        let next = .next()
        if next != .KwdPublic and
           next != .KwdPrivate and
           next != .KwdInternal and
           next != .SymLeftCurly
        {
            return .parseVar(false)
        }

        let first = .index
        let storage = .parseStorage()
        let saved   = .topLevelStorage
        let hasAccess = .kind == .KwdPublic or .kind == .KwdPrivate or .kind == .KwdInternal
        if hasAccess
        {
            .reportStorageBeforeAccess(first)
        }

        .topLevelStorage |= storage
        let result = hasAccess ? .parseAccess() : .parseDeclaration()
        .topLevelStorage = saved
        return result
    }

    // Moves the access word to the start, preserving any comments between the words.
    mtd reportStorageBeforeAccess(first: TokenId)
    {
        let access = .index
        .error(.ParserErrStorageBeforeAccess, access)
        if .silenced
        {
            return
        }

        let edits = ref .diagnostics.items.backPtr().edits
        edits.add({.items[first].start, 0, String.join(.textOf(access), " ")})
        edits.add(.removeTokenWithBlanks(access))
    }

    // Removes one token and its trailing horizontal blanks, leaving comments and line breaks.
    mtd const removeTokenWithBlanks(token: TokenId)->DiagnosticEdit
    {
        let start = .items[token].start
        var stop  = start + .tokens.lengthOf(token)
        let next  = .items[token + 1].start
        let text  = .source.text()
        while stop < next and (text[stop] == ' ' or text[stop] == '\t')
        {
            stop += 1
        }

        return {start, stop - start, {}}
    }

    mtd parseStorage()->u16
    {
        var result = 0_u16
        for
        {
            var bit = 0_u16
            switch .kind
            {
            case .KwdLate:        bit = NodeModifier.StoreLate
            case .KwdTls:         bit = NodeModifier.StoreTls
            case .KwdGroupShared: bit = NodeModifier.StoreGroup
            case .KwdGlobal:      bit = NodeModifier.StoreGlobal
            default:              break
            }

            if bit == 0
            {
                return result
            }

            if (result & bit) != 0
            {
                .error(.ParserErrDuplicateStorageModifier, .index)
            }

            result |= bit
            discard .consume()
        }
    }

    mtd parseUsing()->NodeId
    {
        let token = .consume()
        let mark  = .scratch.count
        for
        {
            let name = .parseQualifiedName()
            if name == 0
            {
                .scratch.resize(mark)
                .skipLine()
                return 0
            }

            .pushNode(name)
            if not .accept(.SymComma)
            {
                break
            }
        }

        let list = .takeList(mark)
        .expectEndStatement()
        return .add(.UsingDecl, token, list)
    }

    mtd parseAlias()->NodeId
    {
        let token = .consume()
        let name  = .expectToken(.Identifier, .ParserErrExpectedTokenFam)
        discard .expectToken(.SymEqual, .ParserErrExpectedTokenFam)
        if .kind == .Identifier
        {
            return .add(.AliasDecl, token, name, .parseQualifiedName())
        }

        switch .kind
        {
        case .CompilerDeclType, .SymLeftBracket, .SymLeftCurly, .SymLeftParen,
             .KwdStruct, .KwdFunc, .KwdMtd, .KwdConst, .ModifierSimd, .SymAsterisk, .KwdMaybe:
            break

        default:
            if not .kind.isType()
            {
                .error(.ParserErrExpectedTypeOrSymbol, .index)
                .skipLine()
                return 0
            }
        }

        return .add(.AliasDecl, token, name, .parseType())
    }

    // Reads `A.B` as the tokens of its names.
    mtd parseDottedName()->u32
    {
        let mark = .scratch.count
        for
        {
            let name = .expectToken(.Identifier, .ParserErrExpectedTokenFam)
            if name == NoToken
            {
                discard .skipTo(false, .SymLeftCurly)
                break
            }

            .scratch.add(name)
            if not .accept(.SymDot)
            {
                break
            }
        }

        return .takeList(mark)
    }

    mtd parseNamespace()->NodeId
    {
        let token   = .consume()
        let name    = .parseDottedName()
        let context = .context
        .context |= .Namespace
        let body = .parseList(.TopLevel, .SymLeftCurly)
        .context = context
        return .add(.NamespaceDecl, token, name, body)
    }

    mtd parseImpl()->NodeId
    {
        let token = .consume()
        let name  = .parseQualifiedName()
        if name == 0
        {
            discard .skipTo(false, .SymLeftCurly, .KwdFor)
        }

        var target: NodeId
        if .accept(.KwdFor)
        {
            target = .parseQualifiedName()
            if name == 0
            {
                discard .skipTo(false, .SymLeftCurly)
            }
        }

        return .tree.addWide(.Impl, token, 0, 0, name, target, .parseList(.TopLevel, .SymLeftCurly))
    }

    ////////////////////////////////////////////////////////////////////////////////////////////////
    // Attributes

    mtd parseAttribute()->NodeId
    {
        let token   = .index
        let context = .context
        .context |= .Attribute
        let name = .parseQualifiedName()
        var call: NodeId
        if .kind == .SymLeftParen
        {
            call = .parseCall(name)
        }
        else
        {
            .markCallee(name)
            call = .add(.CallExpr, .index, name, 0, NodeFlag.CallAttribute)
        }

        .context = context
        return .add(.Attribute, token, call)
    }

    // Reads an attribute list and the element or the block it applies to.
    mtd parseAttributed(kind: ListKind)->NodeId
    {
        let token = .index
        let list  = .parseDeclarationAttributes()
        let block = .kind == .SymLeftCurly
        return .add(.AttributeList, token, list, block ? .parseBlockOf(kind) : .parseElement(kind))
    }

    mtd parseDeclarationAttributes()->u32
    {
        let open = .index
        let list = .parseList(.Attributes, .SymAttrStart)
        if .index <= open + 1 or .kindAt(.index - 1) != .SymRightBracket
        {
            return list
        }

        var next = .index
        for
        {
            let kind = .kindAt(next)
            if kind != .KwdPublic and kind != .KwdPrivate and kind != .KwdInternal and kind != .KwdReadOnly
            {
                break
            }

            next += 1
        }

        if .kindAt(next) == .SymAttrStart
        {
            .error(.ParserErrStackedAttributes, next)
            if not .silenced
            {
                let left   = .items[.index - 1].start
                let before = .kindAt(.index - 2)
                let comma  = before == .SymAttrStart or before == .SymComma ? "" : ","
                let indent = next == .index and .startsLine() ? "  " : ""
                let edits  = ref .diagnostics.items.backPtr().edits
                edits.add({left, 1, comma})
                edits.add({.items[next].start, 2, indent})
                if next != .index
                {
                    var access: String
                    for token in .index until next
                    {
                        access.append(.textOf(token))
                        access.append(" ")
                        edits.add(.removeTokenWithBlanks(token))
                    }

                    edits.add({.items[open].start, 0, access})
                }
            }
        }

        return list
    }

    mtd parseAttributeDecl()->NodeId
    {
        let token = .consume()
        let name  = .expectToken(.Identifier, .ParserErrExpectedTokenFamBefore)
        let seen  = .forwardSeen
        .forwardSeen = false
        let params = .parseFunctionParams()
        if .forwardSeen
        {
            .error(.ParserErrFwdParamOnly, name != NoToken ? name : token)
        }

        .forwardSeen = seen
        return .add(.AttrDecl, token, name, params)
    }

    ////////////////////////////////////////////////////////////////////////////////////////////////
    // Functions

    mtd parseFunction(inInterface: bool)->NodeId
    {
        let keyword = .index
        var flags   = .kind == .KwdMtd ? NodeFlag.FuncMethod : 0_u8
        discard .consume()
        if inInterface and flags == 0
        {
            .error(.ParserErrInterfaceMethodMustUseMtd, keyword)
            flags = NodeFlag.FuncMethod
        }

        // The node stands at the first token after the keyword.
        let token     = .index
        var legacy    = NoToken
        var generics  = .parseLegacyGenerics(ref legacy)
        let legacyEnd = .index
        if .accept(.KwdConst)
        {
            flags |= NodeFlag.FuncConst
        }

        if .accept(.KwdImpl)
        {
            flags |= NodeFlag.FuncImpl
        }

        let name = .expectToken(.Identifier, .ParserErrExpectedTokenFamBefore)
        if .atGenericList()
        {
            generics = .parseGenericParams()
        }

        if legacy != NoToken
        {
            .errorLegacyGenerics(keyword, legacy, legacyEnd, name, true)
        }

        // The runtime declares the functions the compiler implements.
        var intrinsic = IntrinsicKind.None
        if .options.runtime and (.context & .Namespace) == .Zero and name != NoToken
        {
            intrinsic = IntrinsicKind.fromName(.textOf(name))
        }

        let seen   = .forwardSeen
        let active = .forwardActive
        let isMove = .forwardIsMove
        let count  = .forwardCount
        .forwardSeen = false
        let inMethod = .inMethodParams
        .inMethodParams = (flags & NodeFlag.FuncMethod) != 0
        let params = .parseFunctionParams(keyword)
        .inMethodParams = inMethod
        if .forwardSeen and not .abandoned
        {
            // The tree has both forms of each function, with all that they hold: n functions, one inside the other, make
            // 2^n of the innermost one. Reading each of them once would not make the tree smaller.
            .forwardCount += 1
            if .forwardCount > .options.maxForwards
            {
                discard .abandon(.ParserErrNestedForwards, .options.maxForwards)
            }

            .forwardActive  = true
            .forwardIsMove  = .forwardMove
            .forwardTrigger = true
        }

        let returnType = .parseFunctionReturnType()
        if .accept(.KwdFail)
        {
            flags |= NodeFlag.FuncFallible
        }

        let constraints = .parseConstraints(true)
        var body: NodeId
        if .accept(.SymEqualGreater)
        {
            let access   = .topLevelAccess
            let isPublic = access != NoToken ? .kindAt(access) == .KwdPublic : .isPublicFile
            if returnType == 0 and isPublic and not .inStatement
            {
                .error(.ParserErrPublicExpressionReturn, .index - 1)
            }

            flags |= NodeFlag.FuncShort
            body  = .parseExpression()
        }
        else if .kind == .SymLeftCurly
        {
            body = .parseCodeBlock()
        }

        .forwardSeen   = seen
        .forwardActive = active
        .forwardIsMove = isMove
        .forwardCount  = count
        return .tree.addWide(.FunctionDecl, token, flags, 0, name, cast(u32, intrinsic), generics, params, returnType, constraints, body)
    }

    mtd parseFunctionReturnType()->NodeId
    {
        if .accept(.SymMinusGreater)
        {
            return .parseCallableResult()
        }

        if .startsLine()
        {
            return 0
        }

        if .kind == .SymColon
        {
            .error(.ParserErrReturnTypeNeedsArrow, .consume())
            return .parseWrittenType()
        }

        if .kind.isType()
        {
            .errorAt(.ParserErrReturnTypeNeedsArrow, .index, .items[.index].start, 0, {})
            return .parseWrittenType()
        }

        return 0
    }

    mtd parseFunctionParams(keyword = NoToken)->NodeId
    {
        let token = .index
        if keyword != NoToken and not .inMethodParams and .kind == .SymLeftParen
        {
            let first = token + 1
            if .kindAt(first) == .KwdMe or (.kindAt(first) == .KwdConst and .kindAt(first + 1) == .KwdMe)
            {
                .reportExplicitReceiver(keyword, first)
            }
        }

        return .add(.FunctionParamList, token, .parseList(.FunctionParams, .SymLeftParen))
    }

    // A receiver in the first position can move to the declaration without reordering arguments.
    mtd reportExplicitReceiver(keyword, first: TokenId)
    {
        let isConst = .kindAt(first) == .KwdConst
        let spelling = isConst ? "mtd const" : "mtd"
        .error(.ParserErrExplicitReceiver, first, {value: spelling})
        if .silenced or .kindAt(keyword) != .KwdFunc or .kindAt(keyword + 1) == .KwdConst
        {
            return
        }

        let receiver = first + (isConst ? 1_u32 : 0_u32)
        let next     = receiver + 1
        if .kindAt(next) != .SymComma and .kindAt(next) != .SymRightParen
        {
            return
        }

        let edits = ref .diagnostics.items.backPtr().edits
        edits.add({.items[keyword].start, .tokens.lengthOf(keyword), spelling})
        for token in first until next + (.kindAt(next) == .SymComma ? 1_u32 : 0_u32)
        {
            edits.add(.removeTokenWithBlanks(token))
        }
    }

    mtd parseFunctionParam()->NodeId
    {
        if .kind == .KwdConst and not .nextIs(.KwdMe)
        {
            .error(.ParserErrConstParameter, .consume())
        }

        if .kind == .KwdMe or (.kind == .KwdConst and .nextIs(.KwdMe))
        {
            let first   = .index
            let isConst = .accept(.KwdConst)
            let meToken = .consume()
            if .inMethodParams
            {
                .error(.ParserErrMeAlreadyDeclared, meToken)
            }
            else
            {
                .error(.ParserErrExplicitReceiver, first, {value: isConst ? "mtd const" : "mtd"})
            }

            return 0
        }

        if .kind == .SymAttrStart
        {
            let token = .index
            let list  = .parseDeclarationAttributes()
            return .add(.AttributeList, token, list, .parseFunctionParam())
        }

        let context = .context
        .context |= .FunctionParam
        let result = .parseVar(true)
        .context = context
        return result
    }


    mtd parseConstraints(isFunction = false)->u32
    {
        let mark = .scratch.count
        while .kind == .KwdWhere or (.kind == .Identifier and .textOf(.index) == "when")
        {
            let isClause = .kind == .KwdWhere
            let token    = .consume()
            if isClause and isFunction and .kind != .SymLeftCurly
            {
                .parseSignatureClause(token)
                continue
            }

            if isClause
            {
                .error(.ParserErrConstraintIntroducer, token)
            }

            if .kind == .SymLeftCurly
            {
                .pushNode(.add(.ConstraintBlock, token, .parseList(.Statements, .SymLeftCurly)))
            }
            else
            {
                .pushNode(.add(.ConstraintExpr, token, .parseExpression()))
            }
        }

        return .takeList(mark)
    }

    // Returns whether the next token is a contextual word of a signature clause.
    mtd const isWord(text: string)->bool => .kind == .Identifier and not .startsLine() and .textOf(.index) == text

    // Reads the clause after 'where', including clauses whose subject comes before their verb.
    mtd parseSignatureClause(token: TokenId)
    {
        if .kind == .Identifier
        {
            let word = .textOf(.index)
            if word == "result"
            {
                // A parameter named 'result' can also be the subject of an 'apart' or field clause.
                if .nextIs(.Identifier) and .textOf(.index + 1) != "apart"
                {
                    .parseClause(token)
                    return
                }
            }
            else if Slice.findLinear(ClauseWords, word) != Swag.U64.Max
            {
                .parseClause(token)
                return
            }
        }

        let subject = .parseExpression()
        if .isWord("keeps")
        {
            .parsePlaceClauses(token, .consume(), subject: subject)
            return
        }

        if .isWord("apart")
        {
            let word  = .consume()
            let named = .scratch.count
            .expectWord("from")
            .pushNode(.parsePostfix())
            while .accept(.SymComma)
            {
                .pushNode(.parsePostfix())
            }

            .pushNode(.tree.addWide(.ClauseDecl, token, 0, 0, word, subject, .takeList(named), 0))
            return
        }

        .error(.ParserErrConstraintIntroducer, token)
        .pushNode(.add(.ConstraintExpr, token, subject))
    }

    // Reads a clause from its first word, after the `where` that `token` is.
    mtd parseClause(token: TokenId)
    {
        let word = .consume()
        let mark = .scratch.count
        var flags: u8
        switch .textOf(word)
        {
        case "result" where .isWord("keeps"):
            discard .consume()
            .parsePlaceClauses(token, word, flags: NodeFlag.ClauseNew)
            return

        case "result":
            .expectWord("from")
            .pushNode(.parsePostfix())
            while .accept(.KwdOr)
            {
                .pushNode(.parsePostfix())
            }

        case "ends":
            if .accept(.TypeAny)
            {
                .parsePlaceClauses(token, word, flags: NodeFlag.ClauseAny, typed: true)
                return
            }

            if not .accept(.KwdTls)
            {
                .parsePlaceClauses(token, word)
                return
            }

            flags = NodeFlag.ClauseTls

        case "drops":
            .parsePlaceClauses(token, word, typed: true)
            return

        case "lends":
            .parseLendsClauses(token, word)
            return

        case "holds":
            .parsePlaceClauses(token, word)
            return

        case "waits":
            if .kind == .Identifier and not .startsLine()
            {
                .pushNode(.parsePostfix())
            }

        case "never":
            // The words of an effect are names: `touches` says what.
            let isTouches = .isWord("touches")
            .pushNode(.parseName())
            if isTouches
            {
                .pushNode(.parseName())
            }

        default:
            .pushNode(.parsePostfix())
        }

        .pushNode(.tree.addWide(.ClauseDecl, token, flags, 0, word, 0, .takeList(mark), 0))
    }

    // Each place has the same meaning as a clause of its own.
    mtd parsePlaceClauses(token, word: TokenId, flags = 0_u8, subject = 0_u32, typed = false)
    {
        for
        {
            let place = typed ? .parseType() : .parsePostfix()
            if place != 0
            {
                .pushNode(.tree.addWide(.ClauseDecl, token, flags, 0, word, subject, .tree.addList([place]), 0))
            }

            if not .acceptClauseComma(typed)
            {
                break
            }
        }
    }

    // A group of lends clauses shares the optional target after its last place.
    mtd parseLendsClauses(token, word: TokenId)
    {
        let mark = .scratch.count
        .pushNode(.parsePostfix())
        while .acceptClauseComma()
        {
            .pushNode(.parsePostfix())
        }

        let subjects = .takeList(mark)
        let target   = .accept(.KwdTo) ? .parsePostfix() : 0_u32
        let count    = .tree.list(subjects).count
        for i in count
        {
            let subject = .tree.list(subjects)[i]
            .pushNode(.tree.addWide(.ClauseDecl, token, 0, 0, word, subject, 0, target))
        }
    }

    // A comma before another declaration or a closing brace still belongs to the enclosing list.
    mtd acceptClauseComma(typed = false)->bool
    {
        if .kind != .SymComma or not .startsClauseItem(typed)
        {
            return false
        }

        discard .consume()
        return true
    }

    mtd const startsClauseItem(typed: bool)->bool
    {
        let next  = .next()
        let after = .index + 2 <= .last ? .kindAt(.index + 2) : .EndOfFile
        if next == .Identifier
        {
            return .list.kind != .TopLevel or not .startsCallAfterClause()
        }

        if not typed
        {
            return next == .SymDot or next == .KwdMe or next.isCompilerUniq()
        }

        if next.isType()
        {
            return true
        }

        switch next
        {
        case .KwdFunc, .KwdMtd:
            return after == .SymLeftParen or after == .SymPipePipe

        case .KwdStruct, .KwdUnion:
            return after == .SymLeftCurly or (next == .KwdUnion and after == .SymLeftParen)

        case .KwdConst:
            return not .startsConstAfterClause()

        case .KwdMaybe, .SymAsterisk, .SymLeftBracket, .SymLeftParen, .SymDotDotDot,
             .ModifierMove, .ModifierFwd, .ModifierSimd, .CompilerCode, .CompilerDeclType, .CompilerReturnType:
            return true

        default:
            return false
        }
    }

    // A name after a comma can call a mixin at module level instead of naming a place.
    mtd const startsCallAfterClause()->bool
    {
        var i      = .index + 2
        var braces = 0_u32
        while i < .last
        {
            let item = .items[i]
            if braces != 0
            {
                if item.kind == .SymLeftCurly
                {
                    braces += 1
                }
                else if item.kind == .SymRightCurly
                {
                    braces -= 1
                }

                i += 1
                continue
            }

            switch item.kind
            {
            case .SymLeftParen:
                return true

            case .SymDot where (item.flags & .EolBefore) == .Zero:
                i += 2

            case .SymColon where (item.flags & .EolBefore) == .Zero and .touchesAfter(i, .SymColon):
                i += 3

            case .SymBang where (item.flags & (.EolBefore | .BlankBefore)) == .Zero and .touchesAfter(i, .SymLeftCurly):
                braces = 1
                i += 2

            default:
                return false
            }
        }

        return false
    }

    // A const declaration introduces one or more names before its type or value.
    mtd const startsConstAfterClause()->bool
    {
        var i = .index + 2
        while i < .last and .kindAt(i) == .Identifier
        {
            switch .kindAt(i + 1)
            {
            case .SymEqual:
                return true

            case .SymColon:
                return not .touchesAfter(i + 1, .SymColon)

            case .SymComma:
                i += 2

            default:
                return false
            }
        }

        return false
    }

    mtd expectWord(text: string)
    {
        if .isWord(text)
        {
            discard .consume()
            return
        }

        .errorExpectedWord(text)
    }

    mtd errorExpectedWord(text: string)
    {
        // What comes after the end of the line belongs to something else.
        .error(.ParserErrClauseNeedsWord, .startsLine() ? .index - 1 : .index, {value: text})
    }

    ////////////////////////////////////////////////////////////////////////////////////////////////
    // Generic parameters

    // Reads the list after a declared name: `name!{T, Count: s32 = 4}`.
    mtd parseGenericParams()->u32
    {
        discard .consume()
        return .parseList(.GenericParams, .SymLeftCurly)
    }

    // Reads the retired list between the keyword and the name. The caller reports it once it knows
    // the name.
    mtd parseLegacyGenerics(open: *TokenId)->u32
    {
        if .kind != .SymLeftParen
        {
            return 0
        }

        deref open = .index
        let saved = .legacyGenerics
        .legacyGenerics = true
        defer .legacyGenerics = saved
        return .parseList(.GenericParams, .SymLeftParen)
    }

    mtd errorLegacyGenerics(keyword, open, end, name: TokenId, isFunction: bool)
    {
        var spelling: String
        spelling += .textOf(keyword)
        spelling += " "
        for i in end until name != NoToken ? name : end
        {
            spelling += .textOf(i)
            spelling += " "
        }

        spelling += name != NoToken ? .textOf(name) : "name"
        spelling += "!{"
        spelling += .tokensText(open + 1, end - 1, true)
        spelling += isFunction ? "}(...)" : "}"
        .error(.ParserErrGenericParamsBeforeName, open, {value: spelling})
    }

    // Returns the source of the tokens from `first` until `end`, with single spaces. `dropMarkers`
    // leaves out the `var` or `const` that starts an element of the list.
    mtd const tokensText(first, end: TokenId, dropMarkers: bool)->String
    {
        var result: String
        var nested = 0_u32
        var starts = true
        for i in first until end
        {
            let kind = .kindAt(i)
            if dropMarkers and starts and (kind == .KwdVar or kind == .KwdConst)
            {
                continue
            }

            if not result.isEmpty() and (.items[i].flags & (.EolBefore | .BlankBefore)) != .Zero
            {
                result += " "
            }

            result += .textOf(i)
            starts = false
            switch kind
            {
            case .SymLeftParen, .SymLeftBracket, .SymLeftCurly:    nested += 1
            case .SymRightParen, .SymRightBracket, .SymRightCurly: nested -= 1
            case .SymComma:                                        starts = nested == 0
            default:                                               break
            }
        }

        return result
    }

    mtd parseGenericParam()->NodeId
    {
        // Neither word marks a generic parameter: a bare name is a type, `Name: Type` a value.
        let marker  = .kind == .KwdVar or .kind == .KwdConst ? .consume() : NoToken
        let name    = .expectToken(.Identifier, .ParserErrExpectedTokenFamBefore)
        let bound   = .accept(.KwdIs) ? .parseType() : 0_u32
        var type, value: NodeId
        let isValue = bound == 0 and .accept(.SymColon)
        if isValue
        {
            type = .parseType()
        }

        if .accept(.SymEqual)
        {
            value = isValue ? .parseExpression() : .parseType()
        }

        if marker != NoToken and not .legacyGenerics
        {
            let text = .tokensText(marker + 1, .index, false)
            .error(.ParserErrGenericParamMarker, marker, {value: text})
        }

        return isValue ? .add(.GenericParamValue, name, type, value) : .add(.GenericParamType, name, bound, value)
    }

    ////////////////////////////////////////////////////////////////////////////////////////////////
    // Structs, unions, interfaces and enums

    mtd parseAggregate(kind: AstKind)->NodeId
    {
        let token     = .consume()
        var legacy    = NoToken
        var generics  = .parseLegacyGenerics(ref legacy)
        let legacyEnd = .index
        if legacy != NoToken and generics == 0
        {
            discard .skipTo(false, .SymLeftCurly)
        }

        let name = .expectToken(.Identifier, .ParserErrExpectedTokenFamBefore)
        if name == NoToken
        {
            discard .skipTo(false, .SymLeftCurly)
        }

        if .atGenericList()
        {
            generics = .parseGenericParams()
            if generics == 0
            {
                discard .skipTo(false, .SymLeftCurly)
            }
        }

        if legacy != NoToken
        {
            .errorLegacyGenerics(token, legacy, legacyEnd, name, false)
        }

        if kind == .StructDecl
        {
            let constraints = .parseConstraints()
            return .tree.addWide(kind, token, 0, 0, name, generics, constraints, .parseAggregateBody())
        }

        if kind == .UnionDecl
        {
            let tag         = .parseUnionTag()
            let constraints = .parseConstraints()
            return .tree.addWide(kind, token, 0, 0, name, generics, constraints, tag, .parseAggregateBody())
        }

        let base        = .accept(.KwdIs) ? .parseType() : 0_u32
        let constraints = .parseConstraints()
        return .tree.addWide(kind, token, 0, 0, name, generics, constraints, base, .parseBlockOf(.Interface))
    }

    // Reads the enum that tags a union, between parentheses.
    mtd parseUnionTag()->NodeId
    {
        if .kind != .SymLeftParen
        {
            return 0
        }

        let open = .consume()
        let type = .parseType()
        return .expectClosing(.SymRightParen, open) ? type : 0
    }

    // Reads the members of an aggregate, to which no word of the enclosing scope applies.
    mtd parseAggregateBody()->NodeId
    {
        let access          = .memberAccess
        let readOnly        = .memberReadOnly
        let topLevelStorage = .topLevelStorage
        let storage         = .memberStorage
        .memberAccess    = NoToken
        .memberReadOnly  = NoToken
        .topLevelStorage = 0
        .memberStorage   = 0
        let result = .parseBlockOf(.Aggregate)
        .memberAccess    = access
        .memberReadOnly  = readOnly
        .topLevelStorage = topLevelStorage
        .memberStorage   = storage
        return result
    }

    mtd parseAnonymousBody()->NodeId
    {
        let context = .context
        .context &= ~Context.UsingMember
        let result = .parseAggregateBody()
        .context = context
        return result
    }

    mtd parseMember()->NodeId
    {
        switch .kind
        {
        case .CompilerAssert, .CompilerError, .CompilerWarning, .CompilerPrint:
            return .parseCompilerDiagnostic()

        case .CompilerStatic:
            return .parseStatic(.Aggregate)

        case .SymAttrStart:
            return .parseAttributed(.Aggregate)

        case .KwdStruct:
            return .parseAggregate(.StructDecl)

        case .KwdUnion:
            return .parseAggregate(.UnionDecl)

        case .KwdEnum:
            return .parseEnum()

        case .SymLeftCurly:
            return .parseBlockOf(.Aggregate)

        case .CompilerRun:
            return .parseCompilerFunc()

        case .KwdAlias:
            return .parseAlias()

        case .KwdCase:
            let token = .consume()
            let mark  = .scratch.count
            .pushNode(.parseExpression())
            while .accept(.SymComma) and .kind != .SymColon
            {
                .pushNode(.parseExpression())
            }

            let values = .takeList(mark)
            discard .expectToken(.SymColon, .ParserErrExpectedTokenBefore)
            return .add(.TaggedUnionCase, token, values, .parseVar(false))

        case .KwdVar:
            .error(.ParserErrVarStruct, .index)
            return .parseVar(false)

        case .KwdLate, .KwdTls, .KwdGroupShared, .KwdGlobal:

            // The storage word belongs to the field unless it opens a block of them.
            let next = .next()
            if next != .KwdPublic and
               next != .KwdInternal and
               next != .KwdPrivate and
               next != .KwdReadOnly and
               next != .SymLeftCurly
            {
                return .parseVar(false)
            }

            let storage = .parseStorage()
            let saved   = .memberStorage
            .memberStorage |= storage
            let result = .parseMember()
            .memberStorage = saved
            return result

        case .KwdPublic, .KwdInternal, .KwdPrivate, .KwdReadOnly:
            return .parseMemberAccess()

        case .Identifier:
            if .nextIs(.SymLeftParen) or .nextIs(.SymDot)
            {
                return .parseTopLevelStatement()
            }

            return .parseVar(false)

        case .KwdUsing:
            discard .consume()
            let context = .context
            .context |= .UsingMember
            let result = .parseVar(false)
            .context = context
            return result

        default:
            return .parseVar(false)
        }
    }

    mtd parseMemberAccess()->NodeId
    {
        let kind     = .kind
        let token    = .consume()
        var flags    = NodeFlag.AccessMember
        let readOnly = kind == .KwdReadOnly ? token : .acceptToken(.KwdReadOnly)
        if readOnly != NoToken
        {
            flags |= NodeFlag.AccessReadOnly
        }

        if kind != .KwdReadOnly and .memberAccess != NoToken
        {
            .errorRepeated(.ParserErrNestedMemberAccess, token, .memberAccess)
        }
        else if readOnly != NoToken and .memberReadOnly != NoToken
        {
            .errorRepeated(.ParserErrDuplicatedModifier, readOnly, .memberReadOnly)
        }

        if .kind == .KwdPublic or
           .kind == .KwdInternal or
           .kind == .KwdPrivate or
           .kind == .KwdReadOnly
        {
            if kind == .KwdReadOnly and .kind != .KwdReadOnly
            {
                .error(.ParserErrReadonlyBeforeAccess, .index)
            }
            else
            {
                let repeated = .kind == kind or (.kind == .KwdReadOnly and readOnly != NoToken)
                .errorRepeated(repeated ? DiagnosticId.ParserErrDuplicatedModifier : DiagnosticId.ParserErrDuplicateModifier, .index, token)
            }

            .skipLine()
            return 0
        }

        let savedAccess   = .memberAccess
        let savedReadOnly = .memberReadOnly
        .memberAccess = token
        if readOnly != NoToken
        {
            .memberReadOnly = readOnly
        }

        let what = .parseMember()
        .memberAccess   = savedAccess
        .memberReadOnly = savedReadOnly
        return .add(.AccessModifier, token, what, 0, flags)
    }

    mtd parseInterfaceMember()->NodeId
    {
        switch .kind
        {
        case .CompilerAssert, .CompilerError, .CompilerWarning, .CompilerPrint:
            return .parseCompilerDiagnostic()

        case .CompilerStatic:
            return .parseStatic(.Interface)

        case .KwdAlias:
            return .parseAlias()

        case .KwdFunc, .KwdMtd:
            return .parseFunction(true)

        case .KwdConst:
            return .parseVar(false)

        case .SymAttrStart:
            return .parseAttributed(.Interface)

        default:
            .error(.ParserErrUnexpectedToken, .index, {element: true})
            return 0
        }
    }

    mtd parseEnum()->NodeId
    {
        let token = .consume()
        let name  = .expectToken(.Identifier, .ParserErrExpectedTokenFamBefore)
        if name == NoToken
        {
            discard .skipTo(false, .SymLeftCurly, .SymColon)
        }

        var type: NodeId
        if .accept(.SymColon)
        {
            if .kind == .SymLeftCurly
            {
                .error(.ParserErrExpectedTokenFamBefore, .index, {expected: .TypeBool})
            }
            else
            {
                type = .parseType()
                if type == 0
                {
                    discard .skipTo(false, .SymLeftCurly, .SymRightCurly)
                }
            }
        }

        return .tree.addWide(.EnumDecl, token, 0, 0, name, type, .parseBlockOf(.Enumeration))
    }

    mtd parseEnumValue()->NodeId
    {
        switch .kind
        {
        case .CompilerAssert, .CompilerError, .CompilerWarning, .CompilerPrint:
            return .parseCompilerDiagnostic()

        case .CompilerStatic:
            return .parseStatic(.Enumeration)

        case .SymAttrStart:
            return .parseAttributed(.Enumeration)

        case .Identifier:
            let name = .consume()
            var value: NodeId
            if .accept(.SymEqual)
            {
                value = .parseExpression()
                if value == 0
                {
                    discard .skipTo(true, .SymRightCurly, .SymComma, .Identifier)
                }
            }

            return .add(.EnumValue, name, value)

        default:
            .error(.ParserErrUnexpectedToken, .index, {element: true})
            return 0
        }
    }

    ////////////////////////////////////////////////////////////////////////////////////////////////
    // Variables

    mtd parseVar(isParam: bool)->NodeId
    {
        let token     = .index
        let modifiers = .parseStorage() | .topLevelStorage | .memberStorage
        var flags     = isParam ? NodeFlag.VarParameter : 0_u8
        switch .kind
        {
        case .KwdConst: flags |= NodeFlag.VarConst
        case .KwdVar:   flags |= NodeFlag.VarVar
        case .KwdLet:   flags |= NodeFlag.VarLet
        default:        break
        }

        if (flags & (NodeFlag.VarConst | NodeFlag.VarVar | NodeFlag.VarLet)) != 0
        {
            discard .consume()
        }

        if (.context & .UsingMember) != .Zero
        {
            flags |= NodeFlag.VarUsing
        }

        let names = .scratch.count
        for
        {
            let named = .kind.isCompilerUniq() or (isParam and .kind == .KwdUnnamed)
            let name  = named ? .consume() : .expectToken(.Identifier, .ParserErrExpectedTokenFamBefore)
            if name == NoToken
            {
                discard .skipTo(false, .SymComma, .SymColon, .SymEqual)
            }

            .scratch.add(name)
            if not .accept(.SymComma)
            {
                break
            }
        }

        if .kind != .SymColon and .kind != .SymEqual
        {
            .error(.ParserErrEmptyVarDecl, .index - 1)
        }

        var type, value: NodeId
        if .accept(.SymColon)
        {
            let seen = .forwardSeen
            type = .parseWrittenType()
            if .forwardSeen and not seen and not .forwardMove
            {
                flags |= NodeFlag.VarForwardCopy
            }
        }

        let count = .scratch.count - names
        let assign = .acceptToken(.SymEqual)
        if assign != NoToken
        {
            if isParam and count > 1
            {
                .error(.ParserErrGroupedParameterDefault, assign)
            }

            value = .parseInitializer(assign)
        }

        if not isParam and .list.kind != .Aggregate and value != 0 and .kind == .SymComma and .next().isLiteral()
        {
            .error(.ParserErrMultipleInitializers, .index)
            while .accept(.SymComma)
            {
                discard .parseExpression()
            }
        }

        if count == 1
        {
            return .tree.addWide(.SingleVarDecl, token, flags, modifiers, .scratch.popBack(), type, value)
        }

        return .tree.addWide(.MultiVarDecl, token, flags, modifiers, .takeList(names), type, value)
    }

    // Reads `let (a, b) = value` and `let {field: name} = value`.
    mtd parseDestructuringDecl()->NodeId
    {
        let token = .index
        let flags = .kind == .KwdConst ? NodeFlag.VarConst : .kind == .KwdVar ? NodeFlag.VarVar : NodeFlag.VarLet
        if .kind != .KwdConst and .kind != .KwdVar and .kind != .KwdLet
        {
            // A storage word does not apply to a pattern.
            .error(.ParserErrUnexpectedToken, .index)
        }

        discard .consume()
        var names: Array!{TokenId}
        let pattern = .parsePattern(ref names)
        let assign  = .expectToken(.SymEqual, .ParserErrExpectedTokenBefore)
        let value   = .parseInitializer(assign)
        return .tree.addWide(.VarDeclDestructuring, token, flags, 0, .tree.addList(names.toSlice()), pattern, value)
    }

    // Reads a pattern. `bindings` receives the names it declares, when it declares some.
    mtd parsePattern(bindings: maybe *Array!{TokenId})->NodeId
    {
        if not .enter()
        {
            return 0
        }

        defer .nesting -= 1
        let isNamed = .kind == .SymLeftCurly
        let close   = isNamed ? TokenKind.SymRightCurly : TokenKind.SymRightParen
        let open    = .consume()
        var flags   = NodeFlag.PatternDestructuring
        if isNamed
        {
            flags |= NodeFlag.PatternNamed
        }

        if bindings != null
        {
            flags |= NodeFlag.PatternDeclaration
        }

        var fields: Array!{TokenId}
        let mark  = .scratch.count
        var comma = false
        while .kind != close and not .atEnd()
        {
            fields.add(.parsePatternField(isNamed))
            if .kind == .SymLeftParen or .kind == .SymLeftCurly
            {
                .pushNode(.parsePattern(bindings))
            }
            else if .kind == .KwdUnnamed
            {
                .pushNode(.add(.AssignIgnore, .consume()))
                if bindings != null
                {
                    bindings.add(NoToken)
                }
            }
            else if bindings != null
            {
                let name = .expectToken(.Identifier, .ParserErrExpectedTokenFam)
                bindings.add(name)
                .pushNode(.add(.Identifier, name))
            }
            else
            {
                .pushNode(.parseExpression())
            }

            comma = .accept(.SymComma)
            if not comma
            {
                break
            }
        }

        if not isNamed and .scratch.count == mark + 1 and not comma and .kind == close
        {
            .error(.ParserErrTuplePatternComma, .index)
        }

        discard .expectClosing(close, open, .SymEqual, .SymEqual)
        return .add(.AssignList, open, .tree.addList(fields.toSlice()), .takeList(mark), flags)
    }

    mtd parsePatternField(isNamed: bool)->TokenId
    {
        let isField = .kind == .Identifier and .nextIs(.SymColon)
        if not isNamed
        {
            if isField
            {
                .error(.ParserErrMixedDestructuring, .index)
                discard .consume()
                discard .consume()
            }

            return NoToken
        }

        if .kind == .KwdUnnamed
        {
            .error(.ParserErrNamedPatternField, .index)
        }

        let field = .index
        if isField
        {
            discard .consume()
            discard .consume()
        }

        return field
    }

    // Reads a pattern that assigns to existing places.
    mtd parseDestructuringAssignment()->NodeId
    {
        let word = .consume()
        if .kind != .SymLeftCurly and .kind != .SymLeftParen
        {
            .error(.ParserErrDestructureNeedsPattern, word)
            return 0
        }

        let left  = .parsePattern(null)
        let token = .expectToken(.SymEqual, .ParserErrExpectedTokenBefore)
        if token == NoToken
        {
            return 0
        }

        let modifiers = .parseModifiers()
        return .add(.AssignStmt, token, left, .parseExpression(), 0, modifiers)
    }

    ////////////////////////////////////////////////////////////////////////////////////////////////
    // Statements

    // Reads a statement of a block. A `{` opens no scope by itself there: it can only be the code
    // given to the call before it, which the analysis checks.
    mtd parseStatement()->NodeId
    {
        let start = .index
        if .kind == .SymDot
        {
            .checkIndentedMember()
        }

        var node: NodeId
        if .kind == .SymLeftCurly
        {
            let afterCall = .isCallStatement(.lastStatement)
            if not afterCall
            {
                .error(.ParserErrBareScope, .index)
            }

            node = .parseCodeBlock()
            if afterCall
            {
                .tree.nodes[node].flags |= NodeFlag.BlockTrailing
            }
        }
        else
        {
            node = .parseSimpleStatement()
        }

        .lastStatement   = node
        .lastStatementAt = start
        return node
    }

    // A `.name` indented under the statement above reads as a chain, but it starts a statement of its own.
    mtd checkIndentedMember()
    {
        if .lastStatement != 0 and .startsLine() and .columnOf(.index) > .columnOf(.lastStatementAt)
        {
            .error(.ParserErrIndentedMember, .index, {value: .textOf(.index + 1)})
        }
    }

    mtd const isCallStatement(statement: NodeId)->bool
    {
        var node = statement
        while node != 0
        {
            switch .tree.nodes[node].kind
            {
            case .CallExpr, .IntrinsicCallExpr:
                return true

            case .ErrorManagementStmt, .ErrorManagementExpr:
                node = .tree.slot(node, 0)

            case .DiscardExpr:
                let values = .tree.listOf(node, 0)
                if values.count != 1
                {
                    return false
                }

                node = values[0]

            default:
                return false
            }
        }

        return false
    }

    mtd parseSimpleStatement()->NodeId
    {
        if not .enter()
        {
            return 0
        }

        defer .nesting -= 1
        let saved = .inStatement
        .inStatement = true
        defer .inStatement = saved

        switch .kind
        {
        case .Identifier, .KwdMe, .SymDot, .KwdUnwrap, .KwdDeref, .KwdCast, .SymLeftParen, .KwdDestructure:
            return .parseAssignment()

        case .CompilerUniq0, .CompilerUniq1, .CompilerUniq2, .CompilerUniq3, .CompilerUniq4,
             .CompilerUniq5, .CompilerUniq6, .CompilerUniq7, .CompilerUniq8, .CompilerUniq9:
            return .parseAssignment()

        case .KwdVar, .KwdLet, .KwdConst, .KwdLate, .KwdTls, .KwdGroupShared, .KwdGlobal:
            return .nextIs(.SymLeftCurly) or .nextIs(.SymLeftParen) ? .parseDestructuringDecl() : .parseVar(false)

        case .KwdIf:
            return .parseIf()

        case .KwdReturn:
            return .parseReturn()

        case .KwdFor:
            return .parseFor()

        case .KwdWhile:
            return .parseWhile()

        case .KwdSwitch:
            return .parseSwitch()

        case .KwdBreak:
            return .parseBreak()

        case .KwdContinue:
            return .add(.ContinueStmt, .consume())

        case .KwdFallThrough:
            return .add(.FallThroughStmt, .consume())

        case .KwdUnreachable:
            return .add(.UnreachableStmt, .consume())

        case .KwdDiscard:
            return .parseDiscard()

        case .KwdFail:
            return .parseFail()

        case .KwdExpect, .KwdAssume, .KwdCatch, .KwdTry:
            return .parseErrorStatement()

        case .KwdDefer:
            let token     = .consume()
            let modifiers = .parseModifiers()
            return .add(.DeferStmt, token, .parseSimpleStatement(), 0, 0, modifiers)

        case .KwdScope:
            let token = .consume()
            let open  = .index
            var name  = NoToken
            if .accept(.SymLeftParen)
            {
                name = .expectToken(.Identifier, .ParserErrExpectedTokenBefore)
                discard .expectClosing(.SymRightParen, open)
            }

            return .add(.ScopeStmt, token, name, .parseSimpleStatement())

        case .KwdWith:
            return .parseWith()

        case .KwdParallel:
            return .parseParallelFor(false)

        case .SymLeftCurly:
            return .parseCodeBlock()

        case .SymSemiColon:
            .reportStatementSemicolon()
            return 0

        case .SymRightCurly:
            .error(.ParserErrUnexpectedToken, .index)
            return 0

        case .CompilerAssert, .CompilerError, .CompilerWarning, .CompilerPrint:
            return .parseCompilerDiagnostic()

        case .CompilerStatic:
            return .parseStatic(.Statements)

        case .CompilerRun:
            return .parseCompilerFunc()

        case .CompilerInject:
            return .parseInject()

        case .CompilerCode:
            return .parseCode()

        case .SymAttrStart:
            return .parseAttributed(.Statements)

        case .KwdFunc, .KwdMtd:
            return .parseFunction(false)

        case .KwdEnum:
            return .parseEnum()

        case .KwdUnion:
            return .parseAggregate(.UnionDecl)

        case .KwdStruct:
            return .parseAggregate(.StructDecl)

        case .KwdUsing:
            return .parseUsing()

        case .KwdAlias:
            return .parseAlias()

        default:
            .error(.ParserErrUnexpectedToken, .index, {element: true})
            .skipLine()
            return 0
        }
    }

    mtd parseControlBlock()->NodeId
    {
        if .kind == .SymLeftCurly
        {
            return .parseCodeBlock()
        }

        .errorMissingBlock()
        if .kind == .SymEqual
        {
            // `if x = 1 { ... }`: past the compared value, the block parses.
            discard .consume()
            discard .parseExpression()
            if .kind == .SymLeftCurly
            {
                return .parseCodeBlock()
            }
        }

        return 0
    }

    mtd errorMissingBlock()
    {
        if .kind == .SymEqual
        {
            .error(.ParserErrAssignInCondition, .index)
            return
        }

        .error(.ParserErrExpectedControlBlock, .index - 1)
        .place(.ParserNoteControlledStatement, .index)
    }

    mtd parseAssignment()->NodeId
    {
        if .kind == .KwdDestructure
        {
            return .parseDestructuringAssignment()
        }

        let first = .index
        var left  = .parseExpression()
        if left == 0
        {
            return 0
        }

        if .kind == .SymEqual and .tree.kindOf(left) == .StructLiteral and
           .tree.node(left).token == first and .kindAt(first) == .SymLeftParen
        {
            .error(.ParserErrDestructureNeedsWord, first)
        }

        if .kind == .SymComma
        {
            let token = .index
            let mark  = .scratch.count
            .pushNode(left)
            while .accept(.SymComma)
            {
                .pushNode(.accept(.KwdUnnamed) ? .add(.AssignIgnore, .index) : .parseExpression())
            }

            left = .add(.AssignList, token, 0, .takeList(mark))
        }

        if .kind == .SymColon and not .startsLine() and .touchesAfter(.index, .SymEqual)
        {
            let token = .consume()
            .errorAt(.ParserErrShortDeclaration, token, .items[token].start, 2, {})
        }

        switch .kind
        {
        case .SymEqual, .SymPlusEqual, .SymMinusEqual, .SymAsteriskEqual,
             .SymSlashEqual, .SymAmpersandEqual, .SymPipeEqual, .SymCircumflexEqual,
             .SymPercentEqual, .SymLowerLowerEqual, .SymGreaterGreaterEqual:
            let token     = .consume()
            let modifiers = .parseModifiers()
            return .add(.AssignStmt, token, left, .parseExpression(), 0, modifiers)

        default:
            return left
        }
    }

    mtd parseReturn(fallback = false)->NodeId
    {
        // An expression delimiter can follow a bare return on the same line.
        let token = .consume()
        if fallback and (.atEnd() or .atOuterClosing() or .kind == .SymComma or .kind == .SymColon or .kind == .KwdElse)
        {
            return .add(.ReturnStmt, token)
        }

        // If a line ends with `return`, it returns without a value.
        var value: NodeId
        if .kind == .SymRightCurly and not .startsLine()
        {
            .error(.ParserErrReturnValueBeforeClosing, token)
        }
        else if .kind != .SymSemiColon and not .startsLine()
        {
            value = .parseExpression()
        }

        return .add(.ReturnStmt, token, value)
    }

    mtd parseFail()->NodeId
    {
        let token = .consume()
        return .add(.FailExpr, token, .parseExpression())
    }

    mtd parseBreak()->NodeId
    {
        let token = .consume()
        if not .accept(.KwdTo)
        {
            return .add(.BreakStmt, token)
        }

        return .add(.ScopedBreakStmt, token, .expectToken(.Identifier, .ParserErrExpectedTokenFam))
    }

    mtd parseDiscard()->NodeId
    {
        let token = .consume()
        let mark  = .scratch.count
        .pushNode(.parseExpression())
        while .accept(.SymComma)
        {
            .pushNode(.parseExpression())
        }

        if .scratch.count > mark + 1
        {
            for i in mark until .scratch.count where .tree.nodes[.scratch[i]].kind != .Identifier
            {
                .errorNode(.ParserErrDiscardListNotVariable, .scratch[i])
                break
            }
        }

        return .add(.DiscardExpr, token, .takeList(mark))
    }

    mtd parseElse()->NodeId
    {
        if .kind == .Identifier and .textOf(.index) == "elif" and .afterElif()
        {
            .error(.ParserErrElifSpelling, .index)
            return .parseIf()
        }

        if not .accept(.KwdElse)
        {
            return 0
        }

        return .kind == .KwdIf ? .parseIf() : .parseControlBlock()
    }

    // A space before a condition distinguishes 'elif test' from a call to a function named 'elif'.
    mtd const afterElif()->bool
    {
        let next = .items[.index + 1]
        if (next.flags & (.BlankBefore | .EolBefore)) != .BlankBefore
        {
            return false
        }

        return next.kind == .Identifier or next.kind == .KwdNot or next.kind == .SymLeftParen or next.kind.isLiteral()
    }

    mtd parseIf()->NodeId
    {
        if not .enter()
        {
            return 0
        }

        defer .nesting -= 1
        let token = .consume()
        let test  = .parseTest()
        let yes   = .parseControlBlock()
        return test.isBinding
               ? .tree.addWide(.IfVarDecl, token, 0, 0, test.node, test.constraint, yes, .parseElse())
               : .tree.addWide(.IfStmt, token, 0, 0, test.node, yes, .parseElse())
    }

    mtd parseWhile()->NodeId
    {
        let token = .consume()
        let test  = .parseTest()
        if not test.isBinding and .kind == .SymLeftCurly
        {
            .reportUnconditionalWhile(token, test.node)
        }

        let inner = .parseControlBlock()
        return test.isBinding ? .tree.addWide(.WhileVarDecl, token, 0, 0, test.node, test.constraint, inner) : .add(.WhileStmt, token, test.node, inner)
    }

    // Replaces a literal true condition with the unconditional form, preserving comments.
    mtd reportUnconditionalWhile(token: TokenId, condition: NodeId)
    {
        var value = condition
        while value != 0 and .tree.nodes[value].kind == .ParenExpr
        {
            value = .tree.slot(value, cast(u32, Slot.ParenExpr.Value))
        }

        if value == 0 or .tree.nodes[value].kind != .BoolLiteral or .kindAt(.tree.nodes[value].token) != .KwdTrue
        {
            return
        }

        .error(.ParserErrUnconditionalWhile, token)
        if .silenced
        {
            return
        }

        let edits = ref .diagnostics.items.backPtr().edits
        var start = .removeTokenWithBlanks(token)
        var next  = start.start + start.length
        for at in token + 1 until .index
        {
            let removed = .removeTokenWithBlanks(at)
            if next == removed.start
            {
                next += removed.length
            }

            edits.add(removed)
        }

        let after = .source.text()[next]
        start.text = after == '\n' or after == '\r' ? "for" : "for "
        edits.add(start)
    }

    // Reads what an `if` or a `while` tests: a condition, or the declaration of a name.
    mtd parseTest()->FlowTest
    {
        if .kind == .KwdVar or .kind == .KwdLet or .kind == .KwdConst
        {
            let header = .headerDepth
            .headerDepth = .depth
            let decl       = .parseVar(false)
            let constraint = .accept(.KwdWhere) ? .parseExpression() : 0_u32
            .headerDepth = header
            return {decl, constraint, true}
        }

        let test = .parseHeader()
        if test == 0
        {
            discard .skipTo(false, .SymLeftCurly)
        }

        if test == 0 or .tree.nodes[test].kind != .IsTypeExpr or not .accept(.KwdAs)
        {
            .skipMisplacedBinding()
            return {test, 0, false}
        }

        // `value is T as name` declares the name.
        .tree.nodes[test].flags |= NodeFlag.IsBinding
        let name = .expectToken(.Identifier, .ParserErrExpectedTokenFam)
        let decl = .tree.addWide(.SingleVarDecl, .tree.nodes[test].token, NodeFlag.VarLet, 0, name, 0, test)
        return {decl, .accept(.KwdWhere) ? .parseHeader() : 0_u32, true}
    }

    mtd parseWith()->NodeId
    {
        let token    = .consume()
        let isVar    = .kind == .KwdVar or .kind == .KwdLet
        let header   = .headerDepth
        let previous = .withDepth
        .headerDepth = NoDepth
        .withDepth   = .depth
        let what = isVar ? .parseVar(false) : .parseAssignment()
        .headerDepth = header
        .withDepth   = previous
        return .add(isVar ? AstKind.WithVarDecl : AstKind.WithStmt, token, what, .parseSimpleStatement())
    }

    mtd parseFor()->NodeId
    {
        let token = .consume()
        if .kind == .KwdVar
        {
            let header = .headerDepth
            .headerDepth = .depth
            let decl = .parseVar(false)
            discard .expectToken(.SymSemiColon, .ParserErrExpectedTokenBefore)
            let test = .parseExpression()
            discard .expectToken(.SymSemiColon, .ParserErrExpectedTokenBefore)
            let step = .accept(.SymSemiColon) ? 0_u32 : .parseSimpleStatement()
            .headerDepth = header
            return .tree.addWide(.ForCStyleStmt, token, 0, 0, decl, test, step, .parseControlBlock())
        }

        if .kind == .SymLeftCurly
        {
            return .add(.InfiniteLoopStmt, token, .parseControlBlock())
        }

        let modifiers = .parseModifiers()
        var flags     = 0_u8
        let mark      = .scratch.count

        // `ref`, a discarded value or a second name can only visit elements. A single name stays a
        // plain `for` until the type of what it visits is known.
        var elements = false
        var named    = true
        let next     = .next()
        if .accept(.KwdRef)
        {
            flags    = NodeFlag.LoopByAddress
            elements = true
            .scratch.add(.expectToken(.Identifier, .ParserErrExpectedTokenFamBefore))
        }
        else if .kind == .KwdUnnamed and (next == .KwdIn or next == .SymComma)
        {
            discard .consume()
            if next == .SymComma
            {
                flags    = NodeFlag.LoopIndexOnly
                elements = true
                .scratch.add(NoToken)
            }
        }
        else if .kind == .Identifier and (next == .KwdIn or next == .SymComma)
        {
            .scratch.add(.consume())
        }
        else
        {
            named = false
        }

        while named and .accept(.SymComma) and .kind != .KwdIn
        {
            elements = true
            if .accept(.KwdUnnamed)
            {
                .scratch.add(NoToken)
            }
            else
            {
                .scratch.add(.expectToken(.Identifier, .ParserErrExpectedTokenFamBefore))
            }
        }

        let names = .takeList(mark)
        if named
        {
            discard .expectToken(.KwdIn, .ParserErrExpectedTokenBefore)
        }

        let first       = .index
        let diagnostics = .diagnostics.items.count
        .checkRangeStart()
        let header = .headerDepth
        .headerDepth = .depth
        let what       = .parseRange()
        let constraint = .accept(.KwdWhere) ? .parseExpression() : 0_u32
        .headerDepth = header

        if not named and what != 0 and .kind == .SymLeftCurly and .diagnostics.items.count == diagnostics
        {
            .error(.ParserErrForMissingBinding, first)
            if not .silenced
            {
                let previous = first - 1
                let glued = .items[first].start == .items[previous].start + .tokens.lengthOf(previous)
                .diagnostics.edit(0, glued ? " _ in " : "_ in ")
            }
        }

        return .tree.addWide(elements ? AstKind.ForeachStmt : AstKind.ForStmt, token, flags, modifiers, names, what, constraint, .parseControlBlock())
    }

    mtd checkRangeStart()
    {
        if .kind == .KwdTo or .kind == .KwdUntil
        {
            .error(.ParserErrForRangeMissingLowerBound, .index)
        }
    }

    // Reads `parallel for |captures| name in range { body }`.
    //
    // The loop becomes the closure the runtime schedules: it takes the two bounds of one partition,
    // and its body is an ordinary `for` over them. The bounds are named by the `for` and `in` tokens
    // of the statement, which no name of the body can match.
    mtd parseParallelFor(fallible: bool)->NodeId
    {
        let token    = .consume()
        let forToken = .expectToken(.KwdFor, .ParserErrExpectedTokenBefore)
        let forceCpu = .accept(.CompilerCpu)
        let forceGpu = not forceCpu and .accept(.CompilerGpu)
        var captures = 0_u32
        if .kind == .SymPipe
        {
            captures = .parseList(.Captures, .SymPipe)
        }
        else
        {
            discard .accept(.SymPipePipe)
        }

        var name    = NoToken
        var inToken = token
        if (.kind == .Identifier or .kind == .KwdUnnamed) and .nextIs(.KwdIn)
        {
            let isNamed = .kind == .Identifier
            let first   = .consume()
            name    = isNamed ? first : NoToken
            inToken = .consume()
        }

        .checkRangeStart()
        let header = .headerDepth
        let rangeDepth = .parallelRangeDepth
        .headerDepth = .depth
        .parallelRangeDepth = NoDepth
        if inToken == token and captures != 0
        {
            // An ungrouped OR from an old capture initializer can otherwise become part of this range.
            let list = .tree.list(captures)
            let last = list[list.count - 1]
            let isReduction = (.tree.node(last).flags & NodeFlag.CaptureReduce) != 0
            if not isReduction and .tree.slot(last, cast(u32, Slot.ClosureArgument.Alias)) != NoToken
            {
                .parallelRangeDepth = .depth
            }
        }

        let range = .parseRange()
        .parallelRangeDepth = rangeDepth
        .headerDepth = header
        let body = .parseControlBlock()

        var flags = fallible ? NodeFlag.ParallelFallible : 0_u8
        if forceCpu
        {
            flags |= NodeFlag.ParallelCpu
        }
        else if forceGpu
        {
            flags |= NodeFlag.ParallelGpu
        }

        var low: NodeId
        var high  = range
        if range != 0 and .tree.nodes[range].kind == .RangeExpr
        {
            low  = .tree.slot(range, 0)
            high = .tree.slot(range, 1)
            if (.tree.nodes[range].flags & NodeFlag.RangeInclusive) != 0
            {
                flags |= NodeFlag.ParallelInclusive
            }
        }

        let firstName = forToken != NoToken ? forToken : token
        let lowName   = .add(.Identifier, firstName)
        let highName  = .add(.Identifier, inToken)
        let bounds    = .add(.RangeExpr, inToken, lowName, highName)
        let mark      = .scratch.count
        if name != NoToken
        {
            .scratch.add(name)
        }

        let names = .takeList(mark)
        let loop  = .tree.addWide(.ForStmt, firstName, NodeFlag.LoopPartition, 0, names, bounds, 0, body)
        .pushNode(loop)
        let block = .add(.EmbeddedBlock, firstName, .takeList(mark))
        .pushNode(.addPartitionBound(firstName))
        .pushNode(.addPartitionBound(inToken))
        let params       = .takeList(mark)
        let closureFlags = NodeFlag.FuncClosure | NodeFlag.FuncParallelBody | (fallible ? NodeFlag.FuncFallible : 0_u8)
        let closure      = .tree.addWide(.ClosureExpr, token, closureFlags, 0, captures, params, 0, block)
        return .tree.addWide(.ParallelForStmt, token, flags, 0, low, high, closure)
    }

    mtd addPartitionBound(name: TokenId)->NodeId
    {
        let type = .add(.BuiltinType, name, cast(u32, TokenKind.TypeU64))
        return .add(.LambdaParam, name, type, 0, NodeFlag.LambdaParamNamed | NodeFlag.LambdaParamGenerated)
    }

    mtd parseSwitch()->NodeId
    {
        let token     = .consume()
        let modifiers = .parseModifiers()
        let value     = .kind != .SymLeftCurly ? .parseHeader() : 0_u32
        let open      = .index
        discard .expectToken(.SymLeftCurly, .ParserErrExpectedTokenBefore)
        let mark = .scratch.count
        let lastStatement = .lastStatement
        while .kind != .SymRightCurly and not .atEnd()
        {
            if .kind == .KwdCase or .kind == .KwdDefault
            {
                .pushNode(.parseSwitchCase())
                continue
            }

            .errorOutsideCase(open)
            discard .skipTo(false, .KwdCase, .KwdDefault, .SymRightCurly)
        }

        .lastStatement = lastStatement
        if .scratch.count == mark
        {
            .errorEmptySwitch(open)
        }

        let cases = .takeList(mark)
        discard .expectClosing(.SymRightCurly, open)
        return .add(.SwitchStmt, token, value, cases, 0, modifiers)
    }

    mtd errorOutsideCase(open: TokenId)
    {
        .error(.ParserErrSwitchExpectedCase, .index)
        .place(.ParserNoteSwitchBodyStartsHere, open)
    }

    mtd errorEmptySwitch(open: TokenId)
    {
        .error(.ParserErrSwitchMissingCase, open)
        if .kind == .SymRightCurly
        {
            .place(.ParserNoteSwitchBodyEndsHere, .index)
        }
    }

    mtd errorEmptyCase(first: TokenId)
    {
        .error(.ParserErrEmptyCase, first)
        if .kind != .EndOfFile
        {
            .place(.kind == .SymRightCurly ? DiagnosticId.ParserNoteSwitchSectionEndsHere : DiagnosticId.ParserNoteNextSwitchSectionStartsHere, .index)
        }
    }

    // Reads one section of a `switch`, label and statements.
    mtd parseSwitchCase()->NodeId
    {
        let isDefault = .kind == .KwdDefault
        let token     = .consume()
        let mark      = .scratch.count
        if not isDefault and .kind != .KwdWhere
        {
            if .kind == .KwdLet or .kind == .KwdVar or .kind == .KwdConst
            {
                .pushNode(.parseVar(false))
            }
            else
            {
                var value   = .parseRange()
                let asToken = .acceptToken(.KwdAs)
                if asToken != NoToken
                {
                    let nameToken = .index
                    value = .add(.AsCastExpr, asToken, value, .add(.NamedType, nameToken, .parseName()))
                }

                .pushNode(value)
                while .accept(.SymComma) and .kind != .SymColon and .kind != .KwdWhere
                {
                    .pushNode(.parseRange())
                }
            }
        }

        let values = .takeList(mark)
        var constraint: NodeId
        if .accept(.KwdWhere)
        {
            if isDefault
            {
                .error(.ParserErrGuardedSwitchDefault, token)
            }

            constraint = .parseExpression()
        }

        if .kind == .SymLeftCurly
        {
            let previous = .index - 1
            let end = .items[previous].start + .tokens.lengthOf(previous)
            .errorAt(.ParserErrCaseBrace, .index, end, 0, {})
        }
        else
        {
            discard .expectToken(.SymColon, .ParserErrExpectedTokenBefore)
        }

        .lastStatement = 0
        while .kind != .KwdCase and .kind != .KwdDefault and .kind != .SymRightCurly and not .atEnd()
        {
            let start = .index
            let node  = .parseStatement()
            .pushNode(node)
            discard .acceptLocalDeclarationComma(node)
            if .index == start
            {
                discard .consume()
            }
        }

        if .scratch.count == mark
        {
            .errorEmptyCase(token)
        }

        let body = .add(.SwitchCaseBody, token, .takeList(mark))
        return .tree.addWide(.SwitchCaseStmt, token, 0, 0, values, constraint, body)
    }

    ////////////////////////////////////////////////////////////////////////////////////////////////
    // Compiler words

    mtd parseCompilerExpression()->NodeId
    {
        let token = .index
        return .add(.CompilerExpression, token, .parseExpression())
    }

    // Reads the parenthesized arguments of a compiler word.
    mtd parseCompilerArguments(word: TokenId, minimum, maximum: u32, evaluated, typed: bool, atLeast = true)->u32
    {
        let open = .index
        let mark = .scratch.count
        discard .expectToken(.SymLeftParen, .ParserErrExpectedTokenBefore)
        while .kind != .SymRightParen and .kind != .EndOfFile
        {
            if .scratch.count > mark
            {
                // The closing of an outer list is reported as a missing `)`.
                if .kind == .SymRightCurly or .kind == .SymRightBracket
                {
                    break
                }

                if .expectToken(.SymComma, .ParserErrExpectedToken) == NoToken
                {
                    discard .skipTo(false, .SymComma, .SymRightParen)
                }

                if .kind == .SymRightParen
                {
                    break
                }
            }

            if evaluated
            {
                .scratch.add(.parseCompilerExpression())
            }
            else if typed and .scratch.count == mark and (.kind == .KwdFunc or .kind == .KwdMtd)
            {
                .scratch.add(.parseType())
            }
            else
            {
                .scratch.add(.parseExpression())
            }
        }

        let count = cast(u32, .scratch.count - mark)
        if count < minimum
        {
            .errorCount(.ParserErrTooFewArguments, word, .index, 0, minimum, count, atLeast and maximum == Swag.U32.Max)
        }
        else if count > maximum
        {
            .errorCount(.ParserErrTooManyArguments, word, .index, .scratch[mark + maximum], maximum, count)
        }

        discard .expectClosing(.SymRightParen, open, .SymRightCurly, .SymRightBracket)
        return .takeList(mark)
    }

    mtd parseCompilerDiagnostic()->NodeId
    {
        let maximum = .kind == .CompilerAssert ? 1_u32 : Swag.U32.Max
        let token   = .consume()
        return .add(.CompilerDiagnostic, token, .parseCompilerArguments(token, 1, maximum, true, false))
    }

    mtd parseCompilerCall(minimum, maximum: u32)->NodeId
    {
        let token = .consume()
        return .add(.CompilerCall, token, .parseCompilerArguments(token, minimum, maximum, false, false))
    }

    mtd const firstOf(list: u32)->NodeId => list == 0 ? 0 : .tree.list(list)[0]

    mtd parseCompilerCallOne()->NodeId
    {
        let context = .context
        if .kind == .CompilerDefined
        {
            .context |= .Defined
        }

        let token = .consume()
        let list  = .parseCompilerArguments(token, 1, 1, false, false)
        .context = context
        return .add(.CompilerCallOne, token, .firstOf(list))
    }

    mtd parseTypeOf()->NodeId
    {
        let token = .consume()
        let list  = .parseCompilerArguments(token, 1, 1, false, true, false)
        return .add(.CompilerCallOne, token, .firstOf(list))
    }

    mtd parseCompilerType()->NodeId
    {
        let token = .consume()
        return .add(.CompilerTypeExpr, token, .parseType())
    }

    mtd parseCompilerFunc()->NodeId
    {
        let kind  = .kind == .CompilerRun or .nextIs(.SymLeftCurly) ? AstKind.CompilerFunc : AstKind.CompilerShortFunc
        let token = .consume()
        let body  = kind == .CompilerFunc and .kind == .SymLeftCurly ? .parseCodeBlock() : .parseSimpleStatement()
        return .add(kind, token, body)
    }

    mtd parseRun()->NodeId
    {
        let token = .consume()
        return .kind == .SymLeftCurly ? .add(.CompilerRunBlock, token, .parseCodeBlock()) : .add(.CompilerRunExpr, token, .parseExpression())
    }

    // Reads `#code { ... }` and `#code => value`, both with optional names for the block parameters.
    mtd parseCode()->NodeId
    {
        let token   = .consume()
        let binders = .kind == .SymLeftParen ? .parseCodeBinders() : 0_u32
        if .kind == .SymLeftCurly
        {
            return .add(.CompilerCodeBlock, token, binders, .parseCodeBlock())
        }

        if not .accept(.SymEqualGreater)
        {
            .error(.ParserErrCodeNeedsBody, .index)
            return 0
        }

        return .add(.CompilerCodeExpr, token, binders, .parseExpression())
    }

    mtd parseCodeBinders()->u32
    {
        let open = .consume()
        let mark = .scratch.count
        while not .atEnd() and .kind != .SymRightParen
        {
            if .accept(.KwdUnnamed)
            {
                .scratch.add(NoToken)
            }
            else
            {
                .scratch.add(.expectToken(.Identifier, .ParserErrExpectedTokenBefore))
            }

            if .kind != .SymRightParen and .expectToken(.SymComma, .ParserErrExpectedTokenBefore) == NoToken
            {
                break
            }
        }

        discard .expectClosing(.SymRightParen, open)
        return .takeList(mark)
    }

    mtd parseStatic(kind: ListKind)->NodeId
    {
        let token = .consume()
        if .kind == .KwdIf and .tokens.lengthOf(token) == 1
        {
            .errorAt(.ParserErrHashIfSpelling, token, .items[token].start, 3, {})
        }

        if .accept(.KwdIf)
        {
            return .parseStaticIf(kind, token)
        }

        if .accept(.KwdSwitch)
        {
            return .parseStaticSwitch(kind, token)
        }

        .error(.ParserErrStaticControl, .index)
        .skipLine()
        return 0
    }

    mtd parseStaticBlock(kind: ListKind)->NodeId
    {
        if .kind == .SymLeftCurly
        {
            return .parseBlockOf(kind)
        }

        .errorMissingBlock()
        return 0
    }

    mtd parseStaticIf(kind: ListKind, token: TokenId)->NodeId
    {
        if not .enter()
        {
            return 0
        }

        defer .nesting -= 1
        let test = .parseCompilerExpression()
        let yes  = .parseStaticBlock(kind)
        var no: NodeId
        if .accept(.KwdElse)
        {
            let ifToken = .acceptToken(.KwdIf)
            no = ifToken != NoToken ? .parseStaticIf(kind, ifToken) : .parseStaticBlock(kind)
        }

        return .tree.addWide(.CompilerIf, token, 0, 0, test, yes, no)
    }

    mtd parseStaticSwitch(kind: ListKind, token: TokenId)->NodeId
    {
        let modifiers = .parseModifiers()
        let value     = .parseCompilerExpression()
        let open      = .index
        discard .expectToken(.SymLeftCurly, .ParserErrExpectedTokenBefore)
        let mark = .scratch.count
        while not .atEnd() and .kind != .SymRightCurly
        {
            if .kind != .KwdCase and .kind != .KwdDefault
            {
                .errorOutsideCase(open)
                discard .skipTo(false, .KwdCase, .KwdDefault, .SymRightCurly)
                if .kind != .KwdCase and .kind != .KwdDefault
                {
                    break
                }
            }

            .pushNode(.parseStaticCase(kind))
        }

        if .scratch.count == mark
        {
            .errorEmptySwitch(open)
        }

        let cases = .takeList(mark)
        discard .expectClosing(.SymRightCurly, open)
        return .add(.CompilerSwitch, token, value, cases, 0, modifiers)
    }

    mtd parseStaticCase(kind: ListKind)->NodeId
    {
        let isDefault = .kind == .KwdDefault
        let token     = .consume()
        let mark      = .scratch.count
        if not isDefault
        {
            .pushNode(.parseCompilerExpression())
            while .accept(.SymComma) and .kind != .SymColon
            {
                .pushNode(.parseCompilerExpression())
            }
        }

        let values = .takeList(mark)
        discard .expectToken(.SymColon, .ParserErrExpectedTokenBefore)
        let list = .parseListUntil(kind, .SymRightCurly, true)
        if list == 0
        {
            .errorEmptyCase(token)
        }

        var bodyKind: AstKind
        switch kind
        {
        case .TopLevel:    bodyKind = .TopLevelBlock
        case .Enumeration: bodyKind = .EnumBody
        case .Aggregate:   bodyKind = .AggregateBody
        case .Interface:   bodyKind = .InterfaceBody
        default:           bodyKind = .EmbeddedBlock
        }

        return .add(.CompilerSwitchCase, token, values, .add(bodyKind, token, list))
    }

    mtd parseGlobal()->NodeId
    {
        let token = .consume()
        var mode  = GlobalMode.None
        var name  = 0_u32
        var what: NodeId
        switch .kind
        {
        case .SymAttrStart:
            let list = .index
            mode = .Attributes
            what = .add(.AttributeList, list, .parseList(.Attributes, .SymAttrStart), 0)

        case .KwdPublic:
            mode = .Public
            discard .consume()

        case .KwdPrivate:
            mode = .Private
            discard .consume()

        case .KwdInternal:
            mode = .Internal
            discard .consume()

        case .KwdReadOnly:
            .error(.ParserErrReadonlyOutsideAggregate, .index)
            mode = .Internal
            discard .consume()

        case .KwdNamespace:
            mode = .Namespace
            discard .consume()
            name = .parseDottedName()

        case .KwdIf:
            mode = .If
            discard .consume()
            what = .parseExpression()

        case .KwdUsing:
            mode = .Using
            what = .parseUsing()

        default:

            // `export` is a word here only.
            if .kind == .Identifier and .textOf(.index) == "export"
            {
                mode = .Export
                discard .consume()
            }
            else
            {
                .error(.ParserErrUnexpectedToken, .index)
                .skipLine()
            }
        }

        return .tree.addWide(.CompilerGlobal, token, 0, 0, cast(u32, mode), name, what)
    }

    mtd parseImport()->NodeId
    {
        let token = .consume()
        let open  = .index
        discard .expectToken(.SymLeftParen, .ParserErrExpectedTokenBefore)
        let module = .expectToken(.StringLine, .ParserErrExpectedTokenBefore)
        var location, link, version = NoToken
        while .accept(.SymComma) and .kind != .SymRightParen
        {
            // These are words here only.
            let word = .textOf(.index)
            if word != "location" and word != "link" and word != "version"
            {
                .error(.ParserErrUnexpectedToken, .index)
                discard .skipTo(false, .SymComma, .SymRightParen)
                continue
            }

            discard .consume()
            discard .expectToken(.SymColon, .ParserErrExpectedTokenBefore)
            let value = .expectToken(.StringLine, .ParserErrExpectedTokenBefore)
            switch word
            {
            case "location": location = value
            case "link":     link = value
            default:         version = value
            }
        }

        discard .expectClosing(.SymRightParen, open)
        return .tree.addWide(.CompilerImport, token, 0, 0, module, location, link, version)
    }

    mtd parseInject()->NodeId
    {
        let token = .consume()
        let open  = .index
        discard .expectToken(.SymLeftParen, .ParserErrExpectedTokenBefore)
        let code = .parseExpression()
        var words, statements, names, values: Array!{u32}
        while .accept(.SymComma) and .kind != .SymRightParen
        {
            if .kind == .KwdBreak or .kind == .KwdContinue
            {
                let kind     = .kind
                let word     = .consume()
                var previous = NoToken
                for it in words where .kindAt(it) == kind
                {
                    previous = it
                }

                if previous != NoToken
                {
                    .error(.ParserErrInjectInstructionDone, word, {name: kind.spelling()})
                    .place(.ParserNoteOtherDef, previous)
                    discard .skipTo(false, .SymRightParen, .SymLeftParen)
                    continue
                }

                discard .expectToken(.SymEqual, .ParserErrExpectedTokenBefore)
                words.add(word)
                statements.add(.parseSimpleStatement())
            }
            else if .kind == .Identifier and .nextIs(.SymEqual)
            {
                names.add(.consume())
                discard .consume()
                values.add(.parseExpression())
            }
            else
            {
                .error(.ParserErrInjectInvalidInstruction, .index)
                discard .skipTo(false, .SymRightParen)
                break
            }
        }

        discard .expectClosing(.SymRightParen, open)
        let wordList      = .tree.addList(words.toSlice())
        let statementList = .tree.addList(statements.toSlice())
        let nameList      = .tree.addList(names.toSlice())
        return .tree.addWide(.CompilerInject, token, 0, 0, code, wordList, statementList, nameList, .tree.addList(values.toSlice()))
    }
}

// Names what a [[Compiler.AstKind.CompilerGlobal]] sets for its whole file.
enum GlobalMode: u8
{
    None           // Nothing, after an error
    Attributes     // `#global #[...]`
    Public         // `#global public`
    Internal       // `#global internal`
    Private        // `#global private`
    Export         // `#global export`
    Namespace      // `#global namespace A.B`
    If             // `#global if condition`
    Using          // `#global using A`
}

// The lowest [[binaryPrecedence]] of the arithmetic operators.
private const ArithmeticPrecedence = 30_s32

private func binaryPrecedence(kind: TokenKind)->s32
{
    switch kind
    {
    case .SymAsterisk, .SymSlash, .SymPercent: return 40
    case .SymPlus, .SymMinus:                  return 30
    case .SymGreaterGreater, .SymLowerLower:   return 20
    case .SymAmpersand:                        return 15
    case .SymCircumflex:                       return 12
    case .SymPipe:                             return 10
    default:                                   return -1
    }
}

// Returns whether a token that follows an operand can go on with the expression, or is an error there.
private func isOperator(kind: TokenKind)->bool
{
    switch kind
    {
    case .SymAsterisk, .SymSlash, .SymPercent, .SymPlus, .SymMinus, .SymGreaterGreater,
         .SymLowerLower, .SymAmpersand, .SymCircumflex, .SymPipe, .SymEqualEqual, .SymBangEqual,
         .SymLess, .SymLessEqual, .SymGreater, .SymGreaterEqual, .SymLessEqualGreater, .KwdIs, .KwdIn, .KwdNot,
         .KwdAnd, .KwdOr, .SymAmpersandAmpersand, .SymPipePipe, .KwdOrElse, .SymQuestion, .KwdAs:
        return true

    default: return false
    }
}

private func comparisonPrecedence(kind: TokenKind)->s32
{
    switch kind
    {
    case .SymEqualEqual, .SymBangEqual: return 5
    case .SymLess, .SymLessEqual, .SymGreater, .SymGreaterEqual, .SymLessEqualGreater, .KwdIs, .KwdIn: return 6
    default: return -1
    }
}

// Returns the delimiter that pairs with `kind`.
private func matchingDelimiter(kind: TokenKind)->TokenKind
{
    switch kind
    {
    case .SymLeftParen: return .SymRightParen
    case .SymLeftBracket, .SymAttrStart: return .SymRightBracket
    case .SymLeftCurly: return .SymRightCurly
    case .SymPipe:      return .SymPipe
    default:            return .Invalid
    }
}

// Names the family of a token in a message.
private func familyOf(kind: TokenKind)->string
{
    if kind == .Identifier
    {
        return "identifier"
    }

    if kind == .EndOfFile
    {
        return "end of file"
    }

    return kind.isSymbol() ? "symbol" : kind.isKeyword() ? "keyword" : kind.isType() ? "type" : kind.isCompiler() ? "compiler instruction" : kind.isModifier() ? "modifier" : kind.isLiteral() ? "literal" : "token"
}

private func articleOf(kind: TokenKind)->string
{
    if kind == .Identifier
    {
        return "an identifier"
    }

    if kind == .EndOfFile
    {
        return "end of file"
    }

    return kind.isSymbol() ? "a symbol" : kind.isKeyword() ? "a keyword" : kind.isType() ? "a type" : kind.isCompiler() ? "a compiler instruction" : kind.isModifier() ? "a modifier" : kind.isLiteral() ? "a literal" : "a token"
}

// Cuts a token to what a message can show of it.
private func shorten(text: string)->String
{
    const MaxLength = 40_u32
    var length = 0_u64
    var count  = 0_u32
    while length < text.count and count < MaxLength and text[length] != '\n' and text[length] != '\r'
    {
        // Never cut inside a character.
        length += 1
        while length < text.count and (text[length] & 0xC0) == 0x80
        {
            length += 1
        }

        count += 1
    }

    return length == text.count ? String.from(text) : Format.toString("% ...", text[0 until length])
}
