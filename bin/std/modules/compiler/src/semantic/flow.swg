#global internal
#global namespace Semantic

using Core

// Returns whether the nodes after `before`, up to `last`, can change something in memory.
func actsBetween(body: *Body, before, last: NodeId)->bool
{
    for i in before + 1 to last
    {
        let kind = body.tree().kindOf(i)
        if kind == .CallExpr or kind == .AssignStmt
        {
            return true
        }
    }

    return false
}

// Returns whether the code under `node` can change the local variable `name`.
//
// It looks at names alone, so another variable of the same name counts too. The name zero stands for
// whatever a leading dot refers to.
func changesName(body: *Body, node: NodeId, name: NameId, isWhole = false, depth = 0_u32)->bool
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
    if namesCode(body, node)
    {
        return codeChangesName(body, body.codes[body.locals[body.findLocal(body.nameOf(node)) - 1].value.first], name, isWhole, depth + 1)
    }

    if kind == .CompilerInject and not namesCode(body, tree.slot(node, 0)) or nextMixin(body, node, 0) != Swag.U64.Max
    {
        // What it writes is somewhere else.
        return true
    }

    // An operator that computes the new value of a pointer from the old one never makes it null.
    let isKept = isWhole and body.operatorOf(node) != .SymEqual
    if kind == .AssignStmt and not isKept and namesTarget(body, tree.child(node, Slot.AssignStmt.Left), name, isWhole)
    {
        return true
    }

    if kind == .UnaryExpr and
       body.operatorOf(node) == .KwdRef and
       namesTarget(body, tree.slot(node, 0), name, isWhole)
    {
        return true
    }

    let layout = kind.layout()
    for i in cast(u32, layout.count)
    {
        switch layout.slots[i]
        {
        case .Node:
            if changesName(body, tree.slot(node, i), name, isWhole, depth + 1)
            {
                return true
            }

        case .List:
            for child in tree.listOf(node, i)
            {
                if changesName(body, child, name, isWhole, depth + 1)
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

// Looks in the code given to a macro, whose names are those of its caller.
private func codeChangesName(body: *Body, code: CodeValue, name: NameId, isWhole: bool, depth: u32)->bool
{
    let site = siteOf(body)
    enterSite(body, ref code.site)
    let result = changesName(body, code.node, name, isWhole, depth) or changesName(body, code.condition, name, isWhole, depth)
    enterSite(body, ref site)
    return result
}

private func namesTarget(body: *Body, node: NodeId, name: NameId, isWhole: bool)->bool
{
    let tree = body.tree()
    switch tree.kindOf(node)
    {
    case .Identifier:
        return body.nameOf(node) == name

    case .AutoMemberAccessExpr:
        return name == 0

    case .ParenExpr:
        return namesTarget(body, tree.slot(node, 0), name, isWhole)

    case .MemberAccessExpr, .IndexExpr, .IndexListExpr:
        return not isWhole and namesTarget(body, tree.slot(node, 0), name, false)

    case .AssignList:
        for child in tree.childList(node, Slot.AssignList.Children)
        {
            if namesTarget(body, child, name, isWhole)
            {
                return true
            }
        }

        return false

    default:
        return false
    }
}

// ------------------------------------------------------------------------------------------------
// What is known not to be null

// Names a variable, or a field reached from one, about which something is proven.
//
// The paths of a function are numbered from one.
struct AccessPath
{
    parent: u32     // Path of what holds the field, or zero for a variable
    name:   u32     // Name of the field, or number of the variable
}

// Returns the number of a path met before, or zero.
func findPath(body: *const Body, parent, name: u32)->u32
{
    for ref known, i in body.paths
    {
        if known.name == name and known.parent == parent
        {
            return cast(u32, i + 1)
        }
    }

    return 0
}

func addPath(body: *Body, parent, name: u32)->u32
{
    let known = findPath(body, parent, name)
    if known != 0
    {
        return known
    }

    body.paths.add({parent, name})
    return cast(u32, body.paths.count)
}

// Returns the number of the variable a path starts from.
func rootOf(body: *const Body, path: u32)->u32
{
    var item = path
    while body.paths[item - 1].parent != 0
    {
        item = body.paths[item - 1].parent
    }

    return body.paths[item - 1].name
}

// Returns the path of the place an expression names, or zero when it is not followed.
func pathOf(body: *Body, node: NodeId)->u32
{
    let tree = body.tree()
    switch tree.kindOf(node)
    {
    case .ParenExpr:
        return pathOf(body, tree.slot(node, 0))

    case .Identifier:
        let name  = body.nameOf(node)
        let local = body.findLocal(name)
        if local != 0
        {
            return addPath(body, 0, local)
        }

        let self    = body.receiver != Native.Invalid ? body.findReceiver() : 0_u32
        let isField = self != 0 and hasField(body, body.receiver, name)
        return isField ? addPath(body, addPath(body, 0, self), name) : 0

    case .MemberAccessExpr:
        let name   = tree.child(node, Slot.MemberAccessExpr.Name)
        let parent = tree.kindOf(name) == .Identifier
                     ? pathOf(body, tree.child(node, Slot.MemberAccessExpr.Left))
                     : 0_u32
        return parent == 0 ? 0 : addPath(body, parent, body.nameOf(name))

    case .AutoMemberAccessExpr:
        let name = body.nameOf(tree.child(node, Slot.AutoMemberAccessExpr.Name))
        for i in reversed(body.subjects.count)
        {
            let subject = body.subjects[i]
            if hasMember(body, subject, name)
            {
                return subject.path == 0 ? 0 : addPath(body, subject.path, name)
            }
        }

        let self = body.findReceiver()
        return self == 0 ? 0 : addPath(body, addPath(body, 0, self), name)

    default:
        return 0
    }
}

// Returns `value` with what is known about the path it was read from.
func withPath(body: *const Body, value: Operand, path: u32)->Operand
{
    var result = value
    result.path = path
    if path != 0 and body.checked.contains(path)
    {
        result.flags |= .Checked
    }

    return result
}

// Returns the type of a value, without `maybe` when it is proven not to be null.
func provenType(body: *const Body, value: Operand)->TypeId
{
    return value.flags & .Checked ? body.program.types.withoutFlags(value.type, .Maybe) : value.type
}

// Returns the paths proven not to be null at the current position.
func saveFacts(body: *Body)->Array!{u32}
{
    return body.checked
}

// Goes back to what was known when `facts` were saved.
func restoreFacts(body: *Body, facts: *const Array!{u32})
{
    if body.checked.count != 0 or facts.count != 0
    {
        body.checked = deref facts
    }
}

// Keeps only what is also in `facts`, where two paths meet or where a region ends.
func mergeFacts(body: *Body, facts: *const Array!{u32})
{
    for i in reversed(body.checked.count)
    {
        if not facts.contains(body.checked[i])
        {
            body.checked.removeAt(i)
        }
    }
}

// Forgets what was known about a path that receives a new value, and about its fields.
func forgetPath(body: *Body, path: u32)
{
    forgetFields(body, path)
    for i in reversed(body.checked.count) where body.checked[i] == path
    {
        body.checked.removeAt(i)
    }
}

// Forgets what was known about the fields reached from a path.
//
// An operator that computes the new value of a pointer from the old one never makes it null.
func forgetFields(body: *Body, path: u32)
{
    if path == 0
    {
        return
    }

    for i in reversed(body.checked.count)
    {
        let isMark = body.paths[body.checked[i] - 1].name == AssignedName
        var item   = body.paths[body.checked[i] - 1].parent
        while item != 0 and item != path
        {
            item = body.paths[item - 1].parent
        }

        if not isMark and item != 0
        {
            body.checked.removeAt(i)
        }
    }
}

// Adds what the outcome of a condition proves.
func applyFacts(body: *Body, node: NodeId, isTrue: bool)
{
    let tree = body.tree()
    switch tree.kindOf(node)
    {
    case .ParenExpr:
        applyFacts(body, tree.slot(node, 0), isTrue)

    case .UnaryExpr:
        if body.operatorOf(node) == .KwdNot
        {
            applyFacts(body, tree.slot(node, 0), not isTrue)
        }

    case .LogicalExpr:
        if (body.operatorOf(node) == .KwdAnd) == isTrue
        {
            applyFacts(body, tree.slot(node, 0), isTrue)
            applyFacts(body, tree.slot(node, 1), isTrue)
        }

    case .RelationalExpr:
        let operator = body.operatorOf(node)
        let left     = tree.slot(node, 0)
        let right    = tree.slot(node, 1)
        let isLeft   = tree.kindOf(right) == .NullLiteral
        if (isLeft or tree.kindOf(left) == .NullLiteral) and
           operator == (isTrue ? TokenKind.SymBangEqual : TokenKind.SymEqualEqual)
        {
            addFact(body, isLeft ? left : right)
        }
        else if operator == .SymEqualEqual or operator == .SymBangEqual
        {
            proveCompared(body, left, right, (operator == .SymEqualEqual) == isTrue)
        }

    case .IsTypeExpr:
        proveTested(body, node, isTrue)

    case .Identifier, .MemberAccessExpr, .AutoMemberAccessExpr:
        if isTrue
        {
            addFact(body, node)
        }

    default:
        break
    }
}

// Remembers that the place an expression names is not null.
func addFact(body: *Body, node: NodeId)
{
    let path = pathOf(body, node)
    if path == 0
    {
        return
    }

    if not body.checked.contains(path)
    {
        body.checked.add(path)
    }

    if body.expansion != 0
    {
        body.reproven.add(path)
    }
}

// Name of a path that tells its parent received its first value.
private const AssignedName = NoValue

// Remembers that a place declared without a value has one.
func markAssigned(body: *Body, path: u32)
{
    let mark = path == 0 ? 0 : addPath(body, path, AssignedName)
    if mark != 0 and not body.checked.contains(mark)
    {
        body.checked.add(mark)
    }
}

// Forgets what was proven not to be null, and keeps which places have a value.
func forgetProofs(body: *Body)
{
    for i in reversed(body.checked.count) where body.paths[body.checked[i] - 1].name != AssignedName
    {
        body.checked.removeAt(i)
    }
}

func isAssigned(body: *const Body, path: u32)->bool
{
    let mark = path == 0 ? 0 : findPath(body, path, AssignedName)
    return mark != 0 and body.checked.contains(mark)
}

// Returns whether a variable certainly has a value.
//
// A struct has one once each of its fields received one.
func hasValueAt(body: *Body, index: u32)->bool
{
    let local = body.locals[index - 1]
    let path  = findPath(body, 0, index)
    if not local.isUnset or isAssigned(body, path)
    {
        return true
    }

    let kind = body.kindOf(local.value.type)
    if path == 0 or kind != .Struct and kind != .Record
    {
        return false
    }

    let layout  = deref body.program.types.structOf(local.value.type)
    let isTuple = body.typeOf(local.value.type).flags & .Tuple
    if layout.tag != Native.Invalid
    {
        return false
    }

    for i in layout.fieldCount
    {
        let field = isTuple
                    ? body.program.names.intern(Format.toString("item%", i))
                    : body.program.types.fields[layout.firstField + i].name
        let known = findPath(body, path, field)
        if not body.program.types.fields[layout.firstField + i].isLate and (known == 0 or not isAssigned(body, known))
        {
            return false
        }
    }

    return layout.fieldCount != 0
}

// Reports the use of a variable that can still have no value, or of its field `name`.
func requireAssigned(body: *Body, index: u32, name: NameId, node: NodeId)->bool
{
    let local = body.locals[index - 1]
    if body.isLooking or hasValueAt(body, index)
    {
        return true
    }

    let text = body.program.names.get(local.name)
    let path = findPath(body, 0, index)
    if name != 0
    {
        if path != 0 and isAssigned(body, findPath(body, path, name))
        {
            return true
        }

        body.report(.SemaErrDefiniteInitFieldUse, node, {"value", body.program.names.get(name)}, {"sym", text})
        return false
    }

    body.report(.SemaErrDefiniteInitUse, node, {"sym", text})
    return false
}

// Forgets what is known about the variables that a loop changes, before it is entered.
func forgetChanged(body: *Body, nodes: NodeId...)
{
    for i in reversed(body.checked.count)
    {
        // A block that writes through a leading dot can change any field, but not a local `let`.
        let path = body.checked[i]
        if body.paths[path - 1].name == AssignedName
        {
            // What received a first value only gets others.
            continue
        }

        let local = body.locals[rootOf(body, path) - 1]

        // Writing through a pointer does not change the variable that holds it.
        let isWhole = body.paths[path - 1].parent == 0
        for node in nodes
        {
            if changesName(body, node, local.name, isWhole) or not isWhole and changesName(body, node, 0)
            {
                body.checked.removeAt(i)
                break
            }
        }
    }
}
