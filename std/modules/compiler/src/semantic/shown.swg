#global #[Swag.StrictSafety]
#global internal
#global namespace Semantic

using Core

// Returns the type of another module that is not public, when a field of a type that the module shows names it:
// the layout of a public struct shows the types of all its fields. Returns zero for another declaration.
func findShownType(program: *const Program, unit: u32, space: SymbolId, name: NameId)->SymbolId
{
    var item = program.find(space, name)
    while item != 0
    {
        let symbol = ref program.symbols[item]
        let owner  = program.units[symbol.unit].module
        if owner != NoModule and
           owner != program.units[unit].module and
           not symbol.isPrivate and
           isTypeKind(symbol.kind)
        {
            var seen: Array!{NameId}
            if isShown(program, owner, name, ref seen)
            {
                return item
            }
        }

        item = symbol.next
    }

    return 0
}

private func isTypeKind(kind: SymbolKind)->bool
{
    switch kind
    {
    case .Struct, .Generic, .Enum, .Interface, .Alias: return true
    default: return false
    }
}

// `seen` holds the names already looked for, as types can name each other.
private func isShown(program: *const Program, owner: u32, name: NameId, seen: *Array!{NameId})->bool
    where ends seen.buffer
{
    if seen.contains(name)
    {
        return false
    }

    seen.add(name)
    for ref symbol in program.symbols where (symbol.kind == .Struct or symbol.kind == .Generic) and
                                            symbol.node != 0 and
                                            not symbol.isPrivate and
                                            program.units[symbol.unit].module == owner
    {
        if namesInField(program, symbol, name) and (symbol.isPublic or isShown(program, owner, symbol.name, seen))
        {
            return true
        }
    }

    return false
}

// Returns whether the type of a field of a struct names `name`.
private func namesInField(program: *const Program, symbol: *const Symbol, name: NameId)->bool
{
    let tree = program.treeOf(symbol.unit)
    let text = program.names.get(name)
    var children: Array!{NodeId}
    var nodes:    Array!{NodeId}
    var types:    Array!{NodeId}
    nodes.add(symbol.node)
    while nodes.count
    {
        let node = nodes.popBack()
        switch tree.kindOf(node)
        {
        case .SingleVarDecl, .MultiVarDecl:
            let type = tree.slot(node, 1)
            if type != 0
            {
                types.add(type)
            }

        case .FunctionDecl:
            break

        default:
            children.clear()
            tree.children(node, ref children)
            nodes.add(children.toSlice())
        }
    }

    while types.count
    {
        let node = types.popBack()
        if tree.kindOf(node) == .Identifier and program.tokenText(symbol.unit, tree.node(node).token) == text
        {
            return true
        }

        children.clear()
        tree.children(node, ref children)
        types.add(children.toSlice())
    }

    return false
}
