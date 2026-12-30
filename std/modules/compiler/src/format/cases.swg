#global internal
#global #[Swag.StrictSafety]
#global namespace Formatting

using Core

// Describes one arm of a `switch`.
private struct Arm
{
    label = NoPiece     // `case` or `default`
    body  = NoPiece     // First piece of the body
    editable:       bool
    oneLine:        bool     // The body is on the line of the label
    joinable:       bool     // The body is one statement on one line
    splittable:     bool     // The body has no brace and no comment before it
    multilineLabel: bool
}

// Places the bodies of the cases after their label or below it.
func arrangeCaseBodies(model: *Model)
    where ends model.text
{
    let style = model.options.caseBodyStyle
    if style == .Preserve
    {
        return
    }

    var arms: Array!{Arm}
    for ref block in model.blocks where block.kind == .Switch and model.canEditRange(block.open, block.close)
    {
        arms.clear()
        var areShort = true
        let depth    = model.pieces[block.open].depth + 1
        for i in block.open + 1 until block.close
        {
            let piece = ref model.pieces[i]
            if not piece.removed and piece.has(.CaseColon) and piece.depth == depth
            {
                let arm = readArm(model, i)
                areShort = areShort and (arm.body == NoPiece or arm.joinable)
                arms.add(arm)
            }
        }

        for ref arm in arms
        {
            if style == .SameLine or (style == .Uniform and areShort and not arm.multilineLabel)
            {
                if arm.editable and not arm.oneLine and arm.joinable
                {
                    model.setSpaces(arm.body, 1)
                }
            }
            else if arm.editable and arm.oneLine and arm.splittable
            {
                model.setBreak(arm.body, 1, model.deeper(model.indentOf(arm.label)))
            }
        }
    }
}

private func readArm(model: *const Model, colon: u32)->Arm
{
    var arm: Arm
    let depth = model.pieces[colon].depth
    var i     = colon
    while i != NoPiece
    {
        if model.pieces[i].has(.CaseLabel) and model.pieces[i].depth == depth
        {
            arm.label = i
            break
        }

        arm.multilineLabel = arm.multilineLabel or (model.options.caseValuesWrap != .Preserve and model.hasBreak(i))
        i = model.previous(i)
    }

    let body = model.next(colon)
    if body == NoPiece or
       model.pieces[body].has(.CaseLabel) or
       model.pieces[body].kind == .SymRightCurly
    {
        return arm
    }

    arm.body     = body
    arm.editable = model.canEditGap(body)
    arm.oneLine  = not model.hasBreak(body)
    if model.pieces[body].kind != .SymLeftCurly and model.pieces[body].comment == .None
    {
        arm.splittable = true
        arm.joinable   = isOneStatement(model, body, endOfBody(model, colon), depth)
    }

    return arm
}

// Returns whether a piece opens a list, in parentheses, brackets or the braces of a literal.
func opensList(piece: *const Piece)->bool
{
    return piece.kind == .SymLeftParen or piece.kind == .SymLeftBracket or piece.has(.LiteralOpen)
}

// Returns whether a piece closes a list.
func closesList(piece: *const Piece)->bool
{
    return piece.kind == .SymRightParen or piece.kind == .SymRightBracket or piece.has(.LiteralClose)
}

// Returns whether a body is one statement without comment nor line break outside a list.
//
// The breaks inside a list do not count: wrapping comes later and can remove them, and the next run
// would then give another result.
func isOneStatement(model: *const Model, first, last, depth: u32, canHoldBlock = true)->bool
{
    if last == NoPiece
    {
        return false
    }

    var statements = 0_u32
    var listDepth  = 0_u32
    for i in first until last + 1 where not model.pieces[i].removed
    {
        let piece = ref model.pieces[i]
        if piece.comment != .None or
           (not canHoldBlock and piece.has(.BlockOpen)) or
           (i != first and listDepth == 0 and model.hasBreak(i))
        {
            return false
        }

        statements += piece.has(.StmtStart) and piece.depth == depth ? 1 : 0
        if opensList(piece)
        {
            listDepth += 1
        }
        else if listDepth != 0 and closesList(piece)
        {
            listDepth -= 1
        }
    }

    return statements <= 1
}

// Returns the last piece of the body after a label, or `NoPiece`.
private func endOfBody(model: *const Model, colon: u32)->u32
{
    let depth = model.pieces[colon].depth
    var last  = NoPiece
    var i     = model.next(colon)
    while i != NoPiece
    {
        let piece = ref model.pieces[i]
        if piece.depth < depth or (piece.depth == depth and piece.kind == .SymRightCurly)
        {
            break
        }

        if piece.depth == depth and piece.has(.CaseLabel)
        {
            // The comments that line up with the next label belong to it.
            while last != NoPiece and
                  model.pieces[last].comment != .None and
                  model.hasBreak(last) and
                  model.view(model.indentOf(last)) == model.view(model.indentOf(i))
            {
                last = model.previous(last)
            }

            break
        }

        last = i
        i    = model.next(i)
    }

    return last
}
