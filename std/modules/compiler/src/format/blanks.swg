#global internal
#global #[Swag.StrictSafety]
#global namespace Formatting

using Core

// Adds and removes the blank lines between statements.
func arrangeBlanks(model: *Model)
    where ends model.lineStarts
{
    model.collectLineStarts()
    blankAfterBraces(model)
    blankAfterHeader(model, .CompilerGlobal, model.options.blankLineAfterGlobalBlock)
    blankAfterHeader(model, .KwdUsing, model.options.blankLineAfterUsingBlock)
    blankBeforeDefinitions(model)
    blankBeforeComments(model)
    blankAtBlockEdges(model)
    blankAroundAccessBlocks(model)
}

// Adds and removes the blank lines between the arms of the switches. The arms must have their final
// height.
func arrangeCaseBlanks(model: *Model)
{
    let style = model.options.blankLineBetweenCases
    if style == .Preserve
    {
        return
    }

    var labels: Array!{u32}
    for ref block in model.blocks where block.kind == .Switch
    {
        labels.clear()
        let depth = model.pieces[block.open].depth + 1
        for i in block.open + 1 until block.close
        {
            let piece = ref model.pieces[i]
            if piece.has(.CaseLabel) and
               piece.depth == depth and
               not piece.removed and
               model.hasStart(i)
            {
                labels.add(i)
            }
        }

        for i in 1 until Math.max(labels.count, 1)
        {
            let target   = groupStartOf(model, labels[i])
            let previous = model.previous(target)
            if previous == NoPiece or model.pieces[previous].kind == .SymLeftCurly
            {
                continue
            }

            var isWanted = style == .Always
            if style == .MultiLine
            {
                // A comment that introduces several cases keeps the blank line it has.
                let after    = i + 1 < labels.count ? groupStartOf(model, labels[i + 1]) : block.close
                let isHeader = target != labels[i] and
                               model.pieces[target].comment != .None and
                               model.breaksBefore(target) > 1
                isWanted = isHeader or
                           not isOneLine(model, labels[i - 1], previous) or
                           not isOneLine(model, labels[i], model.previous(after))
            }

            setBreaks(model, target, isWanted ? 2 : 1, isExact: not isWanted)
        }
    }
}

// Changes the number of line breaks before a piece that starts a line, and keeps its indent.
//
// Unless `isExact`, more line breaks than asked stay.
private func setBreaks(model: *Model, piece, count: u32, isExact: bool)
{
    let current = model.breaksBefore(piece)
    if current == 0 or
       current == count or
       (not isExact and current > count) or
       not model.canEditGap(piece)
    {
        return
    }

    model.setBreak(piece, count, model.indentOf(piece))
}

private func applyStyle(model: *Model, piece: u32, style: BlankLineStyle)
{
    switch style
    {
    case .Preserve: break
    case .Never:    setBreaks(model, piece, 1, isExact: true)
    case .Always:   setBreaks(model, piece, 2, isExact: false)
    }
}

// Returns whether comments, if any, then `else` follow. The comments belong to that branch.
private func leadsToElse(model: *const Model, piece: u32)->bool
{
    let code = model.pieces[piece].comment != .None ? model.nextCode(piece) : piece
    return code != NoPiece and model.pieces[code].has(.ElseKeyword)
}

private func spansLines(model: *const Model, block: *const Block)->bool
{
    return not isOneLine(model, block.open, block.close)
}

// Places the blank line after the first run of `#global` or `using` lines of the file.
private func blankAfterHeader(model: *Model, keyword: TokenKind, style: BlankLineStyle)
{
    if style == .Preserve
    {
        return
    }

    var isFound = false
    for line in model.lineStarts
    {
        let piece = ref model.pieces[line]
        if piece.comment != .None
        {
            if isFound
            {
                return
            }

            continue
        }

        let isKeyword = keyword == .KwdUsing ? piece.has(.UsingStart) : piece.kind == keyword
        if isKeyword and piece.depth == 0
        {
            isFound = true
        }
        else if isFound
        {
            applyStyle(model, line, style)
            return
        }
        else if keyword != .KwdUsing or piece.kind != .CompilerGlobal
        {
            return
        }
    }
}

// Returns the first line of a declaration with the attributes and the comments attached to it.
private func groupStartOf(model: *const Model, line: u32)->u32
{
    var start = line
    while model.breaksBefore(start) == 1
    {
        let previous = model.previous(start)
        if previous == NoPiece
        {
            break
        }

        let first     = model.lineStartOf(previous)
        let isComment = first == previous and model.pieces[first].comment != .None
        if not isComment and not model.pieces[first].has(.AttrOpen)
        {
            break
        }

        start = first
    }

    return start
}

private func blankBeforeDefinitions(model: *Model)
{
    for ref block in model.blocks where not block.exprLevel
    {
        var style = BlankLineStyle.Preserve
        switch block.kind
        {
        case .Function: style = model.options.blankLineBeforeFunctionDefinition
        case .Struct, .Enum, .Interface, .Impl, .Namespace: style = model.options.blankLineBeforeTypeDefinition
        case .Plain, .Control, .Switch: break
        }

        if style == .Preserve or not spansLines(model, block)
        {
            continue
        }

        let target   = groupStartOf(model, model.lineStartOf(block.head))
        let previous = model.previous(target)
        if previous != NoPiece and model.pieces[previous].kind != .SymLeftCurly
        {
            applyStyle(model, target, style)
        }
    }
}

// Separates a comment from the code before it, when it introduces a statement or ends a block.
private func blankBeforeComments(model: *Model)
{
    let style = model.options.blankLineBeforeCommentBlock
    if style == .Preserve
    {
        return
    }

    const Starts = Roles.StmtStart |
                   Roles.CaseLabel |
                   Roles.FieldDeclStart |
                   Roles.EnumValueStart |
                   Roles.AttrOpen |
                   Roles.UsingStart |
                   Roles.FuncDeclStart |
                   Roles.TypeDeclStart
    for line in model.lineStarts where model.pieces[line].comment != .None
    {
        let previous = model.previous(line)
        if previous == NoPiece or
           model.pieces[previous].comment != .None or
           model.pieces[previous].kind == .SymLeftCurly
        {
            continue
        }

        let code = model.nextCode(line)
        if code == NoPiece or model.pieces[model.lineStartOf(previous)].has(.AttrOpen)
        {
            continue
        }

        if model.pieces[code].has(.ElseKeyword)
        {
            applyStyle(model, line, .Never)
        }
        else if model.pieces[code].kind == .SymRightCurly or model.pieces[code].has(Starts)
        {
            applyStyle(model, line, style)
        }
    }
}

private func blankAtBlockEdges(model: *Model)
{
    let after  = model.options.blankLineAfterOpeningBrace
    let before = model.options.blankLineBeforeClosingBrace
    if after == .Preserve and before == .Preserve
    {
        return
    }

    for ref block in model.blocks where spansLines(model, block)
    {
        let first = model.next(block.open)
        if first < block.close
        {
            applyStyle(model, first, after)
        }

        applyStyle(model, block.close, before)
    }
}

// Separates a brace alone on its line from the next statement.
private func blankAfterBraces(model: *Model)
{
    let style = model.options.blankLineAfterStandaloneClosingBrace
    if style == .Preserve
    {
        return
    }

    const Starts = Roles.StmtStart |
                   Roles.FieldDeclStart |
                   Roles.EnumValueStart |
                   Roles.AttrOpen |
                   Roles.UsingStart |
                   Roles.FuncDeclStart |
                   Roles.TypeDeclStart
    for ref block in model.blocks where not block.exprLevel or block.kind == .Function
    {
        let next = model.next(block.close)
        if next == NoPiece or
           not model.hasBreak(next) or
           not model.hasStart(block.close) or
           not spansLines(model, block)
        {
            continue
        }

        if (model.pieces[next].comment != .None or model.pieces[next].has(Starts)) and not leadsToElse(model, next)
        {
            applyStyle(model, next, style)
        }
    }
}

private func blankAroundAccessBlocks(model: *Model)
{
    let before = model.options.blankLineBeforeAccessBlock
    let after  = model.options.blankLineAfterAccessBlock
    for ref block in model.blocks where model.pieces[block.head].has(.BlockModifierStart)
    {
        let target   = groupStartOf(model, block.head)
        let previous = model.previous(target)
        if previous != NoPiece and (model.pieces[previous].kind != .SymLeftCurly or before == .Never)
        {
            applyStyle(model, target, before)
        }

        let next = model.next(block.close)
        if next != NoPiece and (model.pieces[next].kind != .SymRightCurly or after == .Never)
        {
            applyStyle(model, next, after)
        }
    }
}
