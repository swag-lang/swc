#global internal
#global namespace Semantic

using Core

// Returns whether the code under `node` can change the local variable `name`.
//
// It looks at names alone, so another variable of the same name counts too.
func changesName(body: *Body, node: NodeId, name: NameId, depth = 0_u32)->bool
{
    let tree = body.tree()
    if node == 0
    {
        return false
    }

    if depth > DepthLimit
    {
        return true
    }

    let kind = tree.kindOf(node)
    if kind == .AssignStmt and namesTarget(body, tree.child(node, Slot.AssignStmt.Left), name)
    {
        return true
    }

    if kind == .UnaryExpr and
       body.operatorOf(node) == .KwdRef and
       namesTarget(body, tree.slot(node, 0), name)
    {
        return true
    }

    let layout = kind.layout()
    for i in cast(u32, layout.count)
    {
        switch layout.slots[i]
        {
        case .Node:
            if changesName(body, tree.slot(node, i), name, depth + 1)
            {
                return true
            }

        case .List:
            for child in tree.listOf(node, i)
            {
                if changesName(body, child, name, depth + 1)
                {
                    return true
                }
            }

        default:
            break
        }
    }

    return false
}

private func namesTarget(body: *Body, node: NodeId, name: NameId)->bool
{
    let tree = body.tree()
    switch tree.kindOf(node)
    {
    case .Identifier:
        return body.nameOf(node) == name

    case .ParenExpr, .MemberAccessExpr, .IndexExpr, .IndexListExpr:
        return namesTarget(body, tree.slot(node, 0), name)

    case .AssignList:
        for child in tree.childList(node, Slot.AssignList.Children)
        {
            if namesTarget(body, child, name)
            {
                return true
            }
        }

        return false

    default:
        return false
    }
}

// Forgets what is known about the variables that a loop changes, before it is entered.
func forgetChanged(body: *Body, nodes: NodeId...)
{
    var i = body.checked.count
    while i != 0
    {
        i -= 1
        let name = body.locals[body.checked[i] - 1].name
        for node in nodes
        {
            if changesName(body, node, name)
            {
                body.checked.removeAt(i)
                break
            }
        }
    }
}
