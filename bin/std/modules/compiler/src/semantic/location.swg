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
            return tokenLocation(program, body.unit, body.locals[local - 1].token, "")
        }
    }

    let mark  = body.builder.mark()
    let ends  = body.defers.count
    let value = evaluate(body, node)
    body.builder.rewind(mark)
    body.defers.resize(ends)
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
        let left  = evaluate(body, tree.child(node, Slot.MemberAccessExpr.Left))
        let name  = body.nameOf(tree.child(node, Slot.MemberAccessExpr.Name))
        let types = ref program.types
        body.builder.rewind(mark)
        body.defers.resize(ends)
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
    return tokenLocation(program, symbol.unit, symbol.token, symbol.kind == .Function ? program.fullName(id).toString() : "")
}

// ------------------------------------------------------------------------------------------------
// Private

private func tokenLocation(program: *Program, unit: u32, token: TokenId, function: string)->Operand
{
    let tokens = ref program.units[unit].syntax.tokens
    let first  = tokens.items[token].start
    return makeLocation(program, unit, {first, first + tokens.lengthOf(token)}, function)
}

// Writes a value of type `Swag.SourceCodeLocation` in the module data.
private func makeLocation(program: *Program, unit: u32, extent: Extent, function: string)->Operand
{
    let type   = locationType(program)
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

    return Operand.data(type, offset)
}

// Returns the part of an expression that is on the line of its operation.
//
// The nodes are followed by their own word: what closes the last one, such as a parenthesis, is left out.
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
                return program.fullName(info.symbol)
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
