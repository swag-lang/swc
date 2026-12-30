#global #[Swag.StrictSafety]
#global internal
#global namespace Formatting

using Core

private enum Category
{
    Declarations
    TaggedCases
    StructFields
    Constants
    Aliases
    Assignments
    EnumValues
    Attributes
    FatArrows
    CaseBodies
}

// Describes a line. Alignment changes neither its pieces nor its indent.
private struct AlignedLine
{
    start:        u32
    end:          u32       // Last piece
    indent:       u32       // In columns
    breaks:       u32       // Line breaks before it
    roles:        Roles     // Of the pieces with as many brackets around as the first one
    hasAttribute: bool
}

// Holds the column of a row that must line up with the ones of the other rows.
private struct Anchor
{
    piece:     u32
    previous:  u32     // Column after the previous piece
    natural:   u32     // Column with the least spaces
    isAligned: bool
}

private struct Aligner
{
    #[Swag.View]
    model:    *Model
    lines:    Array!{AlignedLine}
    allRoles: Roles           // Of all the lines
    group:    Array!{u32}     // Pieces to align with each other, or first pieces of their lines
    anchors:  Array!{Anchor}
    order:    Array!{u32}     // Anchors by natural column
    cells:    Array!{u32}     // First piece of each element of an array, row by row
}

// Lines up the columns of neighbour lines.
func arrangeColumns(model: *Model)
    where ends model.text
{
    let options = ref model.options
    var aligner = Aligner{model}
    aligner.collectLines()
    aligner.alignCategory(.Declarations, options.alignConsecutiveDeclarations, options.alignDeclarationInitializers == .Yes)

    // The names of the fields after a `case` move with its label.
    aligner.alignCategory(.TaggedCases, options.alignStructFields)
    aligner.alignCategory(.StructFields, options.alignStructFields, options.alignStructFieldInitializers == .Yes)
    aligner.alignCategory(.Constants, options.alignConsecutiveConstants, options.alignConstantTypes == .Yes)
    aligner.alignCategory(.Aliases, options.alignConsecutiveAliases)
    aligner.alignCategory(.Assignments, options.alignConsecutiveAssignments)
    aligner.alignCategory(.EnumValues, options.alignEnumValues)
    aligner.alignCategory(.Attributes, options.alignAttributes)
    aligner.alignCategory(.FatArrows, options.alignFatArrows)
    aligner.alignCategory(.CaseBodies, options.alignCaseBodies)
    if options.alignArrayColumns == .Yes
    {
        aligner.alignArrays()
    }

    aligner.moveHangingLines()
    if options.alignTrailingComments != .Preserve
    {
        aligner.alignComments()
    }
}

private impl Aligner
{
    mtd collectLines()
    {
        let model = .model
        var line  = AlignedLine{start: NoPiece}
        var depth = 0_u32
        for i in model.count()
        {
            let piece = ref model.pieces[i]
            if piece.removed
            {
                continue
            }

            if line.start == NoPiece or model.hasBreak(i)
            {
                .addLine(line)
                line  = AlignedLine{start: i, indent: model.indentColumns(i), breaks: model.breaksBefore(i)}
                depth = piece.depth
            }

            line.end = i
            line.hasAttribute = line.hasAttribute or piece.has(.AttrOpen)
            if piece.depth == depth
            {
                line.roles |= piece.roles
            }
        }

        .addLine(line)
    }

    mtd addLine(line: AlignedLine)
    {
        if line.start != NoPiece
        {
            .lines.add(line)
            .allRoles |= line.hasAttribute ? line.roles | .AttrOpen : line.roles
        }
    }

    // Returns the first piece of a line with a role, among the ones with as many brackets around as the first.
    mtd const find(line: *const AlignedLine, role: Roles)->u32
    {
        if (line.roles & role) == .Zero
        {
            return NoPiece
        }

        let depth = .model.pieces[line.start].depth
        for i in line.start to line.end where .model.pieces[i].has(role) and
                                              .model.pieces[i].depth == depth and
                                              not .model.pieces[i].removed
        {
            return i
        }

        return NoPiece
    }

    // Returns the piece of the line after the one that `find` returns.
    mtd const findAfter(line: *const AlignedLine, role: Roles)->u32
    {
        let piece = .find(line, role)
        return piece == NoPiece or piece == line.end ? NoPiece : .model.next(piece)
    }

    // Returns the piece that a category aligns on a line, or `NoPiece` when the line is not in it.
    mtd const anchorOf(category: Category, line: *const AlignedLine)->u32
    {
        let first = ref .model.pieces[line.start]
        switch category
        {
        case .Declarations:
            return .isDeclaration(category, line) ? .findAfter(line, .DeclColon) : NoPiece

        case .StructFields:
            return .isDeclaration(category, line) ? .findAfter(line, .DeclColon) : NoPiece

        case .Constants:
            return .isDeclaration(category, line) ? .find(line, .InitAssign) : NoPiece

        case .TaggedCases:
            return .findAfter(line, .TaggedCaseColon)

        case .Aliases:
            return line.roles & .AliasDeclStart != .Zero ? .find(line, .InitAssign) : NoPiece

        case .Assignments:
            return first.has(.AssignStart) ? .find(line, .AssignOp) : NoPiece

        case .EnumValues:
            return first.has(.EnumValueStart) ? .find(line, .EnumAssign) : NoPiece

        case .FatArrows:
            return line.roles & .FuncDeclStart != .Zero ? .find(line, .FatArrow) : NoPiece

        case .CaseBodies:
            return first.has(.CaseLabel) ? .findAfter(line, .CaseColon) : NoPiece

        case .Attributes:
            if line.hasAttribute and not first.has(.AttrOpen)
            {
                for i in line.start + 1 to line.end where .model.pieces[i].has(.AttrOpen) and not .model.pieces[i].removed
                {
                    return i
                }
            }

            return NoPiece
        }
    }

    // Returns whether a line declares a variable, a field or a constant, alone.
    mtd const isDeclaration(category: Category, line: *const AlignedLine)->bool
    {
        let role = startRoleOf(category)
        return line.roles & role != .Zero and (role != .VarDeclStart or not .model.pieces[line.start].has(.ControlKeyword))
    }

    // Aligns the groups of neighbour lines of a category.
    //
    // A grid has two columns, the type and the initializer, and takes the lines with either.
    mtd alignCategory(category: Category, mode: AlignMode, isGrid = false)
    {
        if mode == .Preserve or .allRoles & startRoleOf(category) == .Zero
        {
            return
        }

        var depth  = 0_u32
        var indent = 0_u32
        .group.clear()
        for ref line, i in .lines
        {
            var anchor = NoPiece
            if not isGrid
            {
                anchor = .anchorOf(category, line)
            }
            else if .isDeclaration(category, line)
            {
                anchor = .findAfter(line, .DeclColon)
                anchor = anchor == NoPiece ? .find(line, .InitAssign) : anchor
            }

            let isMember = anchor != NoPiece
            if not isMember and .isNeutral(category, line)
            {
                if line.breaks > 1 and mode == .Consecutive
                {
                    .flushGroup(mode, isGrid)
                }

                continue
            }

            if .group.count != 0
            {
                var isEnd = isMember and line.indent != indent
                isEnd = isEnd or
                        (mode == .Consecutive and line.breaks > 1) or
                        (mode == .AcrossBlanks and line.breaks > 2)
                if not isMember
                {
                    let first = ref .model.pieces[line.start]
                    isEnd = isEnd or mode != .All or first.depth < depth or first.kind == .SymRightCurly
                }

                if isEnd
                {
                    .flushGroup(mode, isGrid)
                }
            }

            if not isMember or (not isGrid and not .canMove(anchor))
            {
                continue
            }

            if .group.count == 0
            {
                depth  = .model.pieces[line.start].depth
                indent = line.indent
            }

            .group.add(isGrid ? cast(u32, i) : anchor)
        }

        .flushGroup(mode, isGrid)
    }

    // Returns whether a line that is not in a group leaves it open.
    mtd const isNeutral(category: Category, line: *const AlignedLine)->bool
    {
        let first = ref .model.pieces[line.start]
        return (line.start == line.end and isAccessModifier(first.kind)) or (category == .Aliases and first.has(.AttrOpen))
    }

    mtd flushGroup(mode: AlignMode, isGrid: bool)
    {
        if .group.count == 0
        {
            return
        }

        if not isGrid
        {
            .anchors.clear()
            for piece in .group
            {
                .addAnchor(piece)
            }

            .flushAnchors(mode)
        }
        else
        {
            // The types come first: they move the initializers.
            .anchors.clear()
            for i in .group
            {
                .addAnchor(.findAfter(ref .lines[i], .DeclColon))
            }

            .flushAnchors(mode)
            .anchors.clear()
            for i in .group
            {
                .addAnchor(.find(ref .lines[i], .InitAssign))
            }

            .flushAnchors(mode)
        }

        .group.clear()
    }

    mtd const canMove(piece: u32)->bool => .model.canEditGap(piece) and not .model.hasBreak(piece)

    mtd addAnchor(piece: u32)
    {
        if piece != NoPiece and .canMove(piece)
        {
            .anchors.add(Anchor{piece: piece})
        }
    }

    mtd flushAnchors(mode: AlignMode)
    {
        if mode == .None
        {
            .setAllSpaces(1)
        }
        else
        {
            .alignAnchors(1, 0, .model.options.alignOutlierGap)
        }
    }

    mtd setAllSpaces(spaces: u32)
    {
        for anchor in .anchors where .model.gapColumns(anchor.piece) != spaces
        {
            .model.setSpaces(anchor.piece, spaces)
        }
    }

    // Puts the anchors at the same column, at least `spaces` after the previous piece.
    //
    // An outlier further than `outlierGap` from the others keeps the least spaces.
    // The column gets down to `maxColumn` when it can, zero for no maximum.
    mtd alignAnchors(spaces, maxColumn, outlierGap: u32)
    {
        var target = 0_u32
        for ref anchor in .anchors
        {
            anchor.previous  = .model.columnOf(anchor.piece) - .model.gapColumns(anchor.piece)
            anchor.natural   = anchor.previous + spaces
            anchor.isAligned = true
        }

        if outlierGap != 0 and .anchors.count >= 2
        {
            .excludeOutliers(outlierGap)
        }

        for anchor in .anchors where anchor.isAligned
        {
            target = Math.max(target, anchor.natural)
        }

        if maxColumn != 0 and target != 0
        {
            target = Math.min(target, Math.max(maxColumn, target - spaces + 1))
        }

        for anchor in .anchors
        {
            var wanted = .model.gapColumns(anchor.piece)
            if anchor.isAligned
            {
                wanted = target > anchor.previous ? target - anchor.previous : wanted
            }
            else
            {
                wanted = maxColumn != 0 ? Math.min(spaces, Math.max(maxColumn, anchor.previous + 1) - anchor.previous) : spaces
            }

            if wanted != .model.gapColumns(anchor.piece)
            {
                .model.setSpaces(anchor.piece, wanted)
            }
        }
    }

    // Removes the lowest and the highest columns while they are too far from the next ones.
    mtd excludeOutliers(outlierGap: u32)
    {
        .order.clear()
        for i in cast(u32, .anchors.count)
        {
            var at = .order.count
            .order.add(i)
            while at != 0 and .anchors[.order[at - 1]].natural > .anchors[i].natural
            {
                .order[at] = .order[at - 1]
                at         -= 1
            }

            .order[at] = i
        }

        var first = 0_u64
        var last  = .order.count - 1
        while last > first
        {
            let top    = .anchors[.order[last]].natural - .anchors[.order[last - 1]].natural
            let bottom = .anchors[.order[first + 1]].natural - .anchors[.order[first]].natural
            if Math.max(top, bottom) <= outlierGap
            {
                break
            }

            if top >= bottom
            {
                .anchors[.order[last]].isAligned = false
                last -= 1
            }
            else
            {
                .anchors[.order[first]].isAligned = false
                first += 1
            }
        }

        if last == first
        {
            .anchors[.order[first]].isAligned = false
        }
    }

    // Aligns the comments that end neighbour lines.
    mtd alignComments()
    {
        let options = ref .model.options
        let spaces  = Math.max(options.trailingCommentMinSpaces, 1)
        var indent  = 0_u32
        .anchors.clear()
        for ref line in .lines
        {
            let isTrailing = line.end != line.start and
                             .model.pieces[line.end].comment != .None and
                             .model.canEditGap(line.end)
            // A standalone attribute belongs to the declaration below it.
            let isAttribute = line.hasAttribute and
                              .model.pieces[line.start].has(.AttrOpen) and
                              .model.pieces[line.end].has(.AttrClose)
            let column = isTrailing or isAttribute ? .model.indentColumns(line.start) : 0_u32     // The line can have moved
            if line.breaks > 1 or not (isTrailing or isAttribute) or column != indent
            {
                .flushComments(spaces)
            }

            if isTrailing
            {
                indent = column
                .addAnchor(line.end)
            }
        }

        .flushComments(spaces)
    }

    mtd flushComments(spaces: u32)
    {
        let options = ref .model.options
        if options.alignTrailingComments == .Yes
        {
            .alignAnchors(spaces, options.trailingCommentMaxColumn, options.alignOutlierGap)
        }
        else
        {
            .setAllSpaces(spaces)
        }

        .anchors.clear()
    }

    // Moves the continuation lines with the piece they follow.
    //
    // In the order of the lines, the earlier ones are at their final column.
    mtd moveHangingLines()
    {
        var open   = NoPiece
        var column = 0_u32
        for hanging in .model.hangingLines
        {
            let line = hanging.lineStart
            if not .model.canEditGap(line) or
               not .model.hasBreak(line) or
               .model.pieces[hanging.open].removed
            {
                continue
            }

            if hanging.open != open
            {
                open   = hanging.open
                column = .model.columnOf(open)
            }

            if column + hanging.offset != .model.indentColumns(line)
            {
                .model.setBreak(line, .model.breaksBefore(line), .model.indentTo(column + hanging.offset))

                // A line can hold the piece it follows, which moves with it.
                open = open >= line ? NoPiece : open
            }
        }
    }
}

private func startRoleOf(category: Category)->Roles
{
    switch category
    {
    case .Declarations: return .VarDeclStart
    case .StructFields: return .FieldDeclStart
    case .Constants:    return .ConstDeclStart
    case .Aliases:      return .AliasDeclStart
    case .TaggedCases:  return .TaggedCaseColon
    case .Assignments:  return .AssignStart
    case .EnumValues:   return .EnumValueStart
    case .FatArrows:    return .FuncDeclStart
    case .CaseBodies:   return .CaseLabel
    case .Attributes:   return .AttrOpen
    }
}

// Aligns the elements of arrays whose rows are `{ ... }` literals on one line each.
private impl Aligner
{
    mtd alignArrays()
    {
        for i in .model.count()
        {
            let open = ref .model.pieces[i]
            if open.kind != .SymLeftBracket or open.removed or open.frozen or open.match == NoPiece
            {
                continue
            }

            let columns = .collectCells(i + 1, open.match, open.depth + 1)
            if columns < 2 or .cells.count < 2 * columns
            {
                continue
            }

            // Each column moves the next ones.
            for column in 1 until columns
            {
                .anchors.clear()
                var cell = column
                while cell < .cells.count
                {
                    .anchors.add(Anchor{piece: .cells[cell]})
                    cell += columns
                }

                .alignAnchors(1, 0, 0)
            }
        }
    }

    // Collects the elements of an array. Returns how many each row has, zero when the array has another form.
    mtd collectCells(first, close, depth: u32)->u64
    {
        var columns = 0_u64
        var i       = first
        .cells.clear()
        while i < close
        {
            let piece = ref .model.pieces[i]
            if piece.removed
            {
                i += 1
                continue
            }

            if piece.depth != depth
            {
                return 0
            }

            if piece.kind == .SymComma
            {
                i += 1
                continue
            }

            if piece.kind != .SymLeftCurly or
               piece.match == NoPiece or
               piece.match >= close or
               not .model.hasStart(i)
            {
                return 0
            }

            let start = .cells.count
            if not .collectRow(i, piece.match, depth + 1)
            {
                return 0
            }

            let count = .cells.count - start
            if count < 2 or (start != 0 and count != columns)
            {
                return 0
            }

            columns = count
            i       = piece.match + 1
        }

        return columns
    }

    mtd collectRow(open, close, depth: u32)->bool
    {
        var isFirst = true
        for i in open + 1 to close
        {
            let piece = ref .model.pieces[i]
            if piece.removed
            {
                continue
            }

            if .model.hasBreak(i) or piece.comment != .None
            {
                return false
            }

            if i == close
            {
                break
            }

            if isFirst
            {
                .cells.add(i)
                isFirst = false
            }
            else if piece.kind == .SymComma and piece.depth == depth
            {
                let next = .model.next(i)
                if next < close
                {
                    if not .model.canEditGap(next)
                    {
                        return false
                    }

                    .cells.add(next)
                }
            }
        }

        return true
    }
}
