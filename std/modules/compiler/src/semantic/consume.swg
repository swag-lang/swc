#global internal
#global namespace Semantic

using Core, Swag

// Looks for the uses of a local variable around the `#move` that takes its value.
private struct MoveSearch
{
    name:      NameId             // Name of the variable
    source:    NodeId             // Where `#move` names it
    token:     TokenId            // The same place in the source
    ancestors: Array!{NodeId}     // Nodes around the current one, from the statement of the block
    isFound:   bool               // The `#move` is a statement of the block of the variable
    isKept:    bool               // Something can still use the variable
}

// Forgets the end of a local variable whose value `#move` takes in `node`, when nothing can use the
// variable after that, and returns whether it did.
//
// The variable then needs no default value either. Only what the source shows is used: the variable is not
// named later, its address is not taken, and the `#move` always runs before its block is left.
func consume(body: *Body, value: Operand, node: NodeId)->bool
{
    let tree  = body.tree()
    let index = leavingLocal(body, value)
    if index == 0 or body.kindOf(value.type) != .Struct or needsValue(body, value.type)
    {
        return false
    }

    var source = node
    while tree.kindOf(source) == .ParenExpr or
          tree.kindOf(source) == .InitializerExpr or
          tree.kindOf(source) == .UnaryExpr and
          isMoveWord(body, source)
    {
        source = tree.slot(source, 0)
    }

    let local = deref ref body.locals[index - 1]
    if tree.kindOf(source) != .Identifier or
       body.nameOf(source) != local.name or
       local.unit != body.unit or
       local.value.type != value.type
    {
        return false
    }

    var search = MoveSearch{name: local.name, source: source, token: tree.node(source).token}
    for statement in local.siblings
    {
        findUses(body, statement, ref search)
        if search.isKept
        {
            return false
        }
    }

    if not search.isFound
    {
        return false
    }

    for ref item in body.defers where item.kind == .Local and item.local == index
    {
        item.isCancelled = true
    }

    return true
}

private func findUses(body: *Body, node: NodeId, search: *MoveSearch)
{
    let tree = body.tree()
    let kind = tree.kindOf(node)
    if kind == .Identifier
    {
        if body.nameOf(node) != search.name
        {
            return
        }

        if node == search.source
        {
            search.isFound = isStatement(body, search)
            search.isKept  = not search.isFound
            return
        }

        search.isKept = search.isKept or tree.node(node).token > search.token or isExposed(body, search)
        return
    }

    var children = body.program.takeList()
    defer body.program.giveList(#move children)
    if kind == .MemberAccessExpr
    {
        // The name after the dot is not the variable.
        children.add(tree.slot(node, 0))
    }
    else if kind != .AutoMemberAccessExpr
    {
        tree.children(node, ref children)
    }

    search.ancestors.add(node)
    for child in children where not search.isKept
    {
        findUses(body, child, search)
    }

    discard search.ancestors.popBack()
}

// Returns whether the current expression is the whole right side of a statement that always runs.
private func isStatement(body: *Body, search: *MoveSearch)->bool
{
    let tree = body.tree()
    var isAssigned: bool
    for i in reversed(cast(u32, search.ancestors.count))
    {
        let node = search.ancestors[i]
        let kind = tree.kindOf(node)
        if not isAssigned
        {
            isAssigned = kind == .AssignStmt or kind == .SingleVarDecl or kind == .MultiVarDecl
            let isAround = kind == .ParenExpr or kind == .InitializerExpr or kind == .UnaryExpr
            if not isAssigned and not isAround
            {
                return false
            }
        }
        else if kind != .EmbeddedBlock and kind != .VarDeclList
        {
            return false
        }
    }

    return isAssigned
}

// Returns whether the current use of the variable can keep its address, or runs later.
private func isExposed(body: *Body, search: *MoveSearch)->bool
{
    let tree = body.tree()
    for node, i in search.ancestors
    {
        let kind = tree.kindOf(node)
        if kind == .ClosureExpr and
           i + 1 < search.ancestors.count and
           tree.kindOf(search.ancestors[i + 1]) == .ClosureArgument and
           tree.node(search.ancestors[i + 1]).flags & NodeFlag.CaptureMove != 0
        {
            // The closure takes the value now.
            continue
        }

        if kind == .DeferStmt or kind == .ClosureExpr or kind == .FunctionExpr
        {
            return true
        }
    }

    var isPart: bool
    for i in reversed(cast(u32, search.ancestors.count))
    {
        let node = search.ancestors[i]
        switch tree.kindOf(node)
        {
        case .MemberAccessExpr:

            // A count is a number, and what computes it does not keep the variable.
            let name = tree.child(node, Slot.MemberAccessExpr.Name)
            if tree.kindOf(name) == .Identifier and body.program.names.get(body.nameOf(name)) == "count"
            {
                return false
            }

            isPart = true

        case .ParenExpr:
            break

        case .AssignStmt, .AssignList, .InitializerExpr, .SingleVarDecl, .MultiVarDecl,
             .ReturnStmt, .StructLiteral, .StructInitializerList, .ArrayLiteral:
            return false

        case .BinaryExpr, .LogicalExpr, .RelationalExpr, .NullCoalescingExpr,
             .ConditionalExpr, .RangeExpr, .CastExpr, .AsCastExpr, .IsTypeExpr,
             .SwitchStmt, .IfStmt, .WhileStmt, .ForStmt, .ForCStyleStmt:

            // On the whole value, these can call a function of its type.
            if not isPart
            {
                return true
            }

        case .UnaryExpr:
            if not isPart or body.operatorOf(node) == .KwdRef or isMoveWord(body, node)
            {
                return true
            }

        default:
            return true
        }
    }

    return false
}
