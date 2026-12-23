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

// A pointer given to a function that can write what it points to.
struct Lent
{
    value: Operand     // The argument
    type:  TypeId      // Type of the parameter
    param: u32         // Its number
}

// Returns whether a parameter of type `type` lets a function change what its argument points to.
func writesTarget(program: *const Program, type: TypeId)->bool
{
    let record = program.types.get(type)
    return (record.kind == .Pointer or record.kind == .BlockPointer) and not (record.flags & .Const)
}

// Forgets what a call can change through the value of its parameter `index`, whose type is `type`.
func forgetArgument(body: *Body, value: Operand, type: TypeId, function: u32, index = 0_u32)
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

        if canWrite(program, function, index, ref place, count)
        {
            body.checked.removeAt(i)
        }
    }
}

// Returns whether a function can change a place, whose first `count` names are those of its argument `index`.
//
// A proof is kept through a function whose code neither writes the place nor hands over what holds it.
private func canWrite(program: *Program, function, index: u32, place: *const WrittenPlace, count: u64)->bool
{
    if place.names.count == count
    {
        return true
    }

    var seen: Array!{u32}
    return reaches(program, function, index, place.names.toSlice()[count to], ref seen)
}

// Largest number of parameters that [[reaches]] tells apart.
private const ParamLimit = 64_u32

// Returns whether the code of a function writes one of the fields `names` of what its argument `index` points
// to, or hands it over to code that does.
private func reaches(program: *Program, function, index: u32, names: [..] const NameId, seen: *Array!{u32})->bool
{
    let key = function * ParamLimit + index
    if index >= ParamLimit or seen.contains(key)
    {
        return index >= ParamLimit
    }

    seen.add(key)
    let info = deref program.function(function)
    if info.kind != .Normal or info.node == 0 or index >= info.paramCount
    {
        return true
    }

    let tree = program.treeOf(info.unit)
    let self = program.params[info.firstParam + index].name
    var next = findActs(program, function)
    while program.acts[next] != 0
    {
        let node = program.acts[next]
        let kind = tree.kindOf(node)
        next += 1
        if kind == .CompilerInject
        {
            return true
        }

        var written = 0_u32
        if kind == .AssignStmt
        {
            written = tree.child(node, Slot.AssignStmt.Left)
        }
        else if kind == .UnaryExpr
        {
            written = tree.slot(node, 0)
        }
        else if kind == .ClosureArgument
        {
            written = tree.child(node, Slot.ClosureArgument.Value)
        }

        if written != 0 and writesName(program, info.unit, written, self, names)
        {
            return true
        }

        if kind == .SingleVarDecl and namesSelf(program, info.unit, tree.slot(node, 2), self)
        {
            return true
        }

        if kind == .CallExpr
        {
            for argument, i in tree.childList(node, Slot.CallExpr.Arguments)
            {
                if not mentions(program, info.unit, argument, self)
                {
                    continue
                }

                let isWhole = tree.kindOf(argument) == .Identifier
                let type    = program.params[info.firstParam + index].type
                if not isWhole or givesReach(program, info.unit, node, cast(u32, i), type, names, seen)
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
                callee = tree.child(callee, Slot.MemberAccessExpr.Name)
                isOwn  = mentions(program, info.unit, left, self)
                if tree.kindOf(callee) == .Identifier and
                   methodReaches(program, info.unit, left, program.nameOf(info.unit, tree.node(callee).token), self, names, seen)
                {
                    return true
                }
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
    }

    return false
}

// Returns the place in `acts` of the nodes of a function that [[reaches]] looks at.
private func findActs(program: *Program, function: u32)->u64
{
    program.firstActs.growResize(program.functions.count)
    if program.firstActs[function] != 0
    {
        return program.firstActs[function] - 1
    }

    let start = program.acts.count
    let info  = program.function(function)
    let unit  = info.unit
    let tree  = program.treeOf(unit)
    var nodes = program.takeList()
    defer program.giveList(#move nodes)
    nodes.add(info.node)
    while not nodes.isEmpty()
    {
        let node  = nodes.popBack()
        var isAct = false
        switch tree.kindOf(node)
        {
        case .CompilerInject, .AssignStmt, .SingleVarDecl, .CallExpr: isAct = true
        case .UnaryExpr:       isAct = program.tokenKind(unit, tree.node(node).token) == .KwdRef
        case .ClosureArgument: isAct = tree.node(node).flags & NodeFlag.CaptureAddress != 0
        default:               break
        }

        if isAct
        {
            program.acts.add(node)
        }

        tree.children(node, ref nodes)
    }

    program.acts.add(0)
    program.firstActs[function] = cast(u32, start) + 1
    return start
}

// Returns whether the function that a call names reaches the fields `names` of what its argument `position`
// points to.
private func givesReach(program: *Program, unit: u32, call: NodeId, position: u32, type: TypeId, names: [..] const NameId, seen: *Array!{u32})->bool
{
    let tree   = program.treeOf(unit)
    var callee = tree.child(call, Slot.CallExpr.Callee)
    var isOn   = false
    if tree.kindOf(callee) == .MemberAccessExpr
    {
        isOn   = true
        callee = tree.child(callee, Slot.MemberAccessExpr.Name)
    }
    else if tree.kindOf(callee) == .AutoMemberAccessExpr
    {
        isOn   = true
        callee = tree.child(callee, Slot.AutoMemberAccessExpr.Name)
    }

    let name = tree.kindOf(callee) == .Identifier ? program.nameOf(unit, tree.node(callee).token) : 0_u32
    return name == 0 or anyReaches(program, name, position, program.types.get(type).element, names, seen, isOn)
}

// Returns whether a function `name` reaches the fields `names` of what its argument `position` points to.
//
// The types around are not known here, so every function of this name counts. With `isOn`, a method takes its
// receiver before these arguments. `target` is the type pointed to, or `Invalid` when it is not known.
private func anyReaches(program: *Program, name: NameId, position: u32, target: TypeId, names: [..] const NameId, seen: *Array!{u32}, isOn = false)->bool
{
    var isKnown = false
    var next    = program.firstFunction(name)
    let count   = program.functions.count
    while next != 0 and next <= count
    {
        let i = next - 1
        next = program.nextFunction(i)
        resolveSignature(program, i)
        let info  = deref program.function(i)
        let index = position + (isOn and info.isMethod ? 1 : 0)
        if index >= info.paramCount
        {
            continue
        }

        // An interface tells nothing: what implements it does.
        isKnown = isKnown or info.kind != .Prototype
        let given = program.params[info.firstParam + index].type
        if info.kind == .Prototype or not writesTarget(program, given)
        {
            continue
        }

        if target != Native.Invalid and program.types.get(given).element != target or reaches(program, i, index, names, seen)
        {
            return true
        }
    }

    return not isKnown
}

// The last field that an expression reads, before what its value points to.
private struct OuterField
{
    name:     NameId     // Its name, or zero for a variable
    isSelf:   bool       // It is the argument itself
    isBehind: bool       // The expression goes on in what the field points to
}

private func outerField(program: *Program, unit: u32, root: NodeId, self: NameId)->OuterField
{
    let tree = program.treeOf(unit)
    var node = root
    var result: OuterField
    for
    {
        let kind = tree.kindOf(node)
        if kind == .ParenExpr or
           kind == .IndexExpr or
           kind == .IndexListExpr or
           kind == .UnaryExpr or
           kind == .ErrorManagementExpr
        {
            result.isBehind = result.isBehind or kind != .ParenExpr
            node = tree.slot(node, 0)
            continue
        }

        if kind == .MemberAccessExpr or kind == .AutoMemberAccessExpr
        {
            let word = kind == .MemberAccessExpr
                       ? tree.child(node, Slot.MemberAccessExpr.Name)
                       : tree.child(node, Slot.AutoMemberAccessExpr.Name)
            result.isSelf = tree.kindOf(word) != .Identifier
            result.name   = result.isSelf ? 0_u32 : program.nameOf(unit, tree.node(word).token)
            return result
        }

        result.isSelf = mentions(program, unit, node, self)
        return result
    }
}

// Returns whether a write to the place `root` changes the last of the fields `names`, or what holds it.
//
// What the last one points to is somewhere else.
private func writesName(program: *Program, unit: u32, root: NodeId, self: NameId, names: [..] const NameId)->bool
{
    let field  = outerField(program, unit, root, self)
    let isLast = field.name == names[names.count - 1]
    return field.isSelf or (isLast ? not field.isBehind : isAmong(names, field.name))
}

// Returns whether a method called on `left` reaches one of the fields `names`.
private func methodReaches(program: *Program, unit: u32, left: NodeId, method, self: NameId, names: [..] const NameId, seen: *Array!{u32})->bool
{
    let field = outerField(program, unit, left, self)
    for name, i in names[0 until names.count - 1] where name == field.name
    {
        return anyReaches(program, method, 0, Native.Invalid, names[i + 1 to], seen)
    }

    return false
}

// Returns whether an expression is `self`, possibly under another type.
private func namesSelf(program: *Program, unit: u32, root: NodeId, self: NameId)->bool
{
    let tree = program.treeOf(unit)
    var node = root
    while node != 0 and (tree.kindOf(node) == .ParenExpr or tree.kindOf(node) == .CastExpr)
    {
        node = tree.kindOf(node) == .ParenExpr ? tree.slot(node, 0) : tree.child(node, Slot.CastExpr.Value)
    }

    return node != 0 and
           tree.kindOf(node) == .Identifier and
           program.nameOf(unit, tree.node(node).token) == self
}

// Returns whether an expression reads `self` as a whole.
private func mentions(program: *Program, unit: u32, root: NodeId, self: NameId)->bool
{
    let tree  = program.treeOf(unit)
    var nodes = program.takeList()
    defer program.giveList(#move nodes)
    nodes.add(root)
    while not nodes.isEmpty()
    {
        let node = nodes.back()
        nodes.removeBack()
        if tree.kindOf(node) == .AutoMemberAccessExpr
        {
            continue
        }

        if tree.kindOf(node) == .MemberAccessExpr
        {
            let left = tree.child(node, Slot.MemberAccessExpr.Left)
            if tree.kindOf(left) != .Identifier
            {
                nodes.add(left)
            }

            continue
        }

        if tree.kindOf(node) == .Identifier and program.nameOf(unit, tree.node(node).token) == self
        {
            return true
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

            // The code of a macro or of a mixin that is no method can name the receiver around the call.
            let callee     = program.function(item.index)
            let isExpanded = callee.attributes.flags & (AttributeFlags.Macro | .Mixin) != .Zero
            if isExpanded and not callee.isMethod or isOwn and writesFirst(program, item.index) and reaches(program, item.index, 0, names, seen)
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
           canWrite(program, item.index, 0, place, count)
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

        // What a pointer points to changes, not the pointer.
        let isSame = match == .Same
        let holder = isSame ? holderOf(program, place.type) : Native.Invalid
        if isSame and place.isCase and hasWriter(program, holder, name, place, place.names.count)
        {
            return true
        }

        // A function that is no method takes its receiver as well.
        let symbol = findSymbol(body, name)
        let isFree = symbol != 0 and
                     program.symbols[symbol].kind == .Function and
                     not program.function(program.symbols[symbol].index).isMethod and
                     writesFirst(program, program.symbols[symbol].index)
        if isFree and (not isSame or place.isCase or takesPlace(program, program.symbols[symbol].index, place.type))
        {
            return true
        }

        if isSame
        {
            return false
        }
    }

    return isWriter(program, place, name)
}

// Returns whether the first parameter of a function is the address of a value of type `type`.
private func takesPlace(program: *Program, function: u32, type: TypeId)->bool
{
    let info = deref program.function(function)
    return info.paramCount != 0 and program.types.get(program.params[info.firstParam].type).element == type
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
