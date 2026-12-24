#global internal
#global namespace Formatting

using Core

// Puts each statement, field and value on its own line and drops the tokens that nothing needs.
func arrangeStatements(model: *Model)
{
    if model.options.removeConditionParentheses == .Yes
    {
        removeConditionParentheses(model)
    }

    if model.options.oneStatementPerLine == .Yes
    {
        splitStatements(model)
    }

    joinUsingFields(model)
    if model.options.oneEnumValuePerLine == .Yes or model.options.oneStructFieldPerLine == .Yes
    {
        for ref block in model.blocks
        {
            splitMembers(model, block)
        }
    }

    joinModifiers(model)
    if model.options.removeTrailingCommas == .Yes
    {
        removeTrailingCommas(model)
    }
}

// Removes the `;` that ends a line. The lines must have their final shape.
func removeRedundantSemicolons(model: *Model)
{
    if model.options.removeRedundantSemicolons != .Yes
    {
        return
    }

    for i in model.count() where model.pieces[i].kind == .SymSemiColon and model.canEditGap(i)
    {
        let next = model.next(i)
        if next == NoPiece or model.hasBreak(next)
        {
            model.pieces[i].removed = true
        }
    }
}

// Removes the parentheses around a whole condition that stands on one line.
private func removeConditionParentheses(model: *Model)
{
    for i in model.count()
    {
        let piece = ref model.pieces[i]
        if (piece.kind != .KwdIf and piece.kind != .KwdWhile and piece.kind != .KwdSwitch) or
           not piece.has(.ControlKeyword) or
           not model.canEditPiece(i)
        {
            continue
        }

        let open  = model.next(i)
        let close = open != NoPiece and model.pieces[open].kind == .SymLeftParen ? model.pieces[open].match : NoPiece
        if close == NoPiece or not model.canEditRange(open, close)
        {
            continue
        }

        let after = model.next(close)
        if after == NoPiece or
           model.pieces[after].kind != .SymLeftCurly or
           not isOneLine(model, open, close)
        {
            continue
        }

        let inner = model.next(open)
        if inner != close
        {
            model.pieces[open].removed  = true
            model.pieces[close].removed = true
            model.setSpaces(inner, 1)
        }
    }
}

private func splitStatements(model: *Model)
{
    for i in model.count() where model.pieces[i].kind == .SymSemiColon and model.canEditPiece(i)
    {
        let next = model.next(i)
        if next == NoPiece or
           model.pieces[next].comment != .None or
           model.hasBreak(next) or
           model.pieces[next].depth != model.pieces[i].depth
        {
            continue
        }

        if model.pieces[next].has(.StmtStart) and
           model.canEditGap(next) and
           not isInOneLineBlock(model, i)
        {
            model.setBreak(next, 1, model.indentOf(i))
            model.pieces[i].removed = true
        }
    }
}

// Returns whether a piece is in a block that stays on one line because the source has it so.
private func isInOneLineBlock(model: *const Model, piece: u32)->bool
{
    for ref block in model.blocks where piece > block.open and piece < block.close
    {
        if shortStyleOf(model, block) == .Source and wasOneLine(model, block)
        {
            return true
        }
    }

    return false
}

// Puts one value or one field on each line of an aggregate, without the commas between them.
private func splitMembers(model: *Model, block: *const Block)
{
    // An anonymous aggregate inside an expression keeps its shape.
    let isEnum   = block.kind == .Enum and model.options.oneEnumValuePerLine == .Yes
    let isStruct = block.kind == .Struct and model.options.oneStructFieldPerLine == .Yes
    if (not isEnum and not isStruct) or
       block.exprLevel or
       not model.canEditRange(block.open, block.close) or
       keepsOneLine(model, block)
    {
        return
    }

    let depth = model.pieces[block.open].depth + 1
    var separators: Array!{u32}
    if isStruct
    {
        markFieldsAfterCommas(model, block, depth, ref separators)
    }

    let role  = isEnum ? Roles.EnumValueStart : Roles.FieldDeclStart
    var count = 0_u32
    for i in block.open + 1 until block.close
    {
        count += isMember(model, i, depth, role) ? 1 : 0
    }

    if count < 2
    {
        // The commas stay, and so do the marks, which tell where the fields start.
        return
    }

    if isEnum
    {
        for i in block.open + 1 until block.close where isSeparator(model, i, depth)
        {
            model.pieces[i].removed = true
        }
    }

    for i in separators
    {
        model.pieces[i].removed = true
    }

    let base  = model.indentOf(block.head)
    let inner = model.deeper(base)
    for i in block.open + 1 until block.close
    {
        if isMember(model, i, depth, role) and not model.hasBreak(i)
        {
            model.setBreak(i, 1, inner)
        }
    }

    if isEnum or not model.hasBreak(block.close)
    {
        model.setBreak(block.close, 1, base)
    }
}

// Returns whether a piece starts a member. The member of a `case` stays on the line of its label.
private func isMember(model: *const Model, piece, depth: u32, role: Roles)->bool
{
    if model.pieces[piece].removed or
       model.pieces[piece].depth != depth or
       not model.pieces[piece].has(role)
    {
        return false
    }

    let previous = model.previous(piece)
    return previous == NoPiece or not model.pieces[previous].has(.TaggedCaseColon)
}

private func isSeparator(model: *const Model, piece, depth: u32)->bool
{
    return model.pieces[piece].kind == .SymComma and
           model.pieces[piece].depth == depth and
           not model.pieces[piece].removed
}

// Marks the fields that start after the comma of a complete field, and stores these commas.
private func markFieldsAfterCommas(model: *Model, block: *const Block, depth: u32, separators: *Array!{u32})
{
    for i in block.open + 1 until block.close where isSeparator(model, i, depth)
    {
        if completesField(model, block, i, depth)
        {
            model.pieces[model.next(i)].roles |= Roles.StmtStart | Roles.FieldDeclStart
            separators.add(i)
        }
    }
}

// Returns whether a comma ends a complete field and starts one that has no mark.
//
// A comma before the `:` separates two names of the same field, as in `x, y: s32`.
private func completesField(model: *const Model, block: *const Block, comma, depth: u32)->bool
{
    let next = model.next(comma)
    if next == NoPiece or
       next >= block.close or
       model.pieces[next].depth != depth or
       model.pieces[next].has(.FieldDeclStart)
    {
        return false
    }

    var i = model.previous(comma)
    while i != NoPiece and i > block.open
    {
        let piece = ref model.pieces[i]
        if piece.depth == depth
        {
            if piece.kind == .SymComma or piece.has(Roles.StmtStart | Roles.FieldDeclStart)
            {
                return false
            }

            if piece.kind == .SymColon or piece.has(.InitAssign)
            {
                return true
            }
        }

        i = model.previous(i)
    }

    return false
}

// Keeps the `using` of a field before its name.
private func joinUsingFields(model: *Model)
{
    for i in model.count()
    {
        let piece = ref model.pieces[i]
        if piece.kind == .KwdUsing and piece.has(.FieldDeclStart) and model.canEditPiece(i)
        {
            let name = model.next(i)
            if name != NoPiece and model.pieces[name].comment == .None and model.canEditGap(name)
            {
                model.setSpaces(name, 1)
            }
        }
    }
}

// Keeps a modifier on the line of its declaration, unless it opens a group.
private func joinModifiers(model: *Model)
{
    let joinsAccess = model.options.inlineAccessModifiers == .Yes
    for i in model.count()
    {
        let piece = ref model.pieces[i]
        if not isStorageModifier(piece.kind) and not (joinsAccess and piece.has(.AccessModifier))
        {
            continue
        }

        let next = model.canEditPiece(i) ? model.next(i) : NoPiece
        if next == NoPiece or
           model.pieces[next].comment != .None or
           model.pieces[next].kind == .SymLeftCurly
        {
            continue
        }

        if model.hasBreak(next) and model.canEditGap(next)
        {
            model.setSpaces(next, 1)
        }
    }
}

// Removes the comma after the last item of a list, unless it makes a tuple of one value.
private func removeTrailingCommas(model: *Model)
{
    for i in model.count() where model.pieces[i].kind == .SymComma and model.canEditGap(i)
    {
        if model.pieces[i].has(Roles.ClosureCaptureComma | Roles.RequiredTupleComma)
        {
            continue
        }

        let next = model.nextCode(i)
        if next != NoPiece and isCloser(model.pieces[next].kind)
        {
            model.pieces[i].removed = true
        }
    }
}
