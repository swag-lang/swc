#global internal
#global namespace Semantic

using Core

// What a call can change of the places that are proven not to be null.
//
// A method that is not `const` changes any field of its receiver. A field can have two names, its own and the
// one that goes through the `using` field it comes from: places are compared once every name is written.

// Longest way through `using` fields, which can come back to where they start.
private const UsingLimit = 8_u32

// Returns the struct whose fields a value of type `type` gives, itself or behind pointers, or `Invalid`.
private func holderOf(program: *const Program, type: TypeId)->TypeId
{
    var result = type
    for UsingLimit
    {
        let record = program.types.get(result)
        switch record.kind
        {
        case .Struct, .Record:        return result
        case .Pointer, .BlockPointer: result = record.element
        default: return Native.Invalid
        }
    }

    return Native.Invalid
}

// Adds a field of `holder` to a place, after the `using` fields that lead to it. Returns its type, or
// `Invalid` when there is none.
private func addField(program: *const Program, holder: TypeId, name: NameId, place: *WrittenPlace, depth = 0_u32)->TypeId
{
    if holder == Native.Invalid or depth > UsingLimit
    {
        return Native.Invalid
    }

    let layout = deref program.types.structOf(holder)
    for i in layout.fieldCount
    {
        let field = deref ref program.types.fields[layout.firstField + i]
        if field.name == name
        {
            place.names.add(name)
            place.holders.add(holder)
            return field.type
        }
    }

    for i in layout.fieldCount
    {
        let field = deref ref program.types.fields[layout.firstField + i]
        let inner = field.isUsing ? holderOf(program, field.type) : Native.Invalid
        if inner == Native.Invalid
        {
            continue
        }

        place.names.add(field.name)
        place.holders.add(holder)
        let result = addField(program, inner, name, place, depth + 1)
        if result != Native.Invalid
        {
            return result
        }

        place.names.removeBack()
        place.holders.removeBack()
    }

    return Native.Invalid
}

// Adds the fields that names read one after the other from a value of type `type`. Returns the type of the
// last one, or `Invalid`.
func addFields(program: *const Program, type: TypeId, names: [..] const NameId, place: *WrittenPlace)->TypeId
{
    var item = type
    for name in names
    {
        let holder = holderOf(program, item)
        item = addField(program, holder, name, place)
        if item == Native.Invalid
        {
            place.names.add(name)
            place.holders.add(holder)
        }
    }

    return item
}

// Forgets what was proven about the fields reached from a path under another name, and about the place itself
// with `isWhole`.
func forgetAliases(body: *Body, path: u32, isWhole: bool)
{
    if path == 0 or body.checked.isEmpty()
    {
        return
    }

    let root = rootOf(body, path)
    var place: WrittenPlace
    for i in reversed(body.checked.count)
    {
        let known = body.checked[i]
        if body.paths[known - 1].name == AssignedName or rootOf(body, known) != root
        {
            continue
        }

        if place.names.isEmpty()
        {
            place = placeOf(body, path)
        }

        let other = placeOf(body, known)
        let count = place.names.count
        if other.names.count < count or other.names.count == count and not isWhole
        {
            continue
        }

        if other.names.toSlice()[0 until count] == place.names.toSlice()
        {
            body.checked.removeAt(i)
        }
    }
}

// Returns whether a parameter of type `type` lets a function change what its argument points to.
func writesTarget(program: *const Program, type: TypeId)->bool
{
    let record = program.types.get(type)
    return (record.kind == .Pointer or record.kind == .BlockPointer) and not (record.flags & .Const)
}

// Forgets what a call can change through its receiver, whose parameter has the type `type`.
func forgetReceiver(body: *Body, value: Operand, type: TypeId, function: u32)
{
    let program = body.program
    if value.path == 0 or body.checked.isEmpty() or not writesTarget(program, type)
    {
        return
    }

    if program.types.get(type).element == value.type and holderOf(program, value.type) == Native.Invalid
    {
        forgetPath(body, value.path)
        return
    }

    let root     = rootOf(body, value.path)
    let receiver = placeOf(body, value.path)
    let count    = receiver.names.count
    for i in reversed(body.checked.count)
    {
        let known = body.checked[i]
        if body.paths[known - 1].name == AssignedName or rootOf(body, known) != root
        {
            continue
        }

        let place = placeOf(body, known)
        if place.names.count < count or
           place.names.count == count and
           not place.isCase or
           place.names.toSlice()[0 until count] != receiver.names.toSlice()
        {
            continue
        }

        if canWrite(program, function, ref place, count)
        {
            body.checked.removeAt(i)
        }
    }
}

// Returns whether a function can change a place, whose first `count` names are those of its first argument.
//
// A proof is kept through a function whose code neither writes the place nor hands over what holds it.
private func canWrite(program: *Program, function: u32, place: *const WrittenPlace, count: u64)->bool
{
    if place.names.count == count
    {
        return true
    }

    var seen: Array!{u32}
    return reaches(program, function, place.names.toSlice()[count to], ref seen)
}

// Returns whether the code of a function writes one of the fields `names` of its first argument, or hands
// over what holds them.
private func reaches(program: *Program, function: u32, names: [..] const NameId, seen: *Array!{u32})->bool
{
    if seen.contains(function)
    {
        return false
    }

    seen.add(function)
    let info = deref program.function(function)
    if info.kind != .Normal or info.node == 0 or info.paramCount == 0
    {
        return true
    }

    let tree = program.treeOf(info.unit)
    let self = program.params[info.firstParam].name
    var nodes: Array!{u32}
    nodes.add(info.node)
    while not nodes.isEmpty()
    {
        let node = nodes.back()
        nodes.removeBack()
        let kind = tree.kindOf(node)
        if kind == .CompilerInject
        {
            return true
        }

        var written = 0_u32
        if kind == .AssignStmt
        {
            written = tree.child(node, Slot.AssignStmt.Left)
        }
        else if kind == .UnaryExpr and program.tokenKind(info.unit, tree.node(node).token) == .KwdRef
        {
            written = tree.slot(node, 0)
        }
        else if kind == .ClosureArgument and tree.node(node).flags & NodeFlag.CaptureAddress != 0
        {
            written = tree.child(node, Slot.ClosureArgument.Value)
        }

        if written != 0 and writesName(program, info.unit, written, self, names)
        {
            return true
        }

        if kind == .SingleVarDecl and
           tree.slot(node, 2) != 0 and
           mentions(program, info.unit, tree.slot(node, 2), self, [])
        {
            return true
        }

        if kind == .CallExpr
        {
            for argument in tree.childList(node, Slot.CallExpr.Arguments)
            {
                if mentions(program, info.unit, argument, self, [])
                {
                    return true
                }
            }

            // A method of what holds the last field can write it.
            var callee = tree.child(node, Slot.CallExpr.Callee)
            var isOwn  = true
            if tree.kindOf(callee) == .MemberAccessExpr
            {
                let left = tree.child(callee, Slot.MemberAccessExpr.Left)
                isOwn = mentions(program, info.unit, left, self, [])
                if mentions(program, info.unit, left, NoValue, names[0 until names.count - 1])
                {
                    return true
                }

                callee = tree.child(callee, Slot.MemberAccessExpr.Name)
            }
            else if tree.kindOf(callee) == .AutoMemberAccessExpr
            {
                callee = tree.child(callee, Slot.AutoMemberAccessExpr.Name)
            }

            if tree.kindOf(callee) == .GenericArgListExpr
            {
                callee = tree.slot(callee, 0)
            }

            if tree.kindOf(callee) == .Identifier and
               callReaches(program, info, program.nameOf(info.unit, tree.node(callee).token), names, isOwn, seen)
            {
                return true
            }
        }

        tree.children(node, ref nodes)
    }

    return false
}

// Returns whether a write to the place `root` changes the last of the fields `names`, or what holds it.
//
// What the last one points to is somewhere else.
private func writesName(program: *Program, unit: u32, root: NodeId, self: NameId, names: [..] const NameId)->bool
{
    let tree     = program.treeOf(unit)
    var node     = root
    var isBehind = false
    for
    {
        var word = node
        switch tree.kindOf(node)
        {
        case .ParenExpr:
            node = tree.slot(node, 0)
            continue

        case .IndexExpr:
            isBehind = true
            node     = tree.slot(node, 0)
            continue

        case .UnaryExpr:
            if program.tokenKind(unit, tree.node(node).token) != .KwdDeref
            {
                return true
            }

            isBehind = true
            node     = tree.slot(node, 0)
            continue

        case .MemberAccessExpr:
            word = tree.child(node, Slot.MemberAccessExpr.Name)

        case .AutoMemberAccessExpr:
            word = tree.child(node, Slot.AutoMemberAccessExpr.Name)

        case .Identifier:
            break

        default:
            return mentions(program, unit, node, self, names)
        }

        if tree.kindOf(word) != .Identifier
        {
            return true
        }

        let name = program.nameOf(unit, tree.node(word).token)
        if name == names[names.count - 1]
        {
            return not isBehind
        }

        return name == self or isAmong(names, name)
    }
}

// Returns whether an expression reads one of some names, or `self` as a whole.
private func mentions(program: *Program, unit: u32, root: NodeId, self: NameId, names: [..] const NameId)->bool
{
    let tree = program.treeOf(unit)
    var nodes: Array!{u32}
    nodes.add(root)
    while not nodes.isEmpty()
    {
        let node = nodes.back()
        nodes.removeBack()
        if tree.kindOf(node) == .Identifier
        {
            let name = program.nameOf(unit, tree.node(node).token)
            if name == self or isAmong(names, name)
            {
                return true
            }
        }

        if tree.kindOf(node) == .MemberAccessExpr
        {
            let left = tree.child(node, Slot.MemberAccessExpr.Left)
            nodes.add(tree.child(node, Slot.MemberAccessExpr.Name))
            if tree.kindOf(left) != .Identifier or program.nameOf(unit, tree.node(left).token) != self
            {
                nodes.add(left)
            }

            continue
        }

        tree.children(node, ref nodes)
    }

    return false
}

private func isAmong(names: [..] const NameId, name: NameId)->bool
{
    for item in names where item == name
    {
        return true
    }

    return false
}

// Returns whether a function that a method can call on its receiver, or that writes its code there, reaches
// one of the fields `names`.
//
// Without `isOwn`, the function is called on something else.
private func callReaches(program: *Program, info: FunctionInfo, name: NameId, names: [..] const NameId, isOwn: bool, seen: *Array!{u32})->bool
{
    var scopeId = info.container
    while scopeId != 0
    {
        var symbol = program.find(scopeId, name)
        while symbol != 0
        {
            let item = deref ref program.symbols[symbol]
            symbol = item.next
            if item.kind != .Function
            {
                continue
            }

            if program.function(item.index).attributes.flags & (AttributeFlags.Macro | .Mixin) != .Zero or
               isOwn and
               writesFirst(program, item.index) and
               reaches(program, item.index, names, seen)
            {
                return true
            }
        }

        scopeId = program.symbols[scopeId].parent
    }

    return false
}

// Forgets what was proven about the variables that a closure holds the address of, which any closure that is
// called can change.
func forgetShared(body: *Body)
{
    for i in reversed(body.checked.count)
    {
        let path = body.checked[i]
        if body.paths[path - 1].name != AssignedName and body.locals[rootOf(body, path) - 1].isShared
        {
            body.checked.removeAt(i)
        }
    }
}

// Returns whether a struct, or one it lends with `using`, has a function `name` that can change its receiver.
private func hasWriter(program: *Program, holder: TypeId, name: NameId, place: *const WrittenPlace, count: u64, depth = 0_u32)->bool
{
    if holder == Native.Invalid or program.types.kindOf(holder) != .Struct or depth > UsingLimit
    {
        return false
    }

    let layout = deref program.types.structOf(holder)
    var symbol = layout.symbol == 0 ? 0 : program.find(layout.symbol, name)
    while symbol != 0
    {
        let item = deref ref program.symbols[symbol]
        symbol = item.next
        if item.kind == .Function and
           writesFirst(program, item.index) and
           canWrite(program, item.index, place, count)
        {
            return true
        }
    }

    for i in layout.fieldCount
    {
        let field = deref ref program.types.fields[layout.firstField + i]
        if field.isUsing and hasWriter(program, holderOf(program, field.type), name, place, count, depth + 1)
        {
            return true
        }
    }

    return false
}

// Returns whether the first parameter of a function lets it change what it is called on.
private func writesFirst(program: *Program, function: u32)->bool
{
    resolveSignature(program, function)
    let info = deref program.function(function)
    if info.paramCount == 0
    {
        return false
    }

    return writesTarget(program, program.params[info.firstParam].type)
}

// Returns whether a call or an index can change a place through the value it is written on.
func writesThrough(body: *Body, node: NodeId, place: *const WrittenPlace)->bool
{
    let tree    = body.tree()
    let program = body.program
    let isCall  = tree.kindOf(node) == .CallExpr
    var callee  = isCall ? tree.child(node, Slot.CallExpr.Callee) : node
    while tree.kindOf(callee) == .ParenExpr
    {
        callee = tree.slot(callee, 0)
    }

    if not isCall
    {
        // An operator can do it as well.
        if matchTarget(body, tree.slot(node, 0), place) == .None
        {
            return false
        }

        for text in ["opIndex", "opIndexRef", "opIndexSet", "opIndexAssign", "opSlice"]
        {
            if isWriter(program, place, program.names.intern(text))
            {
                return true
            }
        }

        return false
    }

    let isMember = tree.kindOf(callee) == .MemberAccessExpr
    if not isMember and tree.kindOf(callee) != .AutoMemberAccessExpr
    {
        return false
    }

    let nameNode = isMember ? tree.child(callee, Slot.MemberAccessExpr.Name) : tree.child(callee, Slot.AutoMemberAccessExpr.Name)
    if tree.kindOf(nameNode) != .Identifier and tree.kindOf(nameNode) != .GenericArgListExpr
    {
        return false
    }

    let word = tree.kindOf(nameNode) == .Identifier ? nameNode : tree.slot(nameNode, 0)
    let name = body.nameOf(word)
    if isMember
    {
        let match = matchTarget(body, tree.child(callee, Slot.MemberAccessExpr.Left), place)
        if match == .None
        {
            return false
        }

        if match == .Same and place.isLoose
        {
            return true
        }
    }

    // A function that is no method takes its receiver as well.
    let symbol = findSymbol(body, name)
    let isFree = symbol != 0 and
                 program.symbols[symbol].kind == .Function and
                 writesFirst(program, program.symbols[symbol].index)
    return isMember and isFree or isWriter(program, place, name)
}

// Returns whether something that holds a place has a function `name` that can change it.
private func isWriter(program: *Program, place: *const WrittenPlace, name: NameId)->bool
{
    for holder, i in place.holders
    {
        if hasWriter(program, holder, name, place, i)
        {
            return true
        }
    }

    return false
}
