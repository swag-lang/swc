#global internal
#global namespace Formatting

using Core

// Sorts, groups and places the attribute lists.
func arrangeAttributes(model: *Model)
    where ends model
{
    if model.options.sortAttributeArguments == .Yes
    {
        var sorter: SegmentSorter
        for i in model.count()
        {
            let piece = ref model.pieces[i]
            if piece.has(.AttrOpen) and
               model.canEditPiece(i) and
               piece.match != NoPiece and
               collectArguments(model, i, ref sorter)
            {
                sorter.sort(model, ignoreCase: false)
            }
        }
    }

    if model.options.attributePlacement == .Grouped
    {
        groupLists(model)
    }

    placeLists(model)
}

// Collects the arguments of a list. Returns false for a list to leave as it is: one with a comment,
// a brace or several lines.
private func collectArguments(model: *Model, open: u32, sorter: *SegmentSorter)->bool
{
    sorter.clear()
    let close = model.pieces[open].match
    let depth = model.pieces[open].depth + 1
    var first = NoPiece
    var key   = model.textEnd()
    for i in open + 1 until close where not model.pieces[i].removed
    {
        let piece = ref model.pieces[i]
        if piece.frozen or piece.comment != .None or piece.kind == .SymLeftCurly or model.hasBreak(i)
        {
            return false
        }

        if piece.kind == .SymComma and piece.depth == depth
        {
            if first == NoPiece
            {
                return false
            }

            sorter.ranges.add(PieceRange{first, model.previous(i)})
            sorter.keys.add(model.textSince(key))
            first = NoPiece
            key   = model.textEnd()
            continue
        }

        first = first == NoPiece ? i : first
        discard model.addText(model.view(piece.text))
    }

    if first == NoPiece
    {
        return false
    }

    sorter.ranges.add(PieceRange{first, model.previous(close)})
    sorter.keys.add(model.textSince(key))
    return sorter.ranges.count > 1
}

// Makes one list of the lists that follow each other: `] #[` becomes a comma.
private func groupLists(model: *Model)
{
    for i in model.count() where model.pieces[i].has(.AttrClose) and model.canEditPiece(i)
    {
        let next = model.next(i)
        if next == NoPiece or not model.pieces[next].has(.AttrOpen) or not model.canEditGap(next)
        {
            continue
        }

        let content = model.next(next)
        if content == NoPiece
        {
            continue
        }

        let close = ref model.pieces[i]
        close.roles &= ~Roles.AttrClose
        close.roles |= .AttrComma
        model.replaceText(i, ",")
        model.setSpaces(i, 0)
        model.pieces[next].roles   &= ~Roles.AttrOpen
        model.pieces[next].removed = true
        model.setSpaces(content, 1)
    }

    model.computeBrackets()
}

// Breaks or joins the line between a list and what it applies to.
private func placeLists(model: *Model)
{
    let after     = model.options.breakAfterAttribute
    let placement = model.options.attributePlacement
    let isBroken  = after == .Yes or placement == .OwnLine or placement == .Grouped
    let isJoined  = after == .No or placement == .Inline
    if not isBroken and not isJoined
    {
        return
    }

    const Starts = Roles.AttrOpen |
                   Roles.StmtStart |
                   Roles.FuncDeclStart |
                   Roles.VarDeclStart |
                   Roles.ConstDeclStart |
                   Roles.FieldDeclStart |
                   Roles.EnumValueStart
    for i in model.count()
    {
        let piece = ref model.pieces[i]
        if piece.removed or not piece.has(.AttrClose)
        {
            continue
        }

        let next = model.next(i)
        if next == NoPiece or
           not model.canEditGap(next) or
           model.pieces[next].comment != .None or
           not model.pieces[next].has(Starts)
        {
            continue
        }

        let hasBreak = model.hasBreak(next)
        if isBroken and not hasBreak
        {
            model.setBreak(next, 1, model.indentOf(piece.match != NoPiece ? piece.match : i))
        }
        else if isJoined and hasBreak
        {
            model.setSpaces(next, 1)
        }
    }
}
