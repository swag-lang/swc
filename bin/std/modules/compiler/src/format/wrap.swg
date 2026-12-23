#global internal
#global namespace Formatting

using Core

// Stands for a column that is not known.
private const NoColumn = Swag.U32.Max

private enum LineMode: u8
{
    Unchanged
    Single
    Multi
}

// Gathers the options of one family of lists.
private struct ListPolicy
{
    forceSingle:   Toggle
    sourceSelects: Toggle
    hugLast:       Toggle
    layout:        ListLayout
    binPack:       BinPackStyle
    columnLimit:   u32
}

private struct ItemList
{
    open:       u32
    close:      u32
    firstItem:  u32     // In `items`
    itemCount:  u32
    policy:     ListPolicy
    mode:       LineMode
    isEditable: bool
    hasComment: bool
    canJoin:    bool
    isLiteral:  bool
    isHugged:   bool     // Only the last item, a block, spans lines
}

// Holds an `and` or an `or`, and the operand after it.
private struct Boundary
{
    operation: u32
    operand:   u32
}

// Holds the operands of a logical expression, at one depth.
private struct LogicalChain
{
    first:         u32
    last:          u32
    firstBoundary: u32     // In `boundaries`
    count:         u32
    mode:          LineMode
    isEditable:    bool
    hasComment:    bool
    canJoin:       bool
    isKept:        bool     // Stays on several lines
}

private struct SortedIndex
{
    key:     u64
    index:   u32
    isChain: bool
}

private struct PendingWrap
{
    line:           u32
    anchor        = NoPiece     // First operand of the wrapped expression
    indent:         TextSpan
    isContinuation: bool
}

// Holds the best way to put the first values of a `case` on lines.
private struct CaseRow
{
    lines:    u32
    cost:     u64     // Sum of the squared widths
    previous: u32     // First value of the last line
}

// Breaks and joins the lines of lists, logical expressions and `case` values.
//
// Each construct is arranged alone, from the inside to the outside.
// With a column limit, a long line breaks at the highest place of its expression that fits.
private struct Wrapper
{
    model:      *Model
    lists:      Array!{ItemList}
    items:      Array!{u32}
    chains:     Array!{LogicalChain}     // One per logical expression of the model, when their options ask for it
    boundaries: Array!{Boundary}

    sorted:  Array!{SortedIndex}
    guarded: Array!{u32}             // End of the last arranged expression of each depth
    breaks:  Array!{u32}             // Pieces to put on their own line
    saved:   Array!{Gap}
    columns: Array!{PieceColumn}     // Pieces of the current line
    rows:    Array!{CaseRow}
}

func arrangeWraps(model: *Model)
{
    let options = ref model.options
    var wrapper = Wrapper{model}
    wrapper.collectLists()
    wrapper.collectChains()

    // The new breaks take part in the choice of the lists around them.
    let onOperator = options.breakBeforeBinaryOperators
    let onLogical  = options.logicalOperatorBreakPosition
    wrapper.splitChains(model.bitwiseExpressions.toSlice(), options.bitwiseChainColumnLimit, onOperator, false)
    wrapper.splitChains(model.logicalExpressions.toSlice(), options.logicalChainColumnLimit, onLogical == .Preserve ? onOperator : onLogical, true)

    wrapper.chooseModes()
    wrapper.prepareLists()
    wrapper.prepareChains()
    wrapper.wrapLongLines()
    wrapper.finishLists()
    wrapper.finishChains()
    wrapper.wrapCaseValues()
    model.sortHangingLines()
}

private impl Wrapper
{
    mtd const itemsOf(list: *const ItemList)->[..] const u32 => .items.toSlice()[list.firstItem until list.firstItem + list.itemCount]
    mtd const boundariesOf(chain: *const LogicalChain)->[..] const Boundary => .boundaries.toSlice()[chain.firstBoundary until chain.firstBoundary + chain.count]

    mtd const policyOf(piece: *const Piece)->ListPolicy
    {
        let options = ref .model.options
        var result: ListPolicy
        if piece.has(.CallOpenParen)
        {
            result.forceSingle   = options.forceSingleLineArgumentLists
            result.sourceSelects = options.sourceSelectsArgumentLayout
            result.hugLast       = options.hugTrailingBlockArgument
            result.layout        = options.argumentListLayout
            result.binPack       = options.binPackArguments
            result.columnLimit   = options.singleLineArgumentColumnLimit
        }
        else if piece.has(.LiteralOpen)
        {
            result.forceSingle   = options.forceSingleLineLiteralLists
            result.sourceSelects = options.sourceSelectsLiteralLayout
            result.hugLast       = options.hugTrailingBlockItem
            result.layout        = options.literalListLayout
            result.binPack       = options.binPackLiteralItems
        }
        else
        {
            result.forceSingle   = options.forceSingleLineParameterLists
            result.sourceSelects = options.sourceSelectsParameterLayout
            result.layout        = options.parameterListLayout
            result.binPack       = options.binPackParameters
        }

        return result
    }

    mtd collectLists()
    {
        for i in .model.count()
        {
            let open = ref .model.pieces[i]
            if open.removed or open.match == NoPiece or not open.has(Roles.CallOpenParen | Roles.DeclOpenParen | Roles.LiteralOpen)
            {
                continue
            }

            if .model.pieces[open.match].has(.DestructuringClose)
            {
                continue
            }

            let policy   = .policyOf(open)
            let isRuled  = policy.forceSingle == .Yes or policy.sourceSelects != .Preserve or policy.hugLast == .Yes
            let isShaped = policy.layout != .Preserve or policy.binPack != .Preserve or policy.columnLimit != 0
            if isRuled or isShaped
            {
                let first = cast(u32, .items.count)
                .collectItems(i, open)
                .lists.add(ItemList{open: i, close: open.match, firstItem: first, itemCount: cast(u32, .items.count) - first, policy: policy, isLiteral: open.has(.LiteralOpen)})
            }
        }
    }

    mtd collectItems(index: u32, open: *const Piece)
    {
        var i = .model.next(index)
        if i == NoPiece or i == open.match
        {
            return
        }

        .items.add(i)
        while i < open.match
        {
            let next  = .model.next(i)
            let piece = ref .model.pieces[i]
            if piece.kind == .SymComma and piece.depth == open.depth + 1 and not piece.has(.ClosureCaptureComma) and next < open.match
            {
                .items.add(next)
            }

            i = next
        }
    }

    mtd collectChains()
    {
        let options  = ref .model.options
        let isRuled  = options.forceSingleLineLogicalExpressions == .Yes or options.sourceSelectsLogicalExpressionLayout != .Preserve
        let isShaped = options.logicalExpressionLayout != .Preserve or options.logicalOperatorBreakPosition != .Preserve or options.logicalOperandPacking != .Preserve
        if not isRuled and not isShaped
        {
            return
        }

        for ref expression in .model.logicalExpressions
        {
            let start = cast(u32, .boundaries.count)
            let depth = .model.pieces[expression.rootOperator].depth
            for i in expression.first to expression.last
            {
                let piece = ref .model.pieces[i]
                if piece.depth == depth and piece.has(.LogicalOp)
                {
                    let operand = .model.nextCode(i)
                    if operand <= expression.last
                    {
                        .boundaries.add(Boundary{i, operand})
                    }
                }
            }

            .chains.add(LogicalChain{expression.first, expression.last, start, cast(u32, .boundaries.count) - start})
        }
    }

    // Returns whether a kept piece after `first`, up to `last`, starts a line.
    mtd const spansLines(first, last: u32)->bool
    {
        for i in first + 1 to last where .model.hasBreak(i) and not .model.pieces[i].removed
        {
            return true
        }

        return false
    }

    // Returns whether a line break of the source stands after `first`, up to `last`.
    mtd const hadBreak(first, last: u32)->bool
    {
        for i in first + 1 to last where .model.gaps[i].wasBreak
        {
            return true
        }

        return false
    }

    mtd const spaceIf(option: Toggle)->u32 => option == .Yes ? 1 : 0
    mtd const spacesAfterComma()->u32 => .model.options.spaceAfterComma != .No ? 1 : 0

    mtd const spacesAfterOpen(list: *const ItemList)->u32
    {
        switch .model.pieces[list.open].kind
        {
        case .SymLeftBracket: return .spaceIf(.model.options.spaceInsideBrackets)
        case .SymLeftCurly:   return .spaceIf(.model.options.spaceInsideBraces)
        default:              return .spaceIf(.model.options.spaceInsideParentheses)
        }
    }

    mtd const spacesBeforeClose(list: *const ItemList)->u32
    {
        let options = ref .model.options
        let isEmpty = list.itemCount == 0
        switch .model.pieces[list.close].kind
        {
        case .SymRightBracket: return .spaceIf(options.spaceInsideBrackets)
        case .SymRightCurly:   return .spaceIf(isEmpty ? options.spaceInEmptyBraces : options.spaceInsideBraces)
        default:               return .spaceIf(isEmpty ? options.spaceInEmptyParentheses : options.spaceInsideParentheses)
        }
    }

    // Returns the column one step after the indent of the line of `piece`.
    mtd const continuationColumn(piece: u32)->u32 => .model.indentColumns(piece) + Math.max(.model.options.continuationIndentWidth, 1)

    // Puts a piece at the start of a line, at a column.
    mtd breakAt(piece, column: u32) { .model.setBreak(piece, 1, .model.indentTo(column)) }

    // Puts a piece back on the previous line when it starts one.
    mtd joinAt(piece, spaces: u32)
    {
        if .model.hasBreak(piece)
        {
            .model.setSpaces(piece, spaces)
        }
    }
}

// Splits the long chains of one operator.
private impl Wrapper
{
    // Puts each operand of the chains wider than `columnLimit` on its own line.
    //
    // A chain that has a break keeps its lines.
    mtd splitChains(expressions: [..] const Expression, columnLimit: u32, style: OperatorWrapStyle, areLogical: bool)
    {
        if columnLimit == 0 or style == .None or expressions.count == 0
        {
            return
        }

        .sorted.clear()
        for ref expression, i in expressions
        {
            .sorted.add(SortedIndex{(cast(u64, expression.first) << 32) | (Swag.U32.Max - expression.last), cast(u32, i), areLogical})
        }

        .sorted.sort(func||(a, b) => a.key <=> b.key)
        .guarded.clear()
        var frozenEnd = 0_u32
        for entry in .sorted
        {
            let expression = expressions[entry.index]
            let depth      = .model.pieces[expression.rootOperator].depth
            while .guarded.count <= depth
            {
                .guarded.add(0)
            }

            // A chain in parentheses is independent from the one around it.
            if expression.last < frozenEnd or expression.last < .guarded[depth]
            {
                continue
            }

            var hasBreak: bool
            if not .findBreaks(expression, style, ref hasBreak, ref frozenEnd) or .breaks.count < 2 or .isForcedSingle(expression)
            {
                continue
            }

            if not hasBreak and not .splitChain(expression, columnLimit)
            {
                continue
            }

            if areLogical and entry.index < .chains.count
            {
                .chains[entry.index].isKept = true
            }

            .guarded[depth] = expression.last + 1
        }
    }

    // Collects the pieces that start the operands. Returns whether the chain can be split.
    mtd findBreaks(expression: Expression, style: OperatorWrapStyle, hasBreak: *bool, frozenEnd: *u32)->bool
    {
        let root      = ref .model.pieces[expression.rootOperator]
        let isLogical = root.has(.LogicalOp)
        .breaks.clear()
        for i in expression.first to expression.last
        {
            let piece = ref .model.pieces[i]
            if i != expression.first and .model.hasBreak(i)
            {
                deref hasBreak       = true
                .guarded[root.depth] = expression.last + 1
            }

            if piece.comment != .None or not .model.canEditGap(i)
            {
                deref frozenEnd = expression.last + 1
                return false
            }

            if piece.depth != root.depth
            {
                continue
            }

            if piece.kind == root.kind and piece.has(.BinaryOp)
            {
                .breaks.add(style == .Before ? i : .model.next(i))
            }

            // The author groups the operands of mixed `and` and `or`.
            if isLogical and piece.kind != root.kind and piece.has(.LogicalOp)
            {
                .guarded[root.depth] = expression.last + 1
                return false
            }
        }

        return true
    }

    // Returns whether a construct around an expression must stay on one line.
    mtd const isForcedSingle(expression: Expression)->bool
    {
        let options = ref .model.options
        if options.forceSingleLineArgumentLists == .Yes or options.forceSingleLineLiteralLists == .Yes or options.forceSingleLineParameterLists == .Yes
        {
            for ref list in .lists where list.policy.forceSingle == .Yes and list.open < expression.first and list.close > expression.last
            {
                return true
            }
        }

        if options.forceSingleLineLogicalExpressions == .Yes
        {
            for ref chain in .chains where chain.count != 0 and chain.first <= expression.first and chain.last >= expression.last
            {
                return true
            }
        }

        return false
    }

    // Splits a chain on one line when it is too wide. Returns whether it is.
    //
    // The text around the chain does not count: a long call does not split a short argument.
    mtd splitChain(expression: Expression, columnLimit: u32)->bool
    {
        let column = .model.columnOf(expression.first)
        let last   = .model.columnOf(expression.last)
        let end    = last + .model.columnsOf(.model.textOf(expression.last), last)
        if .model.indentColumns(expression.first) + end - column <= columnLimit
        {
            return false
        }

        for piece in .breaks
        {
            .breakAt(piece, column)
            .model.addHangingLine(piece, expression.first, 0)
        }

        return true
    }
}

// Chooses between one line and several.
private impl Wrapper
{
    mtd chooseModes()
    {
        .sorted.clear()
        for ref list, i in .lists
        {
            .sorted.add(SortedIndex{(cast(u64, list.close - list.open) << 32) | (Swag.U32.Max - list.open), cast(u32, i), false})
        }

        for ref chain, i in .chains where chain.count != 0
        {
            .sorted.add(SortedIndex{(cast(u64, chain.last - chain.first) << 32) | (Swag.U32.Max - chain.first), cast(u32, i), true})
        }

        // The inner constructs come first, so that the outer ones can join after them.
        .sorted.sort(func||(a, b) => a.key <=> b.key)
        for entry in .sorted
        {
            if entry.isChain
            {
                .inspectChain(ref .chains[entry.index])
                .chooseChainMode(ref .chains[entry.index])
            }
            else
            {
                .inspectList(ref .lists[entry.index])
                .chooseListMode(ref .lists[entry.index])
            }
        }
    }

    mtd const inspectList(list: *ItemList)
    {
        let items = .itemsOf(list)
        var next  = 0_u64
        list.isEditable = .model.canEditPiece(list.open) and .model.canEditPiece(list.close)
        list.canJoin    = list.isEditable
        for i in list.open + 1 to list.close
        {
            let isItem = next < items.count and items[next] == i
            next += isItem ? 1 : 0
            let piece = ref .model.pieces[i]
            if piece.removed
            {
                continue
            }

            if piece.comment != .None
            {
                list.hasComment = true
                list.canJoin    = false
            }

            if piece.frozen or .model.gaps[i].frozen
            {
                list.isEditable = false
                list.canJoin    = false
            }

            // The breaks of the inner constructs keep the list on several lines.
            if not isItem and i != list.close and .model.hasBreak(i)
            {
                list.canJoin = false
            }
        }
    }

    mtd const inspectChain(chain: *LogicalChain)
    {
        let boundaries = .boundariesOf(chain)
        var next       = 0_u64
        chain.isEditable = .model.canEditPiece(chain.first) and .model.canEditPiece(chain.last)
        chain.canJoin    = chain.isEditable
        for i in chain.first + 1 to chain.last
        {
            while next < boundaries.count and boundaries[next].operand < i
            {
                next += 1
            }

            let isBoundary = next < boundaries.count and (boundaries[next].operation == i or boundaries[next].operand == i)
            let piece      = ref .model.pieces[i]
            if piece.removed
            {
                continue
            }

            if piece.comment != .None
            {
                chain.hasComment = true
                chain.canJoin    = false
            }

            if piece.frozen or .model.gaps[i].frozen
            {
                chain.isEditable = false
                chain.canJoin    = false
            }

            if not isBoundary and .model.hasBreak(i)
            {
                chain.canJoin = false
            }
        }
    }

    mtd chooseListMode(list: *ItemList)
    {
        if not list.isEditable
        {
            return
        }

        list.isHugged = .canHug(list)
        if list.isHugged
        {
            list.mode = .Multi
            return
        }

        if list.policy.forceSingle == .Yes
        {
            if list.canJoin
            {
                .joinList(list)
                list.mode = .Single
            }

            return
        }

        list.mode = list.policy.sourceSelects == .Preserve ? LineMode.Unchanged : LineMode.Multi
        if list.policy.sourceSelects == .Yes
        {
            let fits = list.policy.columnLimit == 0 or .fits(list.open, list.policy.columnLimit)
            if list.canJoin and fits and .startsOnOneLine(list)
            {
                .joinList(list)
                list.mode = .Single
            }
        }
        else if list.policy.sourceSelects == .No and list.canJoin
        {
            .saveGaps(list.open, list.close)
            .joinList(list)
            if .fits(list.open, list.policy.columnLimit != 0 ? list.policy.columnLimit : .model.options.columnLimit)
            {
                list.mode = .Single
            }
            else
            {
                .restoreGaps(list.open)
            }
        }
    }

    mtd chooseChainMode(chain: *LogicalChain)
    {
        let options = ref .model.options
        if not chain.isEditable
        {
            return
        }

        if options.forceSingleLineLogicalExpressions == .Yes
        {
            if chain.canJoin
            {
                .joinChain(chain)
                chain.mode = .Single
            }

            return
        }

        let sourceSelects = options.sourceSelectsLogicalExpressionLayout
        chain.mode = sourceSelects == .Preserve and not chain.isKept ? LineMode.Unchanged : LineMode.Multi
        if chain.isKept or not chain.canJoin
        {
            return
        }

        if sourceSelects == .Yes
        {
            if not .hadBreak(chain.first, .boundariesOf(chain)[0].operand)
            {
                .joinChain(chain)
                chain.mode = .Single
            }
        }
        else if sourceSelects == .No
        {
            .saveGaps(chain.first, chain.last)
            .joinChain(chain)
            if .fits(chain.first, options.columnLimit)
            {
                chain.mode = .Single
            }
            else
            {
                .restoreGaps(chain.first)
            }
        }
    }

    // Returns whether the line of `piece` fits a limit, where zero is no limit.
    mtd const fits(piece, limit: u32)->bool => limit == 0 or .model.lineColumns(.model.lineStartOf(piece)) <= limit

    // Returns whether the first two items of a list share a line of the source.
    //
    // A literal must be on one line as a whole: a table has several items on each of its rows.
    mtd const startsOnOneLine(list: *const ItemList)->bool
    {
        if list.itemCount < 2
        {
            return true
        }

        let items = .itemsOf(list)
        return list.isLiteral ? not .hadBreak(list.open, list.close) : not .hadBreak(items[0], items[1])
    }

    // Returns whether the items can stay on the line of the bracket, with a last item that spans lines.
    mtd const canHug(list: *const ItemList)->bool
    {
        if list.policy.hugLast != .Yes or list.hasComment or list.itemCount < 2
        {
            return false
        }

        let items = .itemsOf(list)
        let last  = items[items.count - 1]
        if not isBlockItem(.model.pieces[last].kind) or not .model.canEditGap(last)
        {
            return false
        }

        var next = 0_u64
        for i in list.open + 1 until last
        {
            let isItem = items[next] == i
            next += isItem ? 1 : 0
            if not .model.pieces[i].removed and (isItem ? not .model.canEditGap(i) : .model.hasBreak(i))
            {
                return false
            }
        }

        // A break before the closing bracket does not make the last item span lines.
        var end = .model.previous(list.close)
        if .model.pieces[end].kind == .SymComma
        {
            end = .model.previous(end)
        }

        return .spansLines(last, end)
    }

    mtd joinList(list: *const ItemList)
    {
        .joinItems(list)
        .joinAt(list.close, .spacesBeforeClose(list))
    }

    mtd joinItems(list: *const ItemList)
    {
        for item, i in .itemsOf(list)
        {
            .joinAt(item, i == 0 ? .spacesAfterOpen(list) : .spacesAfterComma())
        }
    }

    mtd joinChain(chain: *const LogicalChain)
    {
        for boundary in .boundariesOf(chain)
        {
            .joinAt(boundary.operation, 1)
            .joinAt(boundary.operand, 1)
        }
    }

    // Keeps the gaps after `first`, up to `last`.
    mtd saveGaps(first, last: u32)
    {
        .saved.clear()
        for i in first + 1 to last
        {
            .saved.add(.model.gaps[i])
        }
    }

    mtd restoreGaps(first: u32)
    {
        for gap, i in .saved
        {
            .model.gaps[first + 1 + i] = gap
        }
    }
}

// Returns whether an item that starts with this token can hold a block.
private func isBlockItem(kind: TokenKind)->bool
{
    return kind == .SymLeftBracket or kind == .SymLeftCurly or kind == .KwdFunc or kind == .CompilerCode
}

// Lays out the lists on several lines.
private impl Wrapper
{
    mtd prepareLists()
    {
        for ref list in .lists where list.mode != .Single
        {
            if list.mode == .Multi or .spansLines(list.open, list.close)
            {
                .shapeList(list)
            }

            .packList(list)
        }
    }

    // Puts the first item on the line of the bracket or on the next one.
    mtd shapeList(list: *const ItemList)
    {
        if list.isHugged
        {
            .joinItems(list)
            return
        }

        if list.policy.layout == .Preserve or list.itemCount == 0 or list.hasComment
        {
            return
        }

        let first = .items[list.firstItem]
        if not .model.canEditGap(first)
        {
            return
        }

        let isHanging = list.policy.layout == .HangingIndent or list.policy.layout == .HangingAlign
        if isHanging and not .startsOnNextLine(list)
        {
            .joinAt(first, .spacesAfterOpen(list))
        }
        else
        {
            .breakAt(first, .continuationColumn(list.open))
        }
    }

    // Returns whether the items of a literal start on the line after its bracket in the source.
    mtd const startsOnNextLine(list: *const ItemList)->bool => list.isLiteral and list.itemCount != 0 and .model.gaps[.items[list.firstItem]].wasBreak

    // Fills the lines of a list that has several, with one break left.
    mtd packList(list: *const ItemList)
    {
        if list.isHugged or list.policy.binPack != .Pack or list.hasComment or not .spansLines(list.open, list.close)
        {
            return
        }

        let kept = .packedBreakOf(list)
        for item, i in .itemsOf(list) where item != kept and .model.canEditGap(item)
        {
            .joinAt(item, i == 0 ? .spacesAfterOpen(list) : .spacesAfterComma())
        }
    }

    mtd const packedBreakOf(list: *const ItemList)->u32
    {
        let items = .itemsOf(list)
        if items.count == 0
        {
            return NoPiece
        }

        switch list.policy.layout
        {
        case .Vertical, .Block:
            return items[0]

        case .HangingIndent, .HangingAlign:
            if items.count > 1
            {
                return items[1]
            }

        case .Preserve:
            break
        }

        for item in items where .model.hasBreak(item)
        {
            return item
        }

        return NoPiece
    }

    mtd finishLists()
    {
        for ref list in .lists where list.mode != .Single and .spansLines(list.open, list.close)
        {
            .shapeList(list)
            .alignItems(list)
            .placeClose(list)
            for i in list.itemCount
            {
                .indentItem(list, i)
            }

            .hangItems(list)
        }
    }

    // Returns the column of the first item when it follows the bracket on its line.
    mtd const firstItemColumn(list: *const ItemList)->u32
    {
        let next = .model.next(list.open)
        return next == NoPiece or .model.hasBreak(next) ? NoColumn : .model.columnOf(next)
    }

    mtd itemIndent(list: *const ItemList)->TextSpan
    {
        if list.policy.layout == .HangingAlign and not .startsOnNextLine(list)
        {
            let column = .firstItemColumn(list)
            return .model.indentTo(column != NoColumn ? column : .model.columnOf(list.open) + 1)
        }

        if list.policy.layout == .Preserve
        {
            for item in .itemsOf(list) where .model.hasBreak(item)
            {
                return .model.indentOf(item)
            }
        }

        return .model.indentTo(.continuationColumn(list.open))
    }

    // Breaks before each item when the style asks for it, and aligns the ones that start a line.
    mtd alignItems(list: *const ItemList)
    {
        let isSplit   = list.policy.binPack == .OnePerLine
        let isAligned = list.policy.layout != .Preserve
        if list.isHugged or list.hasComment or (not isSplit and not isAligned)
        {
            return
        }

        let indent = .itemIndent(list)
        for item, i in .itemsOf(list) where .model.canEditGap(item)
        {
            if (isSplit and i != 0) or (isAligned and .model.hasBreak(item))
            {
                .model.setBreak(item, 1, indent)
            }
        }
    }

    mtd placeClose(list: *const ItemList)
    {
        if list.hasComment or not .model.canEditGap(list.close)
        {
            return
        }

        if list.policy.layout == .Block
        {
            .model.setBreak(list.close, 1, .model.indentOf(list.open))
        }
        else if list.policy.layout != .Preserve
        {
            .joinAt(list.close, .spacesBeforeClose(list))
        }
    }

    // Returns the piece that starts the value of an item, which can have a name.
    mtd const valueOf(item: u32)->u32
    {
        let colon = .model.nextCode(item)
        if colon == NoPiece or not .model.pieces[colon].has(.NamedArgumentColon)
        {
            return item
        }

        let value = .model.nextCode(colon)
        return value == NoPiece ? item : value
    }

    // Indents the lines of a block that is an item, from the line where the item starts.
    mtd indentItem(list: *const ItemList, index: u32)
    {
        let items  = .itemsOf(list)
        let item   = items[index]
        let value  = ref .model.pieces[.valueOf(item)]
        let isLast = index + 1 == list.itemCount
        if not isBlockItem(value.kind) or (not .model.hasBreak(item) and not (list.isHugged and isLast))
        {
            return
        }

        let end = .model.previous(isLast ? list.close : items[index + 1])
        if end == NoPiece or end <= item
        {
            return
        }

        const Structural = Roles.StmtStart | Roles.CaseLabel | Roles.AttrOpen | Roles.ElseKeyword | Roles.EnumValueStart | Roles.FieldDeclStart | Roles.BlockOpen | Roles.BlockClose | Roles.LiteralOpen | Roles.LiteralClose | Roles.DestructuringClose | Roles.WhereKeyword
        let base      = .model.indentColumns(item)
        let depth     = .model.pieces[item].depth
        let width     = Math.max(.model.options.indentWidth, 1)
        let isBracket = value.kind == .SymLeftBracket or value.kind == .SymLeftCurly
        var shift     = 0_s32
        for i in item + 1 to end
        {
            if not .model.hasBreak(i) or not .model.canEditGap(i)
            {
                continue
            }

            let piece   = ref .model.pieces[i]
            let isClose = isCloser(piece.kind)
            let current = .model.indentColumns(i)
            var wanted  = current
            if isClose or piece.has(Structural) or (isBracket and piece.depth == depth + 1)
            {
                let level = isClose and piece.match != NoPiece ? .model.pieces[piece.match].depth : piece.depth
                wanted = base + (level > depth ? level - depth : 0_u32) * width
                shift  = cast(s32, wanted) - cast(s32, current)
            }
            else
            {
                wanted = cast(u32, Math.max(cast(s32, current) + shift, 0))
            }

            if wanted != current
            {
                .model.setBreak(i, .model.breaksBefore(i), .model.indentTo(wanted))
            }
        }
    }

    // Ties the lines of the items to their bracket, which alignment can still move.
    mtd hangItems(list: *const ItemList)
    {
        if list.isHugged or list.policy.layout != .HangingAlign or .startsOnNextLine(list)
        {
            return
        }

        let open   = .model.columnOf(list.open)
        let first  = .firstItemColumn(list)
        let offset = first != NoColumn and first > open ? first - open : 1_u32
        for item in .itemsOf(list) where .model.hasBreak(item) and .model.canEditGap(item)
        {
            .model.addHangingLine(item, list.open, offset)
        }
    }
}

// Lays out the logical expressions on several lines.
private impl Wrapper
{
    mtd const isBroken(boundary: Boundary)->bool => .model.hasBreak(boundary.operation) or .model.hasBreak(boundary.operand)

    mtd prepareChains()
    {
        for ref chain in .chains where chain.count != 0 and chain.mode != .Single
        {
            if chain.mode == .Multi or .spansLines(chain.first, chain.last)
            {
                let indent = .chainIndent(chain)
                .packChain(chain, indent)
                .normalizeChain(chain, indent)
            }
        }
    }

    mtd finishChains()
    {
        let packing = .model.options.logicalOperandPacking
        for ref chain in .chains where chain.count != 0 and chain.mode != .Single and .spansLines(chain.first, chain.last)
        {
            let indent = .chainIndent(chain)
            if packing == .OnePerLine or packing == .ByPrecedence
            {
                .splitBoundaries(chain, indent, packing == .ByPrecedence, chain.mode == .Multi ? 0_u32 : NoPiece)
            }

            .normalizeChain(chain, indent)
            .hangOperands(chain)
        }
    }

    mtd chainIndent(chain: *const LogicalChain)->TextSpan
    {
        let layout = .model.options.logicalExpressionLayout
        if layout == .HangingAlign
        {
            return .model.indentTo(.model.columnOf(chain.first))
        }

        if layout == .Preserve
        {
            for boundary in .boundariesOf(chain) where .isBroken(boundary)
            {
                return .model.indentOf(.model.hasBreak(boundary.operation) ? boundary.operation : boundary.operand)
            }
        }

        return .model.indentTo(.continuationColumn(chain.first))
    }

    mtd packChain(chain: *const LogicalChain, indent: TextSpan)
    {
        let packing = .model.options.logicalOperandPacking
        if packing == .Preserve or chain.hasComment or not chain.isEditable
        {
            return
        }

        var kept = chain.mode == .Multi ? 0_u32 : NoPiece
        for boundary, i in .boundariesOf(chain) where .isBroken(boundary)
        {
            kept = cast(u32, i)
            break
        }

        .joinChain(chain)
        if packing != .Pack
        {
            .splitBoundaries(chain, indent, packing == .ByPrecedence, kept)
        }
        else if kept != NoPiece
        {
            .breakBoundary(.boundariesOf(chain)[kept], indent)
        }
    }

    // Breaks at the boundary `kept`, and at each operator or at each `or` only.
    mtd splitBoundaries(chain: *const LogicalChain, indent: TextSpan, onlyOr: bool, kept: u32)
    {
        for boundary, i in .boundariesOf(chain)
        {
            if i == kept or not onlyOr or .model.pieces[boundary.operation].kind == .KwdOr
            {
                .breakBoundary(boundary, indent)
            }
        }
    }

    // Gives the breaks of a chain the same side of the operator and the same indent.
    mtd normalizeChain(chain: *const LogicalChain, indent: TextSpan)
    {
        for boundary in .boundariesOf(chain) where .isBroken(boundary)
        {
            .breakBoundary(boundary, indent)
        }
    }

    mtd breakBoundary(boundary: Boundary, indent: TextSpan)
    {
        let isBefore = .isBrokenBefore(boundary)
        .joinAt(isBefore ? boundary.operand : boundary.operation, 1)
        .model.setBreak(isBefore ? boundary.operation : boundary.operand, 1, indent)
    }

    // Returns whether the line breaks before the operator instead of after it.
    mtd const isBrokenBefore(boundary: Boundary)->bool
    {
        let position = .model.options.logicalOperatorBreakPosition
        if position == .Before or position == .After
        {
            return position == .Before
        }

        if .isBroken(boundary)
        {
            return .model.hasBreak(boundary.operation)
        }

        return .model.options.breakBeforeBinaryOperators == .Before
    }

    // Ties the lines of the operands to the first one, which alignment can still move.
    mtd hangOperands(chain: *const LogicalChain)
    {
        if .model.options.logicalExpressionLayout != .HangingAlign
        {
            return
        }

        for boundary in .boundariesOf(chain)
        {
            for piece in [boundary.operation, boundary.operand] where .model.hasBreak(piece) and .model.canEditGap(piece)
            {
                .model.addHangingLine(piece, chain.first, 0)
            }
        }
    }
}

// Wraps the lines over the column limit.
private impl Wrapper
{
    mtd wrapLongLines()
    {
        if .model.options.columnLimit == 0
        {
            return
        }

        .model.collectLineStarts()
        for line in .model.lineStarts
        {
            var pending  = PendingWrap{line: line}
            var isBroken = true
            while isBroken
            {
                isBroken = .wrapLine(ref pending)
            }
        }
    }

    // Breaks a line when it is too long, and moves `pending` to the new line.
    //
    // All the breaks of a statement share the indent of the first one.
    mtd wrapLine(pending: *PendingWrap)->bool
    {
        let width = .model.lineColumns(pending.line, ref .columns)
        if width <= .model.options.columnLimit or .columns.count < 2 or not .isLineEditable()
        {
            return false
        }

        let piece = .chooseBreak()
        if piece == NoPiece
        {
            return false
        }

        if pending.anchor == NoPiece
        {
            pending.anchor = .operandAnchorOf(piece)
        }

        if pending.anchor != NoPiece
        {
            for column in .columns where column.piece == pending.anchor
            {
                pending.indent = .model.indentTo(column.column)
                break
            }

            .model.addHangingLine(piece, pending.anchor, 0)
        }
        else if not pending.isContinuation
        {
            pending.indent = .wrapIndent(pending.line, piece)
        }

        .model.setBreak(piece, 1, pending.indent)
        pending.line           = piece
        pending.isContinuation = true
        return true
    }

    mtd const isLineEditable()->bool
    {
        for column in .columns where .model.pieces[column.piece].frozen or .model.gaps[column.piece].frozen
        {
            return false
        }

        return true
    }

    // Returns the piece of the line that a break at `columns[index]` moves, or `NoPiece` when none is allowed.
    mtd const breakAfter(index: u64)->u32
    {
        let options = ref .model.options
        let i       = .columns[index].piece
        let piece   = ref .model.pieces[i]
        let next    = index + 1 < .columns.count ? .columns[index + 1].piece : NoPiece
        var result  = NoPiece
        if piece.kind == .SymComma and not piece.has(.ClosureCaptureComma) and not .isInSingleList(i)
        {
            result = next
        }
        else if piece.has(.BinaryOp)
        {
            let style = .wrapStyleOf(i)
            result = style == .Before ? i : style == .After ? next : NoPiece
        }
        else if (piece.has(.TernaryOp) and options.breakBeforeTernaryOperators == .Yes) or (piece.has(.Arrow) and options.breakAfterReturnType == .Yes)
        {
            result = i
        }

        let isAllowed = result != NoPiece and result != .columns[0].piece and .model.pieces[result].comment == .None
        return isAllowed ? result : NoPiece
    }

    // Returns whether a comma separates the items of a list that stays on one line.
    mtd const isInSingleList(comma: u32)->bool
    {
        let depth = .model.pieces[comma].depth
        for ref list in .lists where list.mode == .Single and list.open < comma and list.close > comma and .model.pieces[list.open].depth + 1 == depth
        {
            return true
        }

        return false
    }

    mtd const wrapStyleOf(operation: u32)->OperatorWrapStyle
    {
        let options = ref .model.options
        if .model.pieces[operation].has(.LogicalOp)
        {
            let chain = .chainOf(operation)
            if chain != NoPiece
            {
                if .chains[chain].mode == .Single
                {
                    return .None
                }

                if options.logicalOperatorBreakPosition == .Before or options.logicalOperatorBreakPosition == .After
                {
                    return options.logicalOperatorBreakPosition
                }
            }
        }

        return options.breakBeforeBinaryOperators
    }

    // Returns the index of the smallest chain that has `piece` as an operator or as an operand after one.
    mtd const chainOf(piece: u32)->u32
    {
        var result = NoPiece
        for ref chain, i in .chains where chain.first <= piece and chain.last >= piece
        {
            if result != NoPiece and chain.last - chain.first >= .chains[result].last - .chains[result].first
            {
                continue
            }

            for boundary in .boundariesOf(chain) where boundary.operation == piece or boundary.operand == piece
            {
                result = cast(u32, i)
                break
            }
        }

        return result
    }

    // Returns the piece to put on the next line: the last that fits among the best places.
    //
    // The best places are the ones with the fewest brackets around, then with the loosest operator.
    mtd const chooseBreak()->u32
    {
        var bestDepth = Swag.U32.Max
        var bestRank  = Swag.U32.Max
        for i in .columns.count
        {
            let piece = ref .model.pieces[.columns[i].piece]
            let rank  = rankOf(piece.kind)
            if piece.depth > bestDepth or (piece.depth == bestDepth and rank >= bestRank) or .breakAfter(i) == NoPiece
            {
                continue
            }

            bestDepth = piece.depth
            bestRank  = rank
        }

        var result = NoPiece
        for item, i in .columns
        {
            let piece = ref .model.pieces[item.piece]
            if piece.depth != bestDepth or rankOf(piece.kind) != bestRank
            {
                continue
            }

            let candidate = .breakAfter(i)
            if candidate == NoPiece
            {
                continue
            }

            // A token before the break stays on the line.
            let end = candidate == item.piece ? item.column : item.column + .model.columnsOf(.model.textOf(item.piece), item.column)
            if result == NoPiece or end <= .model.options.columnLimit
            {
                result = candidate
            }
        }

        return result
    }

    // Returns the first operand of the statement when `piece` starts a new line of its operands.
    mtd const operandAnchorOf(piece: u32)->u32
    {
        if .model.options.alignOperands != .Yes
        {
            return NoPiece
        }

        let first    = ref .model.pieces[.columns[0].piece]
        var isBinary = false
        for item, i in .columns
        {
            let operation = ref .model.pieces[item.piece]
            if operation.depth == first.depth and operation.has(.BinaryOp) and .breakAfter(i) == piece
            {
                isBinary = true
                break
            }
        }

        if not isBinary
        {
            return NoPiece
        }

        for item, i in .columns where .model.pieces[item.piece].has(Roles.AssignOp | Roles.InitAssign)
        {
            return i + 1 < .columns.count ? .columns[i + 1].piece : NoPiece
        }

        return .columns[first.has(.ControlKeyword) ? 1 : 0].piece
    }

    // Returns the indent of the line that starts with `piece`, out of the current line.
    mtd wrapIndent(line, piece: u32)->TextSpan
    {
        let options = ref .model.options
        let chain   = .chainOf(piece)
        if chain != NoPiece and .chains[chain].mode != .Single and options.logicalExpressionLayout != .Preserve
        {
            return .chainIndent(ref .chains[chain])
        }

        for i in .lists.count
        {
            let list = ref .lists[.lists.count - 1 - i]
            if list.open < piece and list.close > piece
            {
                if list.mode != .Single and list.policy.layout != .Preserve
                {
                    return .itemIndent(list)
                }

                break
            }
        }

        if options.alignAfterOpenBracket == .Yes
        {
            // Finds the last bracket that is still open at the break.
            var closed = 0_u32
            for i in .columns.count
            {
                let item = .columns[.columns.count - 1 - i]
                if item.piece >= piece
                {
                    continue
                }

                let kind = .model.pieces[item.piece].kind
                if kind == .SymRightParen or kind == .SymRightBracket
                {
                    closed += 1
                }
                else if kind == .SymLeftParen or kind == .SymLeftBracket
                {
                    if closed == 0
                    {
                        return .model.indentTo(item.column + 1)
                    }

                    closed -= 1
                }
            }
        }

        return .model.indentTo(.continuationColumn(line))
    }
}

// Ranks the places where a line can break, the best first.
private func rankOf(kind: TokenKind)->u32
{
    switch kind
    {
    case .SymComma:                                                                                                           return 0
    case .KwdAnd, .KwdOr, .SymAmpersandAmpersand, .SymPipePipe:                                                               return 1
    case .SymEqualEqual, .SymBangEqual, .SymLess, .SymLessEqual, .SymLessEqualGreater, .SymGreater, .SymGreaterEqual, .KwdIs: return 2
    default:                                                                                                                  return isExpressionOperator(kind) ? 3 : 4
    }
}

// Wraps the values of the `case` labels.
private impl Wrapper
{
    mtd wrapCaseValues()
    {
        let options = ref .model.options
        let mode    = options.caseValuesWrap
        if mode == .Preserve or (mode == .ColumnLimit and options.caseValuesColumnLimit == 0)
        {
            return
        }

        for ref values in .model.caseValues where values.count != 0 and .model.canEditRange(values.label, values.colon)
        {
            let column = .model.columnOf(.model.caseItems[values.firstItem])
            let end    = .flatEndOf(values, column)
            if end == NoColumn or (mode != .Always and end <= options.caseValuesColumnLimit)
            {
                continue
            }

            if options.binPackCaseValues == .Balanced
            {
                .balanceValues(values, column)
            }
            else
            {
                .fillValues(values, column, end)
            }
        }
    }

    // Returns the column after all the values on one line, or `NoColumn` when they cannot be.
    mtd const flatEndOf(values: *const CaseValues, column: u32)->u32
    {
        var end = column
        for i in values.count
        {
            end = .valueEndOf(values, i, end + (i != 0 ? .spacesAfterComma() : 0_u32))
            if end == NoColumn
            {
                break
            }
        }

        return end
    }

    // Returns the column after a value that starts at `column`, with its comma or its colon.
    //
    // It is `NoColumn` for a value with a comment or on several lines, which keeps its layout.
    mtd const valueEndOf(values: *const CaseValues, index, column: u32)->u32
    {
        let isLast = index + 1 == values.count
        let first  = .model.caseItems[values.firstItem + index]
        let last   = isLast ? values.lastValue : .model.previous(.model.caseItems[values.firstItem + index + 1])
        var end    = column
        for i in first to last where not .model.pieces[i].removed
        {
            let piece = ref .model.pieces[i]
            if piece.comment != .None or (i != first and .model.hasBreak(i)) or hasEol(.model.view(piece.text))
            {
                return NoColumn
            }

            end += i != first ? .model.gapColumns(i) : 0_u32
            end += .model.columnsOf(.model.view(piece.text), end)
        }

        return isLast ? end + 1 : end
    }

    // Puts as many values as possible on each line, in order.
    mtd fillValues(values: *const CaseValues, column, flatEnd: u32)
    {
        let options = ref .model.options
        let limit   = options.caseValuesColumnLimit
        let first   = .model.caseItems[values.firstItem]
        let indent  = .model.indentTo(column)
        var end     = .valueEndOf(values, 0, column)
        for i in 1 until values.count
        {
            let item     = .model.caseItems[values.firstItem + i]
            let packed   = .valueEndOf(values, i, end + .spacesAfterComma())
            let isKept   = options.binPackCaseValues == .Preserve and .model.hasBreak(item)
            let isForced = options.caseValuesWrap == .Always and i == 1 and (limit == 0 or flatEnd <= limit)
            let isOver   = limit != 0 and packed > limit
            if isKept or isForced or isOver or options.binPackCaseValues == .OnePerLine
            {
                .model.setBreak(item, 1, indent)
                .model.addHangingLine(item, first, 0)
                end = .valueEndOf(values, i, column)
            }
            else
            {
                .model.setSpaces(item, .spacesAfterComma())
                end = packed
            }
        }
    }

    // Puts the values on the fewest lines, with widths as close as possible.
    //
    // The total width is the same for each number of lines, so that the least sum of squares is the most even.
    mtd balanceValues(values: *const CaseValues, column: u32)
    {
        let limit    = .model.options.caseValuesColumnLimit
        let isForced = .model.options.caseValuesWrap == .Always
        .rows.clear()
        .rows.add(CaseRow{})
        for values.count
        {
            .rows.add(CaseRow{lines: Swag.U32.Max})
        }

        for first in values.count
        {
            let start = .rows[first]
            var end   = column
            for last in first until values.count
            {
                end = .valueEndOf(values, last, end + (last != first ? .spacesAfterComma() : 0_u32))
                if limit != 0 and end > limit and last != first
                {
                    break
                }

                if isForced and first == 0 and last + 1 == values.count
                {
                    continue
                }

                let best = .rows[last + 1]
                let cost = start.cost + cast(u64, end) * end
                if start.lines + 1 < best.lines or (start.lines + 1 == best.lines and cost < best.cost)
                {
                    .rows[last + 1] = CaseRow{start.lines + 1, cost, first}
                }
            }
        }

        let indent = .model.indentTo(column)
        var end    = values.count
        while end != 0
        {
            let first = .rows[end].previous
            for i in first until end where i != 0
            {
                let item = .model.caseItems[values.firstItem + i]
                if i == first
                {
                    .model.setBreak(item, 1, indent)
                    .model.addHangingLine(item, .model.caseItems[values.firstItem], 0)
                }
                else
                {
                    .model.setSpaces(item, .spacesAfterComma())
                }
            }

            end = first
        }
    }
}

private func hasEol(text: string)->bool
{
    for c in text where isEolByte(c)
    {
        return true
    }

    return false
}
