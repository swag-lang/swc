#global internal
#global namespace Formatting

using Core

// Stands for a piece that is absent.
const NoPiece = Swag.U32.Max

// Locates a text in the buffer of a model.
struct TextSpan
{
    start:  u32
    length: u32
}

// Tells what a piece is for, such as the parenthesis of a call or of a declaration, so that no pass
// reads the syntax tree again.
#[Swag.EnumFlags]
enum Roles: u64
{
    Zero = 0
    CallOpenParen           // `(` of a call argument list
    DeclOpenParen           // `(` of a parameter list
    DeclColon               // `:` between a declaration name and its type
    BaseClauseColon         // `:` before an underlying type
    CaseColon               // `:` after `case X` or `default`
    AssignOp                // Operator of an assign statement
    InitAssign              // `=` between a declaration and its initializer
    EnumAssign              // `=` of an enum value
    BinaryOp                // Binary, relational or logical symbol operator
    UnaryOp                 // Prefix operator
    Arrow                   // `->` of a signature
    FatArrow                // `=>` of a short body
    ControlKeyword          // `if`, `while`, `return` and their family
    BlockOpen               // `{` of a body
    BlockClose              // `}` of a body
    LiteralOpen             // `{` of an aggregate literal
    LiteralClose            // `}` of an aggregate literal
    AttrOpen                // `#[`
    AttrClose               // `]` of an attribute list
    AttrComma               // `,` directly inside an attribute list
    StmtStart               // First piece of a statement or declaration
    CaseLabel               // `case` or `default`
    ElseKeyword             // `else`
    UsingStart              // First piece of a `using` statement
    VarDeclStart            // First piece of a `var` or `let` declaration
    ConstDeclStart          // First piece of a `const` declaration
    FieldDeclStart          // First piece of a field
    EnumValueStart          // First piece of an enum value
    AssignStart             // First piece of an assign statement
    FuncDeclStart           // First piece of a function declaration
    TernaryOp               // `?` or `:` of a conditional expression
    TypeDeclStart           // First piece of a type, `impl` or namespace
    WhereKeyword            // `when` of a constraint or `where` of a clause
    LogicalOp               // `and` or `or`
    ClosureCaptureComma     // `,` of a capture list
    DestructuringClose      // `}` of an assigned destructuring pattern
    NamedArgumentColon      // `:` between a named argument and its value
    AliasDeclStart          // First piece of an `alias`
    AccessModifier          // `public` and its family before one declaration or block
    BlockModifierStart      // First modifier of a braced declaration group
    TaggedCaseColon         // `:` after the `case` of a tagged union member
    RequiredTupleComma      // The comma that makes a tuple of one value
    GenericArgsOpen         // `{` of a generic argument list
    GenericArgsClose        // `}` of a generic argument list
}

// Names the construct that a `{ ... }` body belongs to.
enum BlockKind: u8
{
    Plain
    Function
    Control
    Struct
    Enum
    Interface
    Namespace
    Impl
    Switch
}

// Describes one `{ ... }` body by its pieces.
struct Block
{
    open:      u32
    close:     u32
    head:      u32     // First piece of the owning statement or declaration
    kind:      BlockKind
    exprLevel: bool     // Embedded in an expression or a type
}

// Describes one branch of an `if` chain, or a lone `if`.
struct Branch
{
    keyword = NoPiece     // `if` or `else`
    open    = NoPiece     // `{` of a braced body
    last    = NoPiece     // Last piece of the body
    next    = NoPiece     // Next branch of the chain
}

// Refers to the branches of one `if` statement, linked in source order.
struct BranchChain
{
    statement:   u32     // First piece of the whole statement
    firstBranch: u32
    lastBranch:  u32
    count:       u32
}

// Describes the body of a function declaration or of a closure.
struct FunctionBody
{
    head  = NoPiece     // First piece of the declaration, or the `func` of the closure
    open  = NoPiece     // `{` of a braced body
    arrow = NoPiece     // `=>` of an expression body
    last  = NoPiece     // Last piece of the body
    hasReturnType: bool
    closure:       bool
}

// Describes a chain of operators by its pieces.
struct Expression
{
    first:        u32
    last:         u32
    rootOperator: u32
}

// Describes the value list of a `case`.
struct CaseValues
{
    label:     u32
    colon:     u32
    lastValue: u32
    firstItem: u32     // In `caseItems`
    count:     u32
}

// Ties a continuation line to a bracket of an earlier line, which alignment can still move.
struct HangingLine
{
    lineStart: u32
    open:      u32
    offset:    u32     // Columns between the bracket and the indent of the line
    rank:      u32     // Order among the ties of the same line
}

enum CommentKind: u8
{
    None
    Line
    Block
}

// Holds one token or one comment.
struct Piece
{
    roles:   Roles
    text:    TextSpan
    match = NoPiece     // Matching bracket
    block = NoPiece     // Block that the piece opens or closes
    depth:   u32        // Number of brackets around the piece
    kind:    TokenKind
    comment: CommentKind
    frozen:  bool     // Inside a region that asks not to be formatted
    removed: bool
}

impl Piece
{
    #[Swag.Inline]
    mtd const has(role: Roles)->bool
        where never writes => (.roles & role) != .Zero
}

// Holds what stands between two pieces.
//
// An unchanged gap gives back its source. A changed one gives line breaks and an indent, or spaces
// when it has no line break.
struct Gap
{
    source:   TextSpan
    indent:   TextSpan
    newlines: u32
    spaces:   u32
    modified: bool
    frozen:   bool
    wasBreak: bool     // Has a line break in the source
}

// Gives the column where a piece starts.
struct PieceColumn
{
    piece:  u32
    column: u32
}

// Locates consecutive pieces, both ends included.
struct PieceRange
{
    first = NoPiece
    last  = NoPiece
}

// Holds a source as pieces and gaps, which the passes edit before the text is written again.
struct Model
{
    options: Options

    pieces: Array!{Piece}
    gaps:   Array!{Gap}     // Gap before each piece, then the one after the last

    blocks:             Array!{Block}
    logicalExpressions: Array!{Expression}
    bitwiseExpressions: Array!{Expression}
    caseValues:         Array!{CaseValues}
    caseItems:          Array!{u32}
    hangingLines:       Array!{HangingLine}
    branchChains:       Array!{BranchChain}
    branches:           Array!{Branch}
    functionBodies:     Array!{FunctionBody}
    tokenToPiece:       Array!{u32}
    lineStarts:         Array!{u32}     // First piece of each line, see `collectLineStarts`

    private
    {
        text:          Array!{u8}     // The source, a run of spaces, then the texts of the passes
        sourceLength:  u32
        prefixLength:  u32          // Byte order mark
        blanks:        TextSpan     // Longest run of spaces
        eol:           string = "\n"
        newlineLimit:  u32     // Line breaks kept in a gap
        trailingLimit: u32
        leadingLimit:  u32
        stack:         Array!{u32}
        hasFrozen:     bool
    }
}

impl Model
{
    // Splits a parsed source into pieces. The texts of `options` must outlive the use of the model.
    mtd build(source: *const SourceFile, tokens: *const TokenList, options: *const Options)
        where ends .gaps
        where ends .pieces
        where ends .stack
        where ends .tokenToPiece
    {
        .options = deref options
        if options.indentStyle == .Tabs
        {
            .options.tabWidth = options.indentWidth     // A tab is one level, or each measure of a line would indent it more
        }

        .pieces.clear()
        .gaps.clear()
        .blocks.clear()
        .logicalExpressions.clear()
        .bitwiseExpressions.clear()
        .caseValues.clear()
        .caseItems.clear()
        .hangingLines.clear()
        .branchChains.clear()
        .branches.clear()
        .functionBodies.clear()

        let bytes = source.text()
        .text.clear()
        .text.reserve(bytes.count + bytes.count / 4 + 1024)
        .text.add(Swag.makeSlice(bytes.buffer, bytes.count))
        .sourceLength = cast(u32, bytes.count)
        .blanks       = {.sourceLength, 0}
        .growBlanks(256)

        .splitPieces(tokens)
        .detectEol()
        .markFrozenRegions()
        .computeBrackets()

        let limit = options.maxConsecutiveEmptyLines
        .newlineLimit  = limit == 0 or limit == Swag.U32.Max ? Swag.U32.Max : limit + 1
        .trailingLimit = options.trimTrailingNewlines == .Yes ? Math.min(.newlineLimit, 1) : .newlineLimit
        .leadingLimit  = options.trimLeadingBlankLines == .Yes ? 0 : .newlineLimit
    }

    // Finds the matching brackets and the depths again, after pieces have moved.
    mtd computeBrackets()
        where ends .stack
    {
        .stack.clear()
        for ref piece, i in .pieces
        {
            piece.depth = cast(u32, .stack.count)
            if piece.removed
            {
                continue
            }

            piece.match = NoPiece
            switch piece.kind
            {
            case .SymLeftParen, .SymLeftBracket, .SymLeftCurly, .SymAttrStart:
                .stack.add(cast(u32, i))

            case .SymRightParen, .SymRightBracket, .SymRightCurly:
                if .stack.count != 0
                {
                    let open = .stack.back()
                    if closerOf(.pieces[open].kind) == piece.kind
                    {
                        .stack.removeBack()
                        piece.match         = open
                        .pieces[open].match = cast(u32, i)
                    }
                }

                piece.depth = cast(u32, .stack.count)

            default:
                break
            }
        }
    }

    // Appends a body, unless one already starts at the same brace.
    mtd addBlock(block: Block)
        where ends .blocks
    {
        if .pieces[block.open].block != NoPiece
        {
            return
        }

        let index = cast(u32, .blocks.count)
        .pieces[block.open].block  = index
        .pieces[block.close].block = index
        .blocks.add(block)
    }

    // Returns the block that the brace `piece` opens, or null.
    mtd const blockOfOpen(piece: u32)->maybe *const Block
    {
        let index = .pieces[piece].block
        return index != NoPiece and .blocks[index].open == piece ? ref .blocks[index] : null
    }

    // Returns the block that the brace `piece` closes, or null.
    mtd const blockOfClose(piece: u32)->maybe *const Block
    {
        let index = .pieces[piece].block
        return index != NoPiece and .blocks[index].close == piece ? ref .blocks[index] : null
    }
}

// Texts.
impl Model
{
    // Returns the text of a span, valid until a text is added.
    #[Swag.Inline]
    mtd const view(span: TextSpan)->string
        where result from .text
    {
        let first = cast(u64, span.start)
        return cast(string, .text.toSlice()[first until first + span.length])
    }

    // Returns the text of a piece, valid until a text is added.
    #[Swag.Inline]
    mtd const textOf(piece: u32)->string
        where result from .text
            => .view(.pieces[piece].text)

    // Returns whether a piece has the text `text`.
    mtd const isText(piece: u32, text: string)->bool => .textOf(piece) == text

    // Returns the first line ending of the source.
    mtd const lineEnding()->string
        where result from nothing => .eol

    // Returns the byte at `index` of a span.
    #[Swag.Inline]
    mtd const byteAt(span: TextSpan, index: u32)->u8 => .text[span.start + index]

    // Adds text from outside the buffer. Use `appendSpan` for text already in the buffer.
    mtd addText(text: string)->TextSpan
        where ends .text
    {
        let start = .textEnd()
        .text.add(cast([..] const u8, text))
        return {start, cast(u32, text.count)}
    }

    // Appends a copy of the text already in the buffer at `span`.
    mtd appendSpan(span: TextSpan)
        where ends .text
    {
        if not span.length
        {
            return
        }

        let first = cast(u64, span.start)
        var copy: Array!{u8}
        copy.add(.text.toSlice()[first until first + span.length])
        .text.add(copy.toSlice())
    }

    // Returns the end of the buffer, where the next text starts.
    mtd const textEnd()->u32 => cast(u32, .text.count)

    // Adds one byte to the text being made at the end of the buffer.
    #[Swag.Inline]
    mtd addByte(byte: u8)
        where ends .text
    {
        .text.add(byte)
    }

    // Returns the text added since the end of the buffer was `start`.
    mtd const textSince(start: u32)->TextSpan => {start, .textEnd() - start}

    // Returns a text of `count` spaces.
    mtd spaces(count: u32)->TextSpan
    {
        if count > .blanks.length
        {
            .growBlanks(count * 2)
        }

        return {.blanks.start, count}
    }

    // Returns a text of `count` tabs, then of `spaces` spaces.
    mtd tabs(count: u32, spaces = 0_u32)->TextSpan
    {
        let start = .textEnd()
        for _ in count
        {
            .text.add('\t')
        }

        for _ in spaces
        {
            .text.add(' ')
        }

        return .textSince(start)
    }

    mtd replaceText(piece: u32, text: string)
        where ends .text
    {
        .pieces[piece].text = .addText(text)
    }

    // Returns the columns that a text takes when it starts at `column`.
    mtd const columnsOf(text: string, column = 0_u32)->u32 => textColumns(text, .options.tabWidth, column)
}

// Moves from piece to piece.
impl Model
{
    #[Swag.Inline]
    mtd const count()->u32 => cast(u32, .pieces.count)

    // Returns the piece before `piece` that is still there, or `NoPiece`.
    mtd const previous(piece: u32)->u32
        where never writes
    {
        var i = piece != NoPiece ? piece : 0_u32
        while i != 0
        {
            i -= 1
            if not .pieces[i].removed
            {
                return i
            }
        }

        return NoPiece
    }

    // Returns the piece after `piece` that is still there, or `NoPiece`.
    mtd const next(piece: u32)->u32
    {
        if piece != NoPiece
        {
            for i in piece + 1 until .count() where not .pieces[i].removed
            {
                return i
            }
        }

        return NoPiece
    }

    // Returns the token before `piece`, or `NoPiece`.
    mtd const previousCode(piece: u32)->u32
    {
        var i = .previous(piece)
        while i != NoPiece and .pieces[i].comment != .None
        {
            i = .previous(i)
        }

        return i
    }

    // Returns the token after `piece`, or `NoPiece`.
    mtd const nextCode(piece: u32)->u32
    {
        var i = .next(piece)
        while i != NoPiece and .pieces[i].comment != .None
        {
            i = .next(i)
        }

        return i
    }

    // Returns the first piece of the line that holds `piece`.
    mtd const lineStartOf(piece: u32)->u32
    {
        var i = piece
        while not .hasBreak(i)
        {
            let previous = .previous(i)
            if previous == NoPiece
            {
                break
            }

            i = previous
        }

        return i
    }

    // Returns the last piece of the line that holds `piece`.
    mtd const lineEndOf(piece: u32)->u32
    {
        var last = piece
        for
        {
            let next = .next(last)
            if next == NoPiece or .hasBreak(next)
            {
                return last
            }

            last = next
        }
    }

    // Stores the first piece of each line in `lineStarts`.
    mtd collectLineStarts()
        where ends .lineStarts
    {
        .lineStarts.clear()
        for i in .count() where not .pieces[i].removed
        {
            if .lineStarts.count == 0 or .hasBreak(i)
            {
                .lineStarts.add(i)
            }
        }
    }
}

// Reads and edits gaps.
impl Model
{
    // Returns the number of line breaks before `piece`, as they will be written.
    #[Swag.Inline]
    mtd const breaksBefore(piece: u32)->u32 => Math.min(.gaps[piece].newlines, .limitOf(piece))

    // Returns whether `piece` starts a line.
    #[Swag.Inline]
    mtd const hasBreak(piece: u32)->bool => .breaksBefore(piece) != 0

    // Returns whether `piece` is the first of its line.
    mtd const hasStart(piece: u32)->bool => .hasBreak(piece) or .previous(piece) == NoPiece

    // Returns the width of the gap before `piece` when it stays on one line.
    mtd const gapColumns(piece: u32)->u32
    {
        let gap = ref .gaps[piece]
        return gap.modified ? gap.spaces : .columnsOf(.view(gap.source))
    }

    #[Swag.Inline]
    mtd const canEditGap(piece: u32)->bool => not .gaps[piece].frozen and .canEditPiece(piece)

    #[Swag.Inline]
    mtd const canEditPiece(piece: u32)->bool => not .pieces[piece].frozen and not .pieces[piece].removed

    // Returns whether nothing in a range is frozen.
    mtd const canEditRange(first, last: u32)->bool
    {
        if not .hasFrozen
        {
            return true
        }

        for i in first until (last < .count() ? last + 1 : .count())
        {
            if .pieces[i].frozen or .gaps[i].frozen
            {
                return false
            }
        }

        return true
    }

    // Puts `piece` on the same line as the previous one.
    mtd setSpaces(piece, spaces: u32)
    {
        let gap = ref .gaps[piece]
        gap.modified = true
        gap.newlines = 0
        gap.spaces   = spaces
        gap.indent   = {}
    }

    // Makes `piece` start a line, after `newlines` line breaks.
    mtd setBreak(piece, newlines: u32, indent: TextSpan)
    {
        let gap = ref .gaps[piece]
        gap.modified = true
        gap.newlines = newlines
        gap.spaces   = 0
        gap.indent   = indent
    }

    // Returns the indent of the line that holds `piece`.
    mtd const indentOf(piece: u32)->TextSpan
    {
        let start = .lineStartOf(piece)
        let gap   = ref .gaps[start]
        if gap.modified
        {
            return gap.indent
        }

        var first = gap.source.length
        while first != 0 and not isEolByte(.text[gap.source.start + first - 1])
        {
            first -= 1
        }

        if first == 0 and start != 0
        {
            return {}
        }

        return {gap.source.start + first, gap.source.length - first}
    }

    // Returns the columns of the indent of the line that holds `piece`.
    mtd const indentColumns(piece: u32)->u32 => .columnsOf(.view(.indentOf(piece)))

    // Returns `indent` one level deeper.
    mtd deeper(indent: TextSpan)->TextSpan
    {
        let style = .options.indentStyle
        let width = Math.max(.options.indentWidth, 1)
        if style != .Tabs and .isBlankRun(indent)
        {
            return .spaces(indent.length + width)
        }

        let useTab = style == .Tabs or (style == .Preserve and Utf8.contains(.view(indent), '\t'_u8))
        let start  = .textEnd()
        .text.reserve(.text.count + indent.length + width)
        .text.add(Swag.makeSlice(.view(indent).buffer, indent.length))
        for _ in useTab ? 1 : width
        {
            .text.add(useTab ? '\t'_u8 : ' '_u8)
        }

        return .textSince(start)
    }

    // Returns the indent that reaches a column.
    mtd indentTo(column: u32)->TextSpan
    {
        if .options.indentStyle != .Tabs
        {
            return .spaces(column)
        }

        let width = Math.max(.options.indentWidth, 1)
        return .tabs(column / width, column % width)
    }

    // Ties the indent of a line to a piece of an earlier line.
    mtd addHangingLine(line, open, offset: u32)
        where ends .hangingLines
    {
        .hangingLines.add(HangingLine{line, open, offset, cast(u32, .hangingLines.count)})
    }

    // Puts the ties in the order of their lines. The last tie of a line wins.
    mtd sortHangingLines()
    {
        .hangingLines.sort(func||(a, b)
        {
            return a.lineStart != b.lineStart ? a.lineStart <=> b.lineStart : a.rank <=> b.rank
        })
    }

    // Returns the column of a piece on its line.
    mtd const columnOf(piece: u32)->u32
    {
        var i      = .lineStartOf(piece)
        var column = .indentColumns(i)
        while i != piece
        {
            column += .columnsOf(.textOf(i), column)
            i      = .next(i)
            column += .gapColumns(i)
        }

        return column
    }

    // Returns the column after the last piece of the line that starts at `lineStart`, and stores the
    // column of each of its pieces.
    mtd const lineColumns(lineStart: u32, result: maybe *Array!{PieceColumn} = null)->u32
        where ends result
    {
        if result
        {
            result.clear()
        }

        var column = .indentColumns(lineStart)
        var piece  = lineStart
        for
        {
            if result
            {
                result.add(PieceColumn{piece, column})
            }

            column += .columnsOf(.textOf(piece), column)
            let next = .next(piece)
            if next == NoPiece or .hasBreak(next)
            {
                return column
            }

            column += .gapColumns(next)
            piece  = next
        }
    }

    // Returns whether a text holds spaces only.
    private mtd const isBlankRun(span: TextSpan)->bool
    {
        if span.start >= .blanks.start and span.start + span.length <= .blanks.start + .blanks.length
        {
            return true
        }

        for i in span.length
        {
            if .text[span.start + i] != ' '
            {
                return false
            }
        }

        return true
    }

    #[Swag.Inline]
    private mtd const limitOf(gap: u32)->u32
    {
        if gap == 0
        {
            return .leadingLimit
        }

        return gap + 1 == .gaps.count ? .trailingLimit : .newlineLimit
    }
}

private impl Model
{
    mtd splitPieces(tokens: *const TokenList)
    {
        let count = tokens.items.count
        .tokenToPiece.clear()
        .tokenToPiece.growResize(count)
        .pieces.reserve(count)
        .gaps.reserve(count + 1)

        // The mark is three bytes when there is one, since the source was accepted.
        .prefixLength = .sourceLength >= 3 and .text[0] == 0xEF and .text[1] == 0xBB and .text[2] == 0xBF ? 3 : 0
        var at = .prefixLength
        for ref token, i in tokens.items
        {
            at = .splitTrivia(at, token.start)
            if token.kind == .EndOfFile
            {
                .tokenToPiece[i] = NoPiece
                break
            }

            let length = tokens.lengthOf(cast(u32, i))
            .tokenToPiece[i] = .count()
            .pieces.add(Piece{text: {token.start, length}, kind: token.kind})
            at = token.start + length
        }
    }

    // Adds the comments between two tokens and the gaps around them. Returns the end.
    mtd splitTrivia(first, end: u32)->u32
    {
        var at       = first
        var gap      = first
        var newlines = 0_u32
        while at < end
        {
            let c = .text[at]
            if c == '/' and at + 1 < end
            {
                .addGap(gap, at, newlines)
                let isLine = .text[at + 1] == '/'
                let stop   = isLine ? .endOfLineComment(at, end) : .endOfBlockComment(at, end)
                .pieces.add(Piece{text: {at, stop - at}, kind: .Invalid, comment: isLine ? CommentKind.Line : CommentKind.Block})
                at       = stop
                gap      = stop
                newlines = 0
                continue
            }

            if c == '\n' or (c == '\r' and (at + 1 == end or .text[at + 1] != '\n'))
            {
                newlines += 1
            }

            at += 1
        }

        .addGap(gap, end, newlines)
        return end
    }

    mtd addGap(first, end, newlines: u32) { .gaps.add(Gap{source: {first, end - first}, newlines: newlines, wasBreak: newlines != 0}) }

    mtd const endOfLineComment(first, end: u32)->u32
    {
        var at = first
        while at < end and not isEolByte(.text[at])
        {
            at += 1
        }

        return at
    }

    mtd const endOfBlockComment(first, end: u32)->u32
    {
        var at    = first + 2
        var depth = 1_u32
        while at + 1 < end
        {
            if .text[at] == '/' and .text[at + 1] == '*'
            {
                depth += 1
                at    += 2
            }
            else if .text[at] == '*' and .text[at + 1] == '/'
            {
                depth -= 1
                at    += 2
                if depth == 0
                {
                    return at
                }
            }
            else
            {
                at += 1
            }
        }

        return end
    }

    mtd detectEol()
    {
        .eol = "\n"
        for i in .sourceLength
        {
            if .text[i] == '\n'
            {
                return
            }

            if .text[i] == '\r'
            {
                .eol = i + 1 < .sourceLength and .text[i + 1] == '\n' ? "\r\n" : "\r"
                return
            }
        }
    }

    mtd markFrozenRegions()
    {
        let off = .options.formatOffComment
        let on  = .options.formatOnComment
        .hasFrozen = false
        if off.count == 0
        {
            return
        }

        var enabled = true
        for ref piece, i in .pieces
        {
            if enabled
            {
                if piece.comment != .None and Utf8.contains(.view(piece.text), off)
                {
                    enabled = false
                }

                continue
            }

            // The gap before the last comment of the region keeps its source; the comment does not.
            .hasFrozen      = true
            .gaps[i].frozen = true
            if piece.comment != .None and on.count != 0 and Utf8.contains(.view(piece.text), on)
            {
                enabled = true
                continue
            }

            piece.frozen = true
        }

        if not enabled
        {
            .hasFrozen = true
            .gaps.backPtr().frozen = true
        }
    }

    mtd growBlanks(count: u32)
    {
        .blanks = {.textEnd(), count}
        .text.resize(.text.count + count)
        Memory.set(.text.storage() + .blanks.start, ' ', count)
    }
}

// Returns the columns that `text` takes when it starts at `column`.
private func textColumns(text: string, tabWidth: u32, column = 0_u32)->u32
{
    let width = Math.max(tabWidth, 1)
    var end   = column
    for i in text.count
    {
        let c = text[i]
        if c == '\t'
        {
            end = (end / width + 1) * width
        }
        else if (c & 0xC0) != 0x80
        {
            end += 1
        }
    }

    return end - column
}

private func closerOf(open: TokenKind)->TokenKind
{
    switch open
    {
    case .SymLeftParen: return .SymRightParen
    case .SymLeftCurly: return .SymRightCurly
    default: return .SymRightBracket
    }
}
