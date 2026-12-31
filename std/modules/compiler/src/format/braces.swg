#global #[Swag.StrictSafety]
#global internal
#global namespace Formatting

using Core

// Tells how a group of related bodies is to be written.
private enum GroupLayout: u8
{
    None
    Split
    Join
}

// Puts the short bodies on one line, or splits them, as the options ask.
func arrangeShortBlocks(model: *Model)
    where ends model.text
{
    var layouts: Array!{GroupLayout}
    findGroupLayouts(model, ref layouts)
    for ref block, i in model.blocks where model.canEditRange(block.open, block.close)
    {
        if model.next(block.open) == block.close
        {
            continue
        }

        let isOneLine = isOneLine(model, block.open, block.close)
        if layouts[i] != .None
        {
            if layouts[i] == .Split and isOneLine
            {
                splitBlock(model, block)
            }
            else if layouts[i] == .Join and not isOneLine
            {
                joinBlock(model, block)
            }

            continue
        }

        var style = shortStyleOf(model, block)
        if style == .Source
        {
            style = wasOneLine(model, block) ? ShortBlockStyle.Always : ShortBlockStyle.Never
        }

        switch style
        {
        case .Never, .Empty:
            if isOneLine
            {
                splitBlock(model, block)
            }

        case .Inline, .Always:
            if not isOneLine
            {
                joinBlock(model, block)
            }

        case .Preserve, .Source:
            break
        }
    }
}

// Places the braces of the bodies that span several lines, then what follows them.
func arrangeBraces(model: *Model)
    where ends model.text
{
    for ref block in model.blocks where model.canEditRange(block.open, block.close)
    {
        if model.next(block.open) == block.close and model.options.compactEmptyBraces != .Preserve
        {
            if model.options.compactEmptyBraces == .Yes
            {
                joinEmptyBlock(model, block)
            }

            continue
        }

        // Without a policy, a body inside an expression belongs to the layout of its list.
        if isOneLine(model, block.open, block.close) or (block.exprLevel and shortStyleOf(model, block) == .Preserve)
        {
            continue
        }

        if model.options.braceStyle != .Preserve
        {
            placeOpenBrace(model, block)
            isolateBraces(model, block)
        }
    }

    placeElse(model)
    placeWhere(model)
}

// Returns the option that tells whether a body can stand on one line.
private func shortStyleOf(model: *const Model, block: *const Block)->ShortBlockStyle
{
    let options = ref model.options
    if block.exprLevel
    {
        if block.kind == .Function
        {
            return options.allowShortClosuresOnSingleLine
        }

        // An anonymous aggregate keeps its shape, since its list lays out its members too.
        let keepsSource = block.kind == .Struct and
                          options.allowShortStructsOnSingleLine == .Source and
                          wasOneLine(model, block)
        return keepsSource ? ShortBlockStyle.Source : ShortBlockStyle.Preserve
    }

    switch block.kind
    {
    case .Function:
        return options.allowShortFunctionsOnSingleLine

    case .Struct:
        return options.allowShortStructsOnSingleLine

    case .Enum:
        return options.allowShortEnumsOnSingleLine

    case .Control, .Plain:
        var allowed = Toggle.Preserve
        switch model.pieces[block.head].kind
        {
        case .KwdIf, .KwdElse:   allowed = options.allowShortIfStatementsOnSingleLine
        case .KwdWhile, .KwdFor: allowed = options.allowShortLoopsOnSingleLine
        default: break
        }

        if allowed == .Preserve
        {
            return options.allowShortBlocksOnSingleLine
        }

        return allowed == .Yes ? ShortBlockStyle.Inline : ShortBlockStyle.Never

    case .Interface, .Namespace, .Impl, .Switch:
        return .Preserve
    }
}

// Returns whether a body and its header stand on one line in the source.
private func wasOneLine(model: *const Model, block: *const Block)->bool
{
    for i in block.head + 1 until block.close + 1 where model.gaps[i].wasBreak
    {
        return false
    }

    return true
}

// Returns whether the members of a body stay on one line.
func keepsOneLine(model: *const Model, block: *const Block)->bool
{
    let style = shortStyleOf(model, block)
    if style == .Source
    {
        return wasOneLine(model, block)
    }

    return (style == .Inline or style == .Always) and isOneLine(model, block.open, block.close)
}

// Finds the bodies that must share one layout with their neighbours, one item for each block.
private func findGroupLayouts(model: *const Model, layouts: *Array!{GroupLayout})
{
    layouts.growResize(model.blocks.count)
    var groups: BodyGroups

    // Closures all go on one line when every one can, and all expand otherwise.
    groups.findClosures(model, model.options.uniformClosureBodies)
    for i in groups.count
    {
        var shape: GroupShape
        for index in groups.at(i)
        {
            shape.add(shapeOf(model, ref model.functionBodies[index]))
        }

        if shape.isMixed()
        {
            setLayout(model, groups.at(i), layouts, shape.compact ? GroupLayout.Join : GroupLayout.Split)
        }
    }

    // Functions only join, and only when every one can.
    groups.findFunctions(model, model.options.uniformFunctionBodies)
    for i in groups.count
    {
        var shape: GroupShape
        for index in groups.at(i)
        {
            let body = shapeOf(model, ref model.functionBodies[index])
            shape.add(body)
            shape.compact = shape.compact and body.valid
        }

        if shape.isMixed() and shape.compact
        {
            setLayout(model, groups.at(i), layouts, .Join)
        }
    }

    // The branches of one chain all expand as soon as one does.
    for ref chain in model.branchChains where chain.count > 1 and isMixedChain(model, chain)
    {
        var i = chain.firstBranch
        while i != NoPiece
        {
            layouts[model.pieces[model.branches[i].open].block] = .Split
            i = model.branches[i].next
        }
    }
}

private func setLayout(model: *const Model, group: [..] const u32, layouts: *Array!{GroupLayout}, layout: GroupLayout)
{
    for index in group where model.functionBodies[index].open != NoPiece
    {
        layouts[model.pieces[model.functionBodies[index].open].block] = layout
    }
}

private func isMixedChain(model: *const Model, chain: *const BranchChain)->bool
{
    var hasOneLine, hasExpanded: bool
    var i = chain.firstBranch
    while i != NoPiece
    {
        let branch = model.branches[i]
        if branch.keyword == NoPiece or
           branch.open == NoPiece or
           not model.canEditRange(branch.keyword, branch.last)
        {
            return false
        }

        let oneLine = isOneLine(model, branch.open, branch.last)
        hasOneLine  = hasOneLine or oneLine
        hasExpanded = hasExpanded or not oneLine
        i = branch.next
    }

    return hasOneLine and hasExpanded
}

private func isStatement(piece: *const Piece, depth: u32)->bool
{
    return piece.depth == depth and piece.has(Roles.StmtStart | Roles.CaseLabel | Roles.EnumValueStart)
}

// Puts each statement of a body on its own line.
private func splitBlock(model: *Model, block: *const Block)
{
    let base    = model.indentOf(block.head)
    let inner   = model.deeper(base)
    let depth   = model.pieces[block.open].depth + 1
    var isFirst = true
    for i in block.open + 1 until block.close where not model.pieces[i].removed
    {
        if isFirst or isStatement(ref model.pieces[i], depth)
        {
            model.setBreak(i, 1, inner)
        }

        isFirst = false
    }

    model.setBreak(block.close, 1, base)
}

// Puts a body of one statement on one line when nothing prevents it.
private func joinBlock(model: *Model, block: *const Block)
{
    let first      = model.next(block.open)
    let depth      = model.pieces[block.open].depth + 1
    var statements = 0_u32
    for i in first until block.close
    {
        let piece = ref model.pieces[i]
        if piece.removed
        {
            continue
        }

        statements += isStatement(piece, depth) ? 1 : 0
        if statements > 1 or
           piece.comment != .None or
           piece.kind == .SymLeftCurly or
           (i != first and model.hasBreak(i))
        {
            return
        }
    }

    if model.options.columnLimit != 0
    {
        var width = model.lineColumns(model.lineStartOf(block.head)) + 2
        for i in first until block.close where not model.pieces[i].removed
        {
            width += model.columnsOf(model.textOf(i)) + (i == first ? 1 : model.gapColumns(i))
        }

        if width > model.options.columnLimit
        {
            return
        }
    }

    if model.hasBreak(block.open) and block.open != block.head
    {
        let previous = model.previous(block.open)
        if previous == NoPiece or model.pieces[previous].comment != .None
        {
            return
        }

        model.setSpaces(block.open, 1)
    }

    model.setSpaces(first, 1)
    model.setSpaces(block.close, 1)
}

private func joinEmptyBlock(model: *Model, block: *const Block)
{
    if model.hasBreak(block.close)
    {
        model.setSpaces(block.close, 0)
    }

    attachBrace(model, block)
}

// Puts the opening brace at the end of the previous line, unless a comment ends it.
private func attachBrace(model: *Model, block: *const Block)
{
    if model.hasBreak(block.open) and block.open != block.head
    {
        let previous = model.previous(block.open)
        if previous != NoPiece and model.pieces[previous].comment == .None
        {
            model.setSpaces(block.open, 1)
        }
    }
}

private func placeOpenBrace(model: *Model, block: *const Block)
{
    if model.options.braceStyle != .Allman
    {
        attachBrace(model, block)
    }
    else if not model.hasBreak(block.open) and block.open != block.head
    {
        model.setBreak(block.open, 1, model.indentOf(block.head))
    }
}

// Puts the content of a body on other lines than its braces.
private func isolateBraces(model: *Model, block: *const Block)
{
    let base  = model.indentOf(block.head)
    let first = model.next(block.open)
    if first != NoPiece and
       first != block.close and
       not model.hasBreak(first) and
       model.pieces[first].comment == .None and
       model.canEditGap(first)
    {
        model.setBreak(first, 1, model.deeper(base))
    }

    if not model.hasBreak(block.close) and model.canEditGap(block.close)
    {
        model.setBreak(block.close, 1, base)
    }
}

private func placeElse(model: *Model)
{
    var isBroken = model.options.breakBeforeElse
    if isBroken == .Preserve
    {
        switch model.options.braceStyle
        {
        case .Allman, .Stroustrup: isBroken = .Yes
        case .Attach:   isBroken = .No
        case .Preserve: return
        }
    }

    for i in model.count() where model.pieces[i].has(.ElseKeyword) and model.canEditGap(i)
    {
        let previous = model.previous(i)
        if previous == NoPiece or model.pieces[previous].kind != .SymRightCurly
        {
            continue
        }

        if isBroken == .No
        {
            if model.hasBreak(i)
            {
                model.setSpaces(i, 1)
            }

            continue
        }

        // A chain on one line stays so.
        let block = model.blockOfClose(previous)
        if not model.hasBreak(i) and not (block and isOneLine(model, block.open, block.close))
        {
            model.setBreak(i, 1, model.indentOf(previous))
        }
    }
}

private func placeWhere(model: *Model)
{
    let isBroken = model.options.breakBeforeWhere
    if isBroken == .Preserve
    {
        return
    }

    for i in model.count() where model.pieces[i].has(.WhereKeyword) and model.canEditGap(i)
    {
        if isBroken == .Yes and not model.hasBreak(i)
        {
            // A `where` that follows another one goes under it.
            let indent = model.indentOf(i)
            let isDeep = model.pieces[model.lineStartOf(i)].has(.WhereKeyword)
            model.setBreak(i, 1, isDeep ? indent : model.deeper(indent))
        }
        else if isBroken == .No and model.hasBreak(i)
        {
            model.setSpaces(i, 1)
        }
    }
}
