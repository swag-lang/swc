#global internal
#global #[Swag.StrictSafety]
#global namespace Formatting

using Core

// Sorts and merges the runs of `using` statements that hold no comment.
func arrangeUsings(model: *Model)
    where ends model
{
    let order = model.options.sortUsingStatements
    let merge = model.options.mergeUsingStatements == .Yes
    if order == .Preserve and not merge
    {
        return
    }

    var sorter: SegmentSorter
    var line = 0_u64
    model.collectLineStarts()
    while line < model.lineStarts.count
    {
        if not isUsing(model, model.lineStarts[line])
        {
            line += 1
            continue
        }

        let isMergeable = collectRun(model, line, ref sorter)
        line += Math.max(sorter.ranges.count, 1)
        if sorter.ranges.count < 2
        {
            continue
        }

        if order != .Preserve
        {
            sorter.sort(model, order == .AscendingCi)
        }

        if merge and isMergeable
        {
            mergeRun(model, sorter.ranges[0].first, sorter.ranges.back().last)
        }
    }
}

private func isUsing(model: *const Model, piece: u32)->bool
{
    return model.pieces[piece].kind == .KwdUsing and
           model.pieces[piece].has(.UsingStart) and
           not model.pieces[piece].frozen
}

// Collects the statements that follow each other from a line. Returns whether they are plain names.
private func collectRun(model: *Model, firstLine: u64, sorter: *SegmentSorter)->bool
{
    sorter.clear()
    var isPlain = true
    for line in firstLine until model.lineStarts.count
    {
        let first = model.lineStarts[line]
        if not isUsing(model, first) or
           not model.canEditGap(first) or
           (line != firstLine and model.breaksBefore(first) > 1)
        {
            break
        }

        let last = model.lineEndOf(first)
        let key  = model.textEnd()
        var isStatementPlain = true
        for i in first + 1 until last + 1
        {
            let piece = ref model.pieces[i]
            if piece.frozen or piece.comment != .None
            {
                return isPlain
            }

            isStatementPlain = isStatementPlain and (piece.kind == .Identifier or piece.kind == .SymDot or piece.kind == .SymComma)
            discard model.addText(model.view(piece.text))
        }

        isPlain = isPlain and isStatementPlain
        sorter.ranges.add(PieceRange{first, last})
        sorter.keys.add(model.textSince(key))
    }

    return isPlain
}

// Makes one statement of a run: each following `using` becomes a comma.
private func mergeRun(model: *Model, first, last: u32)
{
    for i in first + 1 until last + 1
    {
        let piece = ref model.pieces[i]
        if piece.kind != .KwdUsing
        {
            continue
        }

        piece.roles &= ~(Roles.UsingStart | Roles.StmtStart)
        model.replaceText(i, ",")
        model.setSpaces(i, 0)
        let name = model.next(i)
        if name != NoPiece
        {
            model.setSpaces(name, 1)
        }
    }
}
