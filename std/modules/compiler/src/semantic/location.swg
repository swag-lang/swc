#global internal
#global namespace Semantic

using Core

// Holds a part of a source, on one line for an expression.
private struct Extent
{
    first: u32     // Offset of its first byte
    end:   u32     // Offset after its last one
}

// Returns whether a default value is `#callerlocation`, which each call replaces by its own place.
func isCallerLocation(program: *const Program, unit: u32, node: NodeId)->bool
{
    let tree = program.treeOf(unit)
    return node != 0 and
           tree.kindOf(node) == .CompilerLiteral and
           program.tokenKind(unit, tree.node(node).token) == .CompilerCallerLocation
}

// Returns the type `Swag.SourceCodeLocation`.
func locationType(program: *Program)->TypeId => libraryType(program, "SourceCodeLocation")

// Returns the place of an expression, with the name of the function that holds it.
func expressionLocation(body: *Body, node: NodeId)->Operand
{
    let program = body.program
    return makeLocation(program, body.unit, extentOnLine(program, body.unit, node), functionAround(body).toString())
}

// Evaluates `#location`, the place of the declaration that `node` names.
func declarationLocation(body: *Body, node: NodeId)->Operand
{
    let program = body.program
    let tree    = body.tree()
    let kind    = tree.kindOf(node)
    if kind == .Identifier
    {
        let local = body.findLocal(body.nameOf(node))
        if local != 0
        {
            body.locals[local - 1].isUsed = true
            return tokenLocation(program, body.locals[local - 1].source, body.locals[local - 1].token, "")
        }
    }

    let mark  = body.builder.mark()
    let ends  = body.defers.count
    let facts = saveFacts(body)
    let value = evaluate(body, node)
    body.builder.rewind(mark)
    body.defers.resize(ends)
    restoreFacts(body, ref facts)
    var id = 0_u32
    switch value.kind
    {
    case .Error:
        return value

    case .Functions, .Scope:
        id = value.first

    case .Generic, .Function:
        break

    case .Type:
        let family = body.kindOf(value.type)
        id = family == .Struct
             ? program.types.structOf(value.type).symbol
             : (family == .Enum ? program.types.enumOf(value.type).symbol : 0)

    default:
        break
    }

    if id == 0 and kind == .Identifier
    {
        id = findSymbol(body, body.nameOf(node))
    }
    else if id == 0 and kind == .MemberAccessExpr
    {
        let facts = saveFacts(body)
        let left  = evaluate(body, tree.child(node, Slot.MemberAccessExpr.Left))
        let name  = body.nameOf(tree.child(node, Slot.MemberAccessExpr.Name))
        let types = ref program.types
        body.builder.rewind(mark)
        body.defers.resize(ends)
        restoreFacts(body, ref facts)
        if left.kind == .Scope
        {
            id = findVisible(program, body.unit, left.first, name)
        }
        else if left.kind == .Type and types.kindOf(left.type) == .Enum
        {
            let layout = types.enumOf(left.type)
            for i in layout.memberCount
            {
                let member = ref types.members[layout.firstMember + i]
                if member.name == name
                {
                    return tokenLocation(program, program.symbols[layout.symbol].unit, member.token, "")
                }
            }
        }
    }

    if id == 0
    {
        return body.reject(.SemaErrInvalidLocation, node)
    }

    let symbol = deref ref program.symbols[id]
    return tokenLocation(program, symbol.unit, symbol.token, symbol.kind == .Function ? shownName(program, id).toString() : "")
}

// ------------------------------------------------------------------------------------------------
// Private

func tokenLocation(program: *Program, unit: u32, token: TokenId, function: string)->Operand
{
    let tokens = ref program.units[unit].syntax.tokens
    let first  = tokens.items[token].start
    return makeLocation(program, unit, {first, first + tokens.lengthOf(token)}, function)
}

// Returns the index in the sources of [[Compiler.lowerSources]] of the one that `unit` is.
//
// The compiler can add its own units before those of the program, while it checks the imported modules.
func sourceOf(program: *const Program, unit: u32)->u32 => cast(u32, Slice.findSorted(program.placed.toSlice(), unit))

// Returns the source that holds a position, or `unit` when there is none.
func unitAt(program: *const Program, position, unit: u32)->u32
{
    if holds(ref program.units[0], position)
    {
        return 0
    }

    // The few sources of the compiler can be between the others.
    if position >= LibraryBase
    {
        for ref it, i in program.units where it.base >= LibraryBase and holds(it, position)
        {
            return cast(u32, i)
        }

        return unit
    }

    let units = ref program.placed
    var low   = 0_u64
    var high  = units.count
    while low + 1 < high
    {
        let middle = (low + high) / 2
        if program.units[units[middle]].base <= position
        {
            low = middle
        }
        else
        {
            high = middle
        }
    }

    return high != 0 and holds(ref program.units[units[low]], position) ? units[low] : unit
}

private func holds(unit: *const SourceUnit, position: u32)->bool => position >= unit.base and position - unit.base <= unit.source.count()

// Returns the place of an instruction, which is in the source `unit` unless a macro brought it.
func locationAt(program: *Program, unit, position: u32)->Operand
{
    let place = unitAt(program, position, unit)
    let items = ref program.units[place].syntax.tokens.items
    let start = position - program.units[place].base
    var low   = 0_u64
    var high  = items.count
    while low + 1 < high
    {
        let middle = (low + high) / 2
        if items[middle].start <= start
        {
            low = middle
        }
        else
        {
            high = middle
        }
    }

    return tokenLocation(program, place, cast(u32, low), "")
}

// Writes a value of type `Swag.SourceCodeLocation` in the module data. The checks of an instruction, and those of the
// instances of a function, share one when it names no function.
private func makeLocation(program: *Program, unit: u32, extent: Extent, function: string)->Operand
{
    let type = locationType(program)

    // The hash of the key mixes its halves with an exclusive or: two positions would give the same few numbers.
    let key = cast(u64, program.units[unit].base + extent.first) << 32 | (extent.end - extent.first)
    if function.count == 0
    {
        if let known = program.locations.tryFind(key)
        {
            return Operand.data(type, known.value)
        }
    }

    let file   = program.units[unit].source
    let place  = (cast #unconst (*SourceFile, file)).locationOf(extent.first)
    let path   = file.path.toString()
    let texts  = [program.addText(path), program.addText(function)]
    let counts = [path.count, function.count]
    let layout = deref program.types.structOf(type)
    let offset = program.addData(program.types.sizeOf(type), 8)
    let bounds = [place.line, place.column, place.line, place.column + extent.end - extent.first]
    for i in texts.count
    {
        let field = offset + program.types.fields[layout.firstField + cast(u32, i)].offset
        program.relocate(field, texts[i])
        program.writeData(field + 8, 8, counts[i])
    }

    for i in bounds.count
    {
        program.writeData(offset + program.types.fields[layout.firstField + cast(u32, texts.count + i)].offset, 4, bounds[i])
    }

    if function.count == 0
    {
        program.locations.add(key, offset)
    }

    return Operand.data(type, offset)
}

// Returns the part of an expression that is on the line of its operation.
//
// The nodes are followed by their own word: what closes the last one, such as a parenthesis, is left out.
// Returns the text of an expression, up to the end of its first line.
func textOnLine(program: *const Program, unit: u32, node: NodeId)->string
    where result from program
{
    let extent = extentOnLine(program, unit, node)
    let tokens = ref program.units[unit].syntax.tokens
    var end    = extent.end
    var open   = 0_s32

    // What closes the last parentheses and brackets belongs to no node.
    for ref token, i in tokens.items where token.start >= extent.first
    {
        if token.start >= extent.end and open <= 0
        {
            break
        }

        switch token.kind
        {
        case .SymLeftParen, .SymLeftBracket, .SymLeftCurly:    open += 1
        case .SymRightParen, .SymRightBracket, .SymRightCurly: open -= 1
        default:                                               break
        }

        end = Math.max(end, token.start + tokens.lengthOf(cast(u32, i)))
    }

    return program.units[unit].source.slice(extent.first, end - extent.first)
}

private func extentOnLine(program: *const Program, unit: u32, node: NodeId)->Extent
{
    let tree   = program.treeOf(unit)
    let tokens = ref program.units[unit].syntax.tokens
    let file   = cast #unconst (*SourceFile, program.units[unit].source)
    let word   = tree.node(node).token
    let start  = tokens.items[word].start
    var result = Extent{start, start + tokens.lengthOf(word)}
    var children: Array!{NodeId}
    children.reserve(8)
    for isLast in [false, true]
    {
        var current = node
        while true
        {
            children.clear()
            tree.children(current, ref children)
            if children.isEmpty()
            {
                break
            }

            let child = isLast ? children.back() : children[0]
            let token = tree.node(child).token
            let place = tokens.items[token].start
            if file.locationOf(place).line != file.locationOf(start).line
            {
                break
            }

            current = child
            if isLast
            {
                result.end = Math.max(result.end, place + tokens.lengthOf(token))
            }
            else
            {
                result.first = Math.min(result.first, place)
            }
        }
    }

    return result
}

// Returns the word that starts a function without a name, such as `#test`.
private func wordOf(program: *Program, index: u32)->String
{
    let info = program.function(index)
    return program.tokenText(info.unit, program.treeOf(info.unit).node(info.node).token)
}

// Returns the name of the function that holds the code. A block that runs at compile time belongs to the function around.
private func functionAround(body: *const Body)->String
{
    let program = body.program
    var index   = body.expansion != 0 ? body.expansions[body.expansion].function : body.function
    var holder  = body.parent
    var run     = NoValue
    while true
    {
        if index != NoValue
        {
            let info = deref program.function(index)
            if info.symbol != 0
            {
                return shownName(program, info.symbol)
            }

            if info.kind != .Compute and info.kind != .Run
            {
                return wordOf(program, index)
            }

            run = index

            holder = info.container
            index  = NoValue
        }

        while holder != 0 and program.symbols[holder].kind != .Block
        {
            holder = program.symbols[holder].parent
        }

        if holder == 0
        {
            return run == NoValue ? {} : wordOf(program, run)
        }

        index  = cast(u32, program.symbols[holder].value.count)
        holder = program.symbols[holder].parent
    }
}
