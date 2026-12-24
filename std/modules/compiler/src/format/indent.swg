#global internal
#global namespace Formatting

using Core

// Stands for a column that is not known.
private const NoColumn = Swag.U32.Max

private struct OpenBracket
{
    piece:   u32
    column:  u32
    item:    u32     // Column of the item on the line of the bracket, or `NoColumn`
    operand: u32     // Same, or else the column of the first line after it
}

private struct OpenBlock
{
    index:    u32
    isInCase: bool     // A label of this `switch` was met
}

// Holds a comment alone on its line, with the indent it has as content of its block.
private struct PendingComment
{
    line:   u32
    column: u32
}

// Gives the column of a continuation line and the piece it follows, if any.
private struct Anchor
{
    column:      u32
    piece = NoPiece
    pieceColumn: u32
}

// Indents the lines from top to bottom.
private struct Indenter
{
    model:    *Model
    blocks:   Array!{OpenBlock}
    brackets: Array!{OpenBracket}
    comments: Array!{PendingComment}     // Comments that wait for the indent of the next line
    columns:  Array!{PieceColumn}        // Pieces of the current line

    scanned:            u32     // First piece whose block is not entered yet
    codeColumn:         u32     // Indent of the last line of code
    statementOldColumn: u32     // Indent of the last statement in the source
    statementColumn:    u32
    operandColumn = NoColumn     // First operand of the last statement
    operandPiece  = NoPiece
    isAfterOperator:    bool     // The previous line ends with an operator
    isStatementCase:    bool     // The last statement is a `case`
}

// Gives each line the indent of its place in the source.
func arrangeIndents(model: *Model)
    where ends model.lineStarts
{
    if model.options.indentStyle == .Preserve
    {
        return
    }

    var indenter = Indenter{model}
    model.collectLineStarts()
    for line in model.lineStarts
    {
        indenter.indentLine(line)
    }

    indenter.flushComments(indenter.codeColumn, endsBlock: true)
}

private impl Indenter
{
    mtd indentLine(line: u32)
    {
        .updateBlocks(line)
        let piece      = ref .model.pieces[line]
        let isEditable = .model.hasBreak(line) and .model.canEditGap(line)
        if piece.comment != .None
        {
            let next = .model.next(line)
            if next == NoPiece or .model.hasBreak(next)
            {
                if isEditable
                {
                    .comments.add(PendingComment{line, .statementColumnOf(line, piece)})
                }

                return
            }
        }

        const Starts = Roles.StmtStart |
                       Roles.CaseLabel |
                       Roles.AttrOpen |
                       Roles.ElseKeyword |
                       Roles.EnumValueStart |
                       Roles.FieldDeclStart |
                       Roles.BlockOpen |
                       Roles.BlockClose |
                       Roles.DestructuringClose |
                       Roles.WhereKeyword
        let isStatement = piece.has(Starts)
        let isAnchor    = isStatement and piece.kind != .KwdElse and not piece.has(.DestructuringClose)
        let old         = .model.indentColumns(line)
        var column      = 0_u32
        if isStatement
        {
            column = .statementColumnOf(line, piece)
            if piece.has(.AttrOpen) and .model.options.indentAttributes == .No
            {
                column = old
            }

            if isAnchor
            {
                .statementOldColumn = old
                .statementColumn    = column
            }
        }
        else
        {
            let anchor = .continuationOf(line, old)
            column = anchor.column
            for comment in .comments
            {
                .addHangingLine(comment.line, anchor)
            }

            .addHangingLine(line, anchor)

            // The first line after a bracket that ends its line is the operand of the others.
            if .brackets.count != 0 and .brackets.backPtr().operand == NoColumn
            {
                .brackets.backPtr().operand = column
            }
        }

        .flushComments(column, isStatement and piece.has(.BlockClose))
        .codeColumn = column
        if isEditable and column != old
        {
            .setIndent(line, column)
        }

        discard .model.lineColumns(line, ref .columns)
        if isAnchor
        {
            .findOperand(line)
        }

        .isAfterOperator = .model.pieces[.columns.back().piece].has(Roles.BinaryOp | Roles.TernaryOp)
        .trackBrackets()
    }

    // Enters the blocks that open before a line, then leaves the ones that close before it.
    mtd updateBlocks(line: u32)
    {
        for i in .scanned until line
        {
            let block = .model.blockOfOpen(i)
            if block
            {
                .blocks.add(OpenBlock{.model.pieces[i].block, false})
            }
        }

        .scanned = line
        while .blocks.count != 0 and .model.blocks[.blocks.back().index].close < line
        {
            .blocks.removeBack()
        }
    }

    // Returns the indent of a line that starts a statement or belongs to the frame of a block.
    mtd statementColumnOf(line: u32, piece: *const Piece)->u32
    {
        let options = ref .model.options
        var depth   = 0_u32
        for ref entry in .blocks
        {
            let block = ref .model.blocks[entry.index]
            if block.close == line
            {
                continue
            }

            if block.kind != .Switch
            {
                depth += .depthOf(block)
                continue
            }

            // The body of a case is one level deeper than the labels.
            let isLabel = piece.has(.CaseLabel) and piece.depth == .model.pieces[block.open].depth + 1
            depth += options.indentCaseLabels != .No ? 1 : 0
            depth += entry.isInCase and not isLabel and options.indentCaseBlocks != .No ? 1 : 0
            entry.isInCase = entry.isInCase or isLabel
        }

        // A constraint, with the braces of its block, is one level under its declaration.
        if piece.has(.WhereKeyword) or (piece.block != NoPiece and .isConstraint(ref .model.blocks[piece.block]))
        {
            depth += 1
        }

        return depth * Math.max(options.indentWidth, 1)
    }

    mtd const isConstraint(block: *const Block)->bool => .model.pieces[block.head].has(.WhereKeyword)

    // Returns the number of levels that a block adds to its content.
    mtd const depthOf(block: *const Block)->u32
    {
        if .isConstraint(block)
        {
            return 2
        }

        var isIndented = Toggle.Yes
        switch block.kind
        {
        case .Namespace: isIndented = .model.options.indentNamespaceBody
        case .Impl:      isIndented = .model.options.indentImplBody
        case .Struct:    isIndented = .model.options.indentStructBody
        case .Enum:      isIndented = .model.options.indentEnumBody
        case .Interface, .Function, .Control, .Plain, .Switch: break
        }

        return isIndented == .No ? 0 : 1
    }

    // Returns the column of a line that continues a statement and had the indent `old`.
    mtd const continuationOf(line, old: u32)->Anchor
    {
        let options      = ref .model.options
        let hasBrackets  = .brackets.count != 0
        let continuation = Math.max(options.continuationIndentWidth, 1)
        if options.alignAfterOpenBracket == .Yes and hasBrackets
        {
            let bracket = .brackets.back()
            if bracket.item != NoColumn
            {
                return {bracket.item, bracket.piece, bracket.column}
            }
        }

        // An operand goes under the first one of its bracket, or else of its statement.
        if options.alignOperands == .Yes and (.isAfterOperator or .model.pieces[line].has(Roles.BinaryOp | Roles.TernaryOp))
        {
            if hasBrackets
            {
                let bracket = .brackets.back()
                if bracket.operand != NoColumn
                {
                    return {bracket.operand, bracket.piece, bracket.column}
                }
            }
            else if .operandColumn != NoColumn
            {
                return {.operandColumn, .operandPiece, .operandColumn}
            }
        }

        if options.indentInsideParens == .Yes and hasBrackets
        {
            return {column: .statementColumn + cast(u32, .brackets.count) * continuation}
        }

        if .isStatementCase and not hasBrackets and .operandColumn != NoColumn
        {
            return {.operandColumn, .operandPiece, .operandColumn}
        }

        // Inside brackets, the lines keep their shift from the statement, so that tables keep theirs.
        if old > .statementOldColumn and hasBrackets
        {
            return {column: .statementColumn + old - .statementOldColumn}
        }

        return {column: .statementColumn + continuation}
    }

    // Finds what the next lines of the statement line up with.
    mtd findOperand(line: u32)
    {
        .operandColumn   = NoColumn
        .operandPiece    = NoPiece
        .isStatementCase = .model.pieces[line].has(.CaseLabel)
        if .isStatementCase
        {
            .takeOperand(1)
            return
        }

        // A `=>` counts before the `=` of a default parameter value.
        let depth = .model.pieces[line].depth
        for item, i in .columns
        {
            if .model.pieces[item.piece].depth == depth and .model.pieces[item.piece].has(.FatArrow)
            {
                .takeOperand(i + 1)
                return
            }
        }

        for item, i in .columns
        {
            if .model.pieces[item.piece].depth == depth and .model.pieces[item.piece].has(Roles.AssignOp | Roles.InitAssign | Roles.EnumAssign)
            {
                .takeOperand(i + 1)
                return
            }
        }

        .takeOperand(.model.pieces[line].has(Roles.ControlKeyword | Roles.WhereKeyword) ? 1 : 0)
    }

    mtd takeOperand(index: u64)
    {
        if index < .columns.count
        {
            .operandColumn = .columns[index].column
            .operandPiece  = .columns[index].piece
        }
    }

    // Enters and leaves the brackets of the current line.
    mtd trackBrackets()
    {
        for item, i in .columns
        {
            let piece = ref .model.pieces[item.piece]
            if piece.kind == .SymLeftParen or piece.kind == .SymLeftBracket or piece.has(.LiteralOpen)
            {
                let next = i + 1 < .columns.count ? .columns[i + 1].column : NoColumn
                .brackets.add(OpenBracket{item.piece, item.column, next, next})
            }
            else if piece.kind == .SymRightParen or
                    piece.kind == .SymRightBracket or
                    piece.has(.LiteralClose)
            {
                if .brackets.count != 0
                {
                    .brackets.removeBack()
                }
            }
        }
    }

    // Indents the comments that wait: like the next line, or as content of the block that ends there.
    mtd flushComments(column: u32, endsBlock: bool)
    {
        for comment in .comments
        {
            let wanted = endsBlock ? comment.column : column
            if .model.indentColumns(comment.line) != wanted
            {
                .setIndent(comment.line, wanted)
            }
        }

        .comments.clear()
    }

    mtd setIndent(line, column: u32) { .model.setBreak(line, .model.breaksBefore(line), .model.indentTo(column)) }

    // Lets alignment move the line with the piece it follows.
    mtd addHangingLine(line: u32, anchor: Anchor)
    {
        if anchor.piece != NoPiece and anchor.column >= anchor.pieceColumn
        {
            .model.addHangingLine(line, anchor.piece, anchor.column - anchor.pieceColumn)
        }
    }
}
