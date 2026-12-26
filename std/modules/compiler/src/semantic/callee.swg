#global internal
#global namespace Semantic

using Core

// Finds what the name of a call stands for: a function, a method, or a value that holds a function.

// Resolves `left.name` in front of an argument list.
func findCallee(body: *Body, site: *CallSite, node: NodeId)->Operand
{
    let tree = body.tree()
    let name = tree.child(node, Slot.MemberAccessExpr.Name)
    if tree.kindOf(name) != .Identifier
    {
        return body.unsupported(node, "this call")
    }

    let isOptional = tree.node(node).flags & NodeFlag.MemberOptional != 0
    let left       = isOptional ? requirePresent(body, node) : evaluateOwner(body, node)
    if left.kind == .Scope and
       body.qualified.isValue() and
       body.program.symbols[left.first].kind == .Implementation
    {
        return findImplemented(body, site, left.first, name)
    }

    if left.isError() or not left.isValue()
    {
        let around = left.kind == .Type and not hasMember(body, left, body.nameOf(name)) ? functionAround(body, left.type, body.nameOf(name)) : 0
        return left.isError() ? left : around != 0 ? symbolOperand(body, around, name) : memberOf(body, left, name)
    }

    return findMethod(body, site, left, name)
}

// Returns the functions that the scopes around a type have under a name that the type has not, or zero.
private func functionAround(body: *Body, type: TypeId, name: NameId)->SymbolId
{
    let program = body.program
    var place   = scopeOfType(program, type)
    while place != 0
    {
        place = program.symbols[place].parent
        let found = place != 0 ? findVisible(program, body.unit, place, name) : 0_u32
        if found != 0
        {
            return program.symbols[found].kind == .Function ? found : 0
        }
    }

    return 0
}

// Finds what `value.Interface.name(...)` calls, in the implementation of the interface or in the interface.
private func findImplemented(body: *Body, site: *CallSite, place: SymbolId, node: NodeId)->Operand
{
    let program = body.program
    let subject = body.qualified
    let found   = findVisible(program, body.unit, place, body.nameOf(node))
    body.qualified = {}
    if found == 0
    {
        let value = convert(body, subject, goalOf(program, place), node)
        return value.isError() ? value : findMethod(body, site, value, node)
    }

    site.arguments.add(CallArgument{value: subject, isEvaluated: true})
    site.hasReceiver = true
    return symbolOperand(body, found, node)
}

func findAutoCallee(body: *Body, site: *CallSite, node: NodeId, expected: TypeId)->Operand
{
    let name = body.tree().child(node, Slot.AutoMemberAccessExpr.Name)
    let id   = body.nameOf(name)
    var i    = body.subjects.count
    while i != 0
    {
        i -= 1
        let subject = body.subjects[i]
        if lendsCallee(body, subject.type, id, 0) or hasField(body, subject.type, id)
        {
            return findMethod(body, site, subject, name)
        }
    }

    let self = body.findReceiver()
    if self != 0
    {
        body.locals[self - 1].isUsed = true
        let type = body.locals[self - 1].value.type
        if body.program.quiet == 0 and
           body.subjects.isEmpty() and
           findSymbol(body, id) == 0 and
           not lendsCallee(body, type, id, 0) and
           not hasField(body, targetOfSubject(body, type), id)
        {
            return rejectAutoName(body, node, id)
        }

        return findMethod(body, site, withPath(body, body.locals[self - 1].value, findPath(body, 0, self)), name)
    }

    let record = body.typeOf(expected)
    let owner  = record.kind == .Pointer ? record.element : expected
    if body.kindOf(owner) == .Struct
    {
        // A function without a receiver reaches the other ones of its type.
        let around  = implementedType(body)
        let isThere = around == Native.Invalid or hasCallee(body, owner, id) or not hasCallee(body, around, id)
        return memberOf(body, Operand.typeName(isThere ? owner : around), name)
    }

    return rejectAutoName(body, node, id)
}

// Calls the functions of a name that another scope than the one of `first` gives, `next` and those after it.
//
// The functions that a block declares are not joined by those around it: a call that one of these would answer has
// two candidates.
func callFurther(body: *Body, site: *CallSite, first, second, next: SymbolId)->Operand
{
    let program = body.program
    return second == 0 and program.symbols[program.symbols[first].parent].kind == .Block
           ? rejectOuterCall(body, site.calleeNode, first, next)
           : callFunctions(body, next, 0, site)
}

// Returns whether a type has a function of this name, its own or one of what it lends with `using`.
func hasCallee(body: *Body, type: TypeId, name: NameId, depth = 0_u32)->bool
{
    let record = body.typeOf(type)
    let target = TypeTable.isAddress(record.kind) ? record.element : type
    let owner  = scopeOfType(body.program, target)
    if owner == 0 or findOwned(body, owner, name) != 0
    {
        return owner != 0
    }

    if body.kindOf(target) != .Struct or
       body.program.types.structOf(target).state == .Running or
       depth == 8
    {
        return false
    }

    completeType(body.program, target)
    let layout = deref body.program.types.structOf(target)
    for i in layout.fieldCount
    {
        let field = deref ref body.program.types.fields[layout.firstField + i]
        if field.isUsing and hasCallee(body, field.type, name, depth + 1)
        {
            return true
        }
    }

    return false
}

// Returns the scope that holds the functions of a type, or zero.
func scopeOfType(program: *const Program, type: TypeId)->SymbolId
{
    switch program.types.kindOf(type)
    {
    case .Struct: return program.types.structOf(type).symbol
    case .Enum:   return program.types.enumOf(type).symbol
    default:      return 0
    }
}

// Finds what `subject.name(...)` calls: a method, a field, or a function that takes the subject.
private func findMethod(body: *Body, site: *CallSite, subject: Operand, node: NodeId)->Operand
{
    let program = body.program
    let name    = body.nameOf(node)
    let access  = body.tree().kindOf(site.calleeNode) == .MemberAccessExpr ? site.calleeNode : node
    var target  = subject
    if TypeTable.isAddress(body.kindOf(subject.type)) and body.kindOf(subject.type) != .Null
    {
        target = followPointer(body, subject, access)
        if target.isError()
        {
            return target
        }
    }

    if body.kindOf(target.type) == .Interface
    {
        let method = memberOfInterface(body, target, node, access)
        if method.kind == .Functions and program.symbols[program.symbols[method.first].parent].kind == .Interface
        {
            site.arguments.add(CallArgument{value: body.detach(target), isEvaluated: true})
            site.hasReceiver = true
            return method
        }

        return method.isError() or interfaceBase(program, target.type) == Native.Invalid
               ? method
               : findMethod(body, site, baseOfInterface(body, target), node)
    }

    // The type itself, then the fields it lends with `using`.
    for depth in 8
    {
        let owner = scopeOfType(program, target.type)
        let found = owner == 0 ? 0 : findOwned(body, owner, name)
        if found != 0
        {
            site.arguments.add(CallArgument{value: target, isEvaluated: true})
            site.hasReceiver = true
            return ownedOperand(body, owner, found, name, node)
        }

        let next = lender(body, target, name, node)
        if next.isError()
        {
            return next
        }

        if next.kind == .Nothing
        {
            break
        }

        target = next
        discard depth
    }

    let kind = body.kindOf(target.type)
    if kind == .Struct or kind == .Record
    {
        completeType(program, target.type)
        let field = fieldOf(body, target, name, node)
        if field.kind != .Nothing
        {
            return target.path == 0 ? field : withPath(body, field, pathOfField(body, target.path, name))
        }
    }

    // Any function can be called on its first argument.
    let function = findEverywhere(body, name)
    if function.symbol != 0 and program.symbols[function.symbol].kind == .Function
    {
        site.arguments.add(CallArgument{value: subject, isEvaluated: true})
        site.hasReceiver = true
        return foundOperand(body, function, node)
    }

    return memberOf(body, subject, node)
}

// Returns whether a type has a function of this name, or a `using` field that lends one.
private func lendsCallee(body: *Body, type: TypeId, name: NameId, depth: u32)->bool
{
    if hasCallee(body, type, name)
    {
        return true
    }

    let program = body.program
    let record  = body.typeOf(type)
    let target  = TypeTable.isAddress(record.kind) ? record.element : type
    if program.types.kindOf(target) != .Struct or depth == 8
    {
        return false
    }

    completeType(program, target)
    let layout = deref program.types.structOf(target)
    for i in layout.fieldCount
    {
        let field = deref ref program.types.fields[layout.firstField + i]
        if field.isUsing and lendsCallee(body, field.type, name, depth + 1)
        {
            return true
        }
    }

    return false
}

// Returns the `using` field that lends a function of this name, or `Nothing`.
func lender(body: *Body, subject: Operand, name: NameId, node: NodeId)->Operand
{
    let program = body.program
    let kind    = body.kindOf(subject.type)
    if kind != .Struct
    {
        return Operand.nothing()
    }

    completeType(program, subject.type)
    let lending = findLending(body, subject.type, name, ref declaresCallee)
    if lending.other != NoValue
    {
        return rejectLending(body, subject.type, name, lending, node)
    }

    if lending.first == NoValue
    {
        return Operand.nothing()
    }

    let field = deref ref program.types.fields[program.types.structOf(subject.type).firstField + lending.first]
    let place = placeOfField(body, subject, ref field)
    let known = subject.path == 0 ? place : withPath(body, place, pathOfField(body, subject.path, field.name))
    return readLate(body, known, 0)
}

// Returns whether a type has a function of this name of its own.
private func declaresCallee(body: *Body, type: TypeId, name: NameId)->bool
{
    let owner = scopeOfType(body.program, type)
    return owner != 0 and findOwned(body, owner, name) != 0
}
