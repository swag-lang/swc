#global internal
#global namespace Formatting

using Core

// Tells how a function body is written and what it can become.
struct BodyShape
{
    first = NoPiece       // First piece inside the body
    last  = NoPiece       // Last piece inside the body
    valid:       bool     // Known, and nothing in it is frozen
    braced:      bool
    oneLine:     bool
    compact:     bool     // One statement that reads on one line
    unbraceable: bool     // Compact, and can follow `=>`
    braceable:   bool     // Can be put between braces
}

// Sums up the shapes of a group of bodies.
struct GroupShape
{
    hasOneLine:  bool
    hasExpanded: bool
    compact = true     // Every body is compact
}

impl GroupShape
{
    mtd add(shape: BodyShape)
    {
        .hasOneLine  = .hasOneLine or shape.oneLine
        .hasExpanded = .hasExpanded or not shape.oneLine
        .compact     = .compact and shape.compact
    }

    // Returns whether the bodies are not all written the same way.
    mtd const isMixed()->bool => .hasOneLine and .hasExpanded
}

// Holds a body with the piece that orders it.
private struct Candidate
{
    key:   u32
    start: u32     // First piece of the statement
    last:  u32
    body:  u32
}

// Holds groups of related bodies, as indices in `functionBodies` of the model.
struct BodyGroups
{
    count: u64

    private
    {
        ends:       Array!{u64}
        bodies:     Array!{u32}
        candidates: Array!{Candidate}
        items:      Array!{Candidate}
    }
}

impl BodyGroups
{
    // Returns the bodies of a group.
    mtd const at(index: u64)->[..] const u32
    {
        let first = index != 0 ? .ends[index - 1] : 0_u64
        return Swag.makeSlice(.bodies.storage() + first, .ends[index] - first)
    }

    // Finds the function declarations that follow each other.
    mtd findFunctions(model: *const Model, mode: AlignMode)
        where ends .bodies
        where ends .candidates
        where ends .ends
    {
        .clear()
        if not isAligned(mode)
        {
            return
        }

        for ref body, i in model.functionBodies where not body.closure
        {
            .candidates.add(Candidate{key: body.head, start: body.head, last: body.last, body: cast(u32, i)})
        }

        .addRuns(model, mode)
    }

    // Finds the closures that statements in a row assign, then the ones that are items of one list.
    mtd findClosures(model: *const Model, mode: AlignMode)
        where ends .bodies
        where ends .candidates
        where ends .ends
        where ends .items
    {
        .clear()
        if not isAligned(mode)
        {
            return
        }

        for ref body, i in model.functionBodies where body.closure
        {
            let start = assignedStatementOf(model, body.head, body.last)
            if start != NoPiece
            {
                .candidates.add(Candidate{key: start, start: start, last: body.last, body: cast(u32, i)})
                continue
            }

            let open = listAround(model, body.head, body.last)
            if open != NoPiece
            {
                .items.add(Candidate{key: open, start: open, last: body.last, body: cast(u32, i)})
            }
        }

        .addRuns(model, mode)
        .items.sort(ref compareCandidates)
        for item, i in .items
        {
            if i != 0 and item.key != .items[i - 1].key
            {
                .close()
            }

            .bodies.add(item.body)
        }

        .close()
    }

    private mtd clear()
    {
        .count = 0
        .ends.clear()
        .bodies.clear()
        .candidates.clear()
        .items.clear()
    }

    private mtd addRuns(model: *const Model, mode: AlignMode)
    {
        .candidates.sort(ref compareCandidates)
        for item, i in .candidates
        {
            if i != 0 and not isFollowedBy(model, .candidates[i - 1].last, item.start, mode)
            {
                .close()
            }

            .bodies.add(item.body)
        }

        .close()
    }

    // Ends the current group, and forgets it when it has a single body.
    private mtd close()
    {
        let first = .count != 0 ? .ends[.count - 1] : 0_u64
        if .bodies.count < first + 2
        {
            .bodies.resize(first)
            return
        }

        .ends.add(.bodies.count)
        .count += 1
    }
}

// Returns the shape of a function body.
func shapeOf(model: *const Model, body: *const FunctionBody)->BodyShape
{
    var shape: BodyShape
    let isBraced = body.open != NoPiece
    let intro    = isBraced ? body.open : body.arrow
    shape.braced  = isBraced
    shape.first   = model.next(intro)
    shape.last    = isBraced ? model.previous(body.last) : body.last
    shape.valid   = model.canEditRange(body.head, body.last)
    shape.oneLine = isOneLine(model, intro, body.last)
    if shape.first == NoPiece or
       shape.last == NoPiece or
       shape.first > shape.last or
       model.pieces[shape.first].kind == .SymRightCurly
    {
        return shape
    }

    let hasTrailingComment = isTrailingComment(model, model.next(shape.last))
    let isCompact = not hasTrailingComment and hasOneStatement(model, shape.first, shape.last)
    shape.compact = isCompact and isOneLine(model, shape.first, shape.last)
    if not isBraced
    {
        shape.braceable = body.hasReturnType and not hasTrailingComment
        return shape
    }

    // The signature must give the type of the value, which `=>` would infer otherwise.
    let value = model.next(shape.first)
    if isCompact and
       body.hasReturnType and
       model.pieces[shape.first].kind == .KwdReturn and
       value != NoPiece and
       value <= shape.last
    {
        shape.unbraceable = not hasWhere(model, body.head, body.open) and not isExpanded(model, body.head)
    }

    return shape
}

// Returns whether a mode aligns something.
func isAligned(mode: AlignMode)->bool => mode != .Preserve and mode != .None

// Returns whether no line starts after `first`, up to `last`.
func isOneLine(model: *const Model, first, last: u32)->bool
{
    for i in first + 1 until last + 1
    {
        if not model.pieces[i].removed and model.hasBreak(i)
        {
            return false
        }
    }

    return true
}

private func compareCandidates(a, b: Candidate)->s32
{
    return a.key != b.key ? a.key <=> b.key : a.body <=> b.body
}

private func isTrailingComment(model: *const Model, piece: u32)->bool
{
    return piece != NoPiece and model.pieces[piece].comment != .None and not model.hasBreak(piece)
}

private func opensList(piece: *const Piece)->bool
{
    return piece.kind == .SymLeftParen or piece.kind == .SymLeftBracket or piece.has(.LiteralOpen)
}

private func closesList(piece: *const Piece)->bool
{
    return piece.kind == .SymRightParen or piece.kind == .SymRightBracket or piece.has(.LiteralClose)
}

// Returns whether a body has one statement, without comment, block, or line break outside a list.
private func hasOneStatement(model: *const Model, first, last: u32)->bool
{
    let depth      = model.pieces[first].depth
    var statements = 0_u32
    var listDepth  = 0_u32
    for i in first until last + 1 where not model.pieces[i].removed
    {
        let piece = ref model.pieces[i]
        if piece.comment != .None or
           piece.has(.BlockOpen) or
           (i != first and listDepth == 0 and model.hasBreak(i))
        {
            return false
        }

        statements += piece.depth == depth and piece.has(.StmtStart) ? 1 : 0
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

private func hasWhere(model: *const Model, first, end: u32)->bool
{
    for i in first until end where model.pieces[i].has(.WhereKeyword)
    {
        return true
    }

    return false
}

// Returns whether an attribute makes a macro or a mixin, where `return` has another meaning.
private func isExpanded(model: *const Model, head: u32)->bool
{
    var close = model.previousCode(head)
    while close != NoPiece and model.pieces[close].has(.AttrClose)
    {
        let open = model.pieces[close].match
        if open == NoPiece
        {
            return true
        }

        for i in open until close where model.pieces[i].kind == .Identifier and (model.isText(i, "Macro") or model.isText(i, "Mixin"))
        {
            return true
        }

        close = model.previousCode(open)
    }

    return false
}

// Returns whether a statement comes right after another one.
//
// Comments, attributes and access modifiers can stand between them, and as many blank lines as the
// mode accepts.
private func isFollowedBy(model: *const Model, last, start: u32, mode: AlignMode)->bool
{
    let limit = mode == .Consecutive ? 1 : mode == .AcrossBlanks ? 2 : Swag.U32.Max
    var i     = model.next(last)
    while i != NoPiece and model.breaksBefore(i) <= limit
    {
        if i == start
        {
            return true
        }

        let piece = ref model.pieces[i]
        if piece.has(.AttrOpen) and piece.match != NoPiece
        {
            i = piece.match
        }
        else if piece.comment == .None and not isAccessModifier(piece.kind)
        {
            return false
        }

        i = model.next(i)
    }

    return false
}

// Returns whether a token gives its visibility to what follows.
func isAccessModifier(kind: TokenKind)->bool
{
    return kind == .KwdPublic or kind == .KwdPrivate or kind == .KwdInternal or kind == .KwdReadOnly
}

// Returns the first piece of the statement that assigns the value from `head` to `last`, or `NoPiece`.
private func assignedStatementOf(model: *const Model, head, last: u32)->u32
{
    let operator = model.previousCode(head)
    if operator == NoPiece or not model.pieces[operator].has(Roles.AssignOp | Roles.InitAssign)
    {
        return NoPiece
    }

    let depth = model.pieces[operator].depth
    var start = model.previous(operator)
    while start != NoPiece and not (model.pieces[start].depth == depth and model.pieces[start].has(.StmtStart))
    {
        if model.pieces[start].depth < depth
        {
            return NoPiece
        }

        start = model.previous(start)
    }

    // The value must end the statement.
    let next = model.nextCode(last)
    if next != NoPiece and model.pieces[next].depth >= depth
    {
        let isStart = model.pieces[next].depth == depth and
                      model.pieces[next].has(.StmtStart) and
                      model.hasBreak(next)
        return isStart ? start : NoPiece
    }

    return start
}

// Returns the bracket of the list that has the pieces from `head` to `last` as one item, or `NoPiece`.
private func listAround(model: *const Model, head, last: u32)->u32
{
    var before = model.previousCode(head)
    if before != NoPiece and model.pieces[before].has(.NamedArgumentColon)
    {
        before = model.previousCode(model.previousCode(before))
    }

    if before == NoPiece
    {
        return NoPiece
    }

    var open = before
    if model.pieces[before].kind == .SymComma
    {
        let depth = model.pieces[before].depth
        while open != NoPiece and model.pieces[open].depth >= depth
        {
            open = model.previous(open)
        }
    }

    if open == NoPiece or not opensList(ref model.pieces[open]) or model.pieces[open].match == NoPiece
    {
        return NoPiece
    }

    let after = model.nextCode(last)
    if after == NoPiece
    {
        return NoPiece
    }

    let isNext = model.pieces[after].kind == .SymComma and model.pieces[after].depth == model.pieces[open].depth + 1
    return after == model.pieces[open].match or isNext ? open : NoPiece
}
