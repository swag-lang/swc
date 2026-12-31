#global #[Swag.StrictSafety]
#global internal
#global namespace Semantic

using Core

// Finds the names that a condition of the module declares, which another condition cannot ask about.

// Tells where a condition declares a name.
private struct ConditionalName
{
    unit:  u32
    token: TokenId     // `NoToken` when no condition declares it
}

// Returns whether `#defined` can ask about `node` while a condition of a declaration is evaluated, and reports why
// it cannot.
//
// The outcome of the conditions of a module would depend on the order of its sources when one of them asks about a
// name that another one declares.
func checkDefinedSubject(body: *Body, node: NodeId)->bool
{
    let program = body.program
    let tree    = body.tree()
    var names: Array!{NameId}
    var item    = node
    while tree.kindOf(item) == .MemberAccessExpr
    {
        names.add(body.nameOf(tree.child(item, Slot.MemberAccessExpr.Name)))
        item = tree.child(item, Slot.MemberAccessExpr.Left)
    }

    let module = program.units[body.unit].module
    if tree.kindOf(item) == .Identifier
    {
        let name = body.nameOf(item)
        if body.findLocal(name) != 0
        {
            return true
        }

        // What another module declares exists before the conditions of this one, and so do its members.
        let found = findName(body, name).symbol
        if found != 0 and program.units[program.symbols[found].unit].module != module
        {
            return true
        }

        names.add(name)
    }

    for name in names
    {
        let known = findConditional(program, module, name)
        if known.token != NoToken
        {
            let text = program.names.get(name)
            body.report(.SemaErrDefinedByCondition, node, {"tok", text})
            program.reportToken(known.unit, .SemaNoteDeclaredByCondition, known.token, {"tok", text})
            return false
        }
    }

    return true
}

// Looks for a declaration of a name under a condition, in the sources of a module.
private func findConditional(program: *Program, module: u32, name: NameId)->ConditionalName
{
    let mode = cast(u32, cast(u8, GlobalMode.If))
    for i in cast(u32, program.units.count) where program.units[i].module == module and not program.units[i].isOwn
    {
        let tree = program.treeOf(i)
        if tree.kindOf(tree.root) != .File
        {
            continue
        }

        var isConditional = false
        for child in tree.childList(tree.root, Slot.File.Globals) where tree.kindOf(child) == .CompilerGlobal
        {
            isConditional = isConditional or tree.child(child, Slot.CompilerGlobal.Mode) == mode
        }

        for child in tree.childList(tree.root, Slot.File.Children)
        {
            let token = findDeclared(program, i, child, name, isConditional)
            if token != NoToken
            {
                return {i, token}
            }
        }
    }

    return {0, NoToken}
}

// Returns the token of a declaration of `name` that a condition selects, in `node` or in what it holds, or `NoToken`.
//
// What the body of a function declares is not seen from outside.
private func findDeclared(program: *Program, unit: u32, node: NodeId, name: NameId, isConditional: bool)->TokenId
{
    if node == 0
    {
        return NoToken
    }

    let tree    = program.treeOf(unit)
    let kind    = tree.kindOf(node)
    var tokens: Array!{TokenId}
    var parts:  Array!{u32}
    var isUnder = isConditional
    switch kind
    {
    case .CompilerIf:
        parts.add(tree.child(node, Slot.CompilerIf.Then))
        parts.add(tree.child(node, Slot.CompilerIf.Else))
        isUnder = true

    case .CompilerSwitch:
        tree.children(node, ref parts)
        isUnder = true

    case .FunctionDecl:
        tokens.add(tree.slot(node, 0))

    case .AliasDecl:
        tokens.add(tree.child(node, Slot.AliasDecl.Name))

    case .AttrDecl:
        tokens.add(tree.child(node, Slot.AttrDecl.Name))

    case .SingleVarDecl:
        tokens.add(tree.child(node, Slot.SingleVarDecl.Name))

    case .MultiVarDecl:
        for token in tree.childList(node, Slot.MultiVarDecl.Names)
        {
            tokens.add(token)
        }

    case .EnumValue:
        tokens.add(tree.node(node).token)

    case .StructDecl, .UnionDecl:
        tokens.add(tree.child(node, Slot.StructDecl.Name))
        parts.add(membersOf(tree, node))

    case .EnumDecl:
        tokens.add(tree.child(node, Slot.EnumDecl.Name))
        parts.add(tree.child(node, Slot.EnumDecl.Body))

    case .InterfaceDecl:
        tokens.add(tree.child(node, Slot.InterfaceDecl.Name))
        parts.add(tree.child(node, Slot.InterfaceDecl.Body))

    case .NamespaceDecl:
        for token in tree.childList(node, Slot.NamespaceDecl.Name)
        {
            tokens.add(token)
        }

        for child in tree.childList(node, Slot.NamespaceDecl.Children)
        {
            parts.add(child)
        }

    case .CompilerFunc, .CompilerShortFunc:
        return NoToken

    default:
        tree.children(node, ref parts)
    }

    if isUnder
    {
        for token in tokens where program.nameOf(unit, token) == name
        {
            return token
        }
    }

    for part in parts
    {
        let token = findDeclared(program, unit, part, name, isUnder)
        if token != NoToken
        {
            return token
        }
    }

    return NoToken
}
