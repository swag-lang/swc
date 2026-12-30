#global internal
#global namespace Semantic

using Core

// Makes a value of the name of a function.

// Returns the type of a declared function, which keeps the names of its parameters.
func typeOfFunction(body: *Body, first: Symbol, node: NodeId)->TypeId
{
    let program = body.program
    if first.kind != .Function
    {
        discard body.unsupported(node, "the type of a generic function")
        return Native.Invalid
    }

    resolveSignature(program, first.index)
    let result  = returnTypeOf(body, first.index, node)
    let info    = deref program.function(first.index)
    var types: Array!{TypeId}
    var names: Array!{NameId}
    let isShape = program.types.kindOf(info.receiver) == .Interface
    var flags   = conventionOf(program, first.index)
    flags |= isShape ? .Method : .Zero
    flags |= info.isFallible ? .Fail : .Zero
    for ref param in program.paramsOf(first.index) where not (isShape and param.isMe)
    {
        types.add(param.type | (param.isMove ? MovedParam : 0))
        names.add(param.name)
        flags |= param.isMe ? .Method : .Zero
    }

    // A function with attributes has a description of its own, and so does one made from a generic one.
    var hasUses = info.attributes.uses != 0 or isInstance(program, first.index)
    for ref param in program.paramsOf(first.index)
    {
        hasUses = hasUses or param.uses != 0
    }

    return program.types.functionOf(types.toSlice(), result, flags, names.toSlice(), owner: hasUses ? first.index + 1 : 0)
}

// Returns the functions of a name that a value can stand for. Those that a source keeps for itself come
// before what the others declare.
func functionsNamed(body: *Body, first: SymbolId)->Array!{SymbolId}
{
    var result: Array!{SymbolId}
    let program = body.program
    var hasOwn  = false
    var symbol  = first
    while symbol != 0
    {
        let item = deref ref program.symbols[symbol]
        if item.kind == .Function and (not item.isPrivate or item.unit == body.unit)
        {
            if item.isPrivate and not hasOwn
            {
                hasOwn = true
                result.clear()
            }

            if item.isPrivate or not hasOwn
            {
                result.add(symbol)
            }
        }

        symbol = item.next
    }

    return result
}

// Returns a function as a value, choosing the overload that has the expected type.
func referFunction(body: *Body, value: Operand, node: NodeId, expected: TypeId)->Operand
{
    let program = body.program
    var found   = NoValue
    var type    = Native.Invalid
    var count   = 0
    var best    = 0
    let choices = functionsNamed(body, value.first)
    for symbol in choices
    {
        let item = deref ref program.symbols[symbol]
        resolveSignature(program, item.index)
        let result = returnTypeOf(body, item.index, node)
        var params: Array!{TypeId}
        for ref param in program.paramsOf(item.index)
        {
            params.add(param.type | (param.isMove ? MovedParam : 0))
        }

        // One that cannot fail also stands for one that can.
        var flags = conventionOf(program, item.index)
        flags |= program.function(item.index).isFallible ? .Fail : .Zero
        let itemType = program.types.functionOf(params.toSlice(), result, flags)
        let isAlike  = expected != Native.Invalid and hasSameSignature(ref program.types, itemType, program.types.withoutFlags(expected, .Maybe))
        let isSame   = flags & .Fail == body.typeOf(expected).flags & .Fail
        let rank     = not isAlike or (not isSame and flags & .Fail) ? 0 : isSame ? 2 : 1
        count = rank > best ? 1 : rank == best ? count + 1 : count
        if found == NoValue or rank > best
        {
            found = item.index
            type  = itemType
            best  = rank
        }

        if rank == 2
        {
            break
        }
    }

    if count > 1
    {
        return rejectAmbiguous(body, node, program.symbols[value.first].name, choices.toSlice())
    }

    if program.function(found).hasConstraints and hasConditions(program, found)
    {
        let name = program.simpleName(program.function(found).symbol)
        return body.reject(.SemaErrFunctionConditionUse, node, {"sym", name}, {"what", "a call through its address"})
    }

    if program.function(found).kind == .Host
    {
        return body.unsupported(node, "the address of a function of the host")
    }

    if program.function(found).slot != 0
    {
        return body.unsupported(node, "the address of a method of an interface")
    }

    if body.isConstant and program.units[body.unit].asksStrict
    {
        // No code around says who answers for the calls: a constant, a variable of the program or a default value.
        let danger = program.names.get(program.rareOf(ref program.function(found).attributes).danger)
        if danger.count != 0
        {
            let name = program.simpleName(program.function(found).symbol)
            return body.reject(.StrictErrUntrustedOperation, node, {"sym", name}, {"reason", danger})
        }

        if needsBlockTrust(program, program.function(found))
        {
            return body.reject(.StrictErrUntrustedOperation, node, {"what", TrustedBlockExtent})
        }

        if isForeignCode(program, program.function(found))
        {
            return body.reject(.StrictErrUntrustedOperation, node, {"what", "what a foreign function does"})
        }
    }

    markDanger(body, found, node, takesAddress: true)
    if isForeignCode(program, program.function(found))
    {
        markRaw(body, .Foreign, node)
    }

    if program.function(found).kind == .Foreign
    {
        if body.isConstant
        {
            return body.unsupported(node, "the address of a foreign function in a constant")
        }

        let host = addressedHost(program, found)
        return Operand.value(type, body.builder.compute(.HostAddress, .I64, host))
    }

    if program.function(found).kind == .Prototype
    {
        return body.reject(.SemaErrUnknownSymbol, node, {"sym", program.simpleName(value.first)})
    }

    // Calls by name do not depend on the convention, but C expects it.
    let flags = program.function(found).attributes.flags
    if flags & .Native and (flags & .Windows or not hasPlainSignature(program, found))
    {
        if program.function(found).isFallible
        {
            return body.unsupported(node, "the address of a C function that takes or returns a structure and that can fail")
        }

        checkForeignVectors(program, found)
        return {kind: .Function, type: type, first: targetOf(program, entryOf(program, found))}
    }

    return {kind: .Function, type: type, first: targetOf(program, found)}
}
