#global internal
#global namespace Semantic

using Core, Swag

// Finds what a bare name stands for: a variable of the function, a field of its receiver or a declaration.

// Returns whether something is declared under a name that code here can use.
func isKnownName(body: *Body, name: NameId)->bool
{
    return body.findLocal(name) != 0 or findEverywhere(body, name).symbol != 0
}

// Makes a bare name reach the members of the enum that a declaration asks for, directly or as the
// element of an array, and returns what was open before.
//
// Only a name that nothing else has can reach them.
func openEnum(body: *Body, type: TypeId)->TypeId
{
    let previous = body.bareEnum
    var item     = type
    while body.kindOf(item) == .Array
    {
        item = body.typeOf(item).element
    }

    if body.kindOf(item) == .Enum
    {
        body.bareEnum = item
    }

    return previous
}

// Finds a name from a position, then in the runtime, whose names every source sees.
func findEverywhere(body: *Body, name: NameId)->Found
{
    let program = body.program
    let space   = runtimeScope(program)
    var found   = findName(body, name)
    if found.symbol == 0 and found.owner == Native.Invalid and loadReflection(program)
    {
        found = findName(body, name)
    }

    if found.symbol == 0 and found.owner == Native.Invalid
    {
        found.symbol = findVisible(program, body.unit, space, name)
        if found.symbol == 0 and loadMissing(program, space, program.names.get(name))
        {
            found.symbol = findVisible(program, body.unit, space, name)
        }
    }

    // What the compiler provides keeps its full name.
    let isHidden = found.symbol != 0 and
                   program.symbols[found.symbol].parent == space and
                   not program.units[body.unit].isOwn and
                   isProvided(program, name)
    return isHidden ? Found{} : found
}

// Finds a name among the declarations of the blocks around the code, up to the function they are in.
private func findInside(body: *Body, name: NameId)->SymbolId
{
    var parent = body.parent
    while body.program.symbols[parent].kind == .Block
    {
        let found = findVisible(body.program, body.unit, parent, name)
        if found != 0
        {
            return found
        }

        parent = body.program.symbols[parent].parent
    }

    return 0
}

func evaluateName(body: *Body, node: NodeId)->Operand
{
    let name  = body.nameOf(node)
    let given = genericOfMixin(body, name)
    if given != 0
    {
        return symbolOperand(body, given, node)
    }

    let local = body.findLocal(name)
    if local != 0
    {
        if body.locals[local - 1].isMany
        {
            return body.reject(.SemaErrAmbiguousSymbol, node, {"what", "variable name"}, {"sym", body.program.names.get(name)})
        }

        let value = useLocal(body, local, node)
        return value.isError() or requireAssigned(body, local, 0, node) ? value : Operand.error()
    }

    if body.isLooking
    {
        let type = typeOfOuter(body, name)
        if type != Native.Invalid
        {
            return Operand.place(type, body.builder.constant(.I64, 0))
        }
    }

    if body.owner != Native.Invalid
    {
        let value = enumValue(body.program, body.owner, name)
        if value.kind != .Nothing
        {
            return value
        }
    }

    // The fields of the receiver come before what is outside of the function, but not before what is inside.
    if body.receiver != Native.Invalid and hasField(body, body.receiver, name)
    {
        let inside = findInside(body, name)
        if inside != 0
        {
            return symbolOperand(body, inside, node)
        }

        return ownField(body, name, node)
    }

    var found = findName(body, name)
    if found.symbol == 0 and found.owner == Native.Invalid
    {
        let outside = evaluateOutside(body, node)
        if outside.kind != .Nothing
        {
            return outside
        }

        found = findEverywhere(body, name)
    }

    if found.symbol != 0 or found.owner != Native.Invalid
    {
        return foundOperand(body, found, node)
    }

    if body.bareEnum != Native.Invalid
    {
        completeType(body.program, body.bareEnum)
        let value = enumValue(body.program, body.bareEnum, name)
        if value.kind != .Nothing
        {
            return value
        }
    }

    for item in body.openEnums.toSlice().reversed()
    {
        let value = enumValue(body.program, item, name)
        if value.kind != .Nothing
        {
            return value
        }
    }

    return rejectUnknown(body, node, name)
}

// Returns the type of a variable of the function around a declaration, which only its signature can ask for, or
// `Invalid`.
private func typeOfOuter(body: *Body, name: NameId)->TypeId
{
    let program = body.program
    if let outer = program.around
    {
        let isApart = outer != body and outer.unit == body.unit and body.function == NoValue
        var place   = isApart ? body.parent : 0_u32
        while place != 0
        {
            let symbol = ref program.symbols[place]
            if symbol.kind == .Block and symbol.index == 0 and symbol.value.count == outer.function
            {
                let local = outer.findLocal(name)
                if local == 0 or not outer.locals[local - 1].value.isValue()
                {
                    return Native.Invalid
                }

                outer.locals[local - 1].isUsed = true
                return outer.locals[local - 1].value.type
            }

            place = symbol.parent
        }
    }

    return Native.Invalid
}

// Evaluates a field of the receiver named alone.
private func ownField(body: *Body, name: NameId, node: NodeId)->Operand
{
    let program = body.program
    let self    = body.findReceiver()
    if self != 0
    {
        return memberOf(body, useLocal(body, self), node)
    }

    if body.isLooking
    {
        // Only its type matters.
        return memberOf(body, Operand.place(body.receiver, body.builder.constant(.I64, 0)), node)
    }

    let isLambda = body.function != NoValue and program.function(body.function).isLambda
    let text     = program.names.get(name)
    let type     = program.typeName(body.receiver)
    return isLambda
           ? body.reject(.SemaErrInstanceFieldNeedsReceiver, node, {"sym", text}, {"type", type}, {"what", "function literal"})
           : body.reject(.SemaErrInstanceFieldNeedsReceiver, node, {"sym", text}, {"type", type})
}

func useLocal(body: *Body, index: u32, node: NodeId = 0)->Operand
{
    let local = ref body.locals[index - 1]
    local.isUsed  = true
    local.isFresh = false
    if local.isOuter and local.shared != 0
    {
        return symbolOperand(body, local.shared, node)
    }

    if local.isOuter and node != 0 and body.isLooking and local.value.isValue()
    {
        // Only its type matters.
        return Operand.place(local.value.type, body.builder.constant(.I64, 0))
    }

    if local.isOuter and node != 0
    {
        if body.isLooking
        {
            // Only its type matters.
            return Operand.place(local.value.type, body.builder.constant(.I64, 0))
        }

        return rejectOuter(body, index, node)
    }

    if local.reduction != .Invalid and not body.isJoining and node != 0
    {
        // Its value depends on how the runtime shares the range.
        let sign = local.reduction
        if sign == .Min or sign == .Max
        {
            return body.reject(.SemaErrReductionRead, node, {"sym", body.program.names.get(local.name)}, {"operation", sign == .Min ? "min" : "max"})
        }

        let text = sign == .Add ? "+" : sign == .BitAnd ? "&" : sign == .BitOr ? "|" : "^"
        return body.reject(.SemaErrReductionRead, node, {"sym", body.program.names.get(local.name)}, {"tok", text})
    }

    var result = local.value
    result.local = index
    if result.kind == .Constant
    {
        // The value adapts to what is beside its name.
        result.flags &= ~OperandFlags.Suffixed
    }

    return body.checked.isEmpty() ? result : withPath(body, result, findPath(body, 0, index))
}

// Returns the first declaration of `name` visible from the scopes around the code, or zero.
func findSymbol(body: *Body, name: NameId)->SymbolId => findName(body, name).symbol

// Returns the first declaration of `name` in one scope that the source `unit` can see, or zero.
func findVisible(program: *const Program, unit: u32, parent: SymbolId, name: NameId)->SymbolId
{
    // What the source keeps for itself comes before what the others declare. The functions of one name are all
    // candidates of a call, which starts at the first one.
    var result = 0_u32
    let first  = program.find(parent, name)
    var item   = first
    while item != 0
    {
        let symbol = ref program.symbols[item]
        let isOwn  = symbol.unit == unit and symbol.isPrivate
        if isOwn and (symbol.kind != .Function or result != 0 and program.symbols[result].kind != .Function)
        {
            return item
        }

        if result == 0 and isReachable(program, unit, item)
        {
            result = item
            if symbol.kind == .Function and not program.symbols[first].isMixed
            {
                return result
            }
        }

        item = symbol.next
    }

    return result
}

// Returns whether the code can use a declaration, or reports that the running program does not have it.
private func isInProgram(body: *Body, symbol: Symbol, node: NodeId)->bool
{
    if not body.isFunction or
       body.isLooking or
       not (symbol.attributes.flags & .Compiler) or
       symbol.next != 0
    {
        return true
    }

    let program = body.program
    let user    = deref program.function(body.function)
    if user.kind == .Run or user.kind == .Compute or user.attributes.flags & .Compiler
    {
        return true
    }

    let what   = user.symbol != 0 ? program.names.get(program.symbols[user.symbol].name) : "#main"
    let name   = program.names.get(symbol.name)
    let family = symbol.kind == .Global ? "variable" : "function"
    body.report(.SemaErrRuntimeUsesCompilerOnlySymbol, node, {"what", what}, {"sym-fam", family}, {"sym", name})
    program.reportToken(symbol.unit, .SemaNoteCompilerOnlySymbol, symbol.token, {"sym-fam", family}, {"sym", name})
    return false
}

// Returns the operand of a declaration, which is resolved first.
func symbolOperand(body: *Body, id: SymbolId, node: NodeId)->Operand
{
    resolveSymbol(body.program, id)
    let symbol = deref ref body.program.symbols[id]
    if not isInProgram(body, symbol, node)
    {
        return Operand.error()
    }

    switch symbol.kind
    {
    case .Namespace:
        return {kind: .Scope, first: id}

    case .Function:
        return {kind: .Functions, first: id}

    case .Implementation:
        return {kind: .Scope, first: id}

    case .Generic:
        return {kind: .Generic, first: id}

    case .Alias where symbol.value.first != 0:
        var named = symbolOperand(body, symbol.value.first, node)
        if named.kind == .Functions
        {
            // The alias can hold generic arguments, which the call receives.
            named.bits = symbol.value.bits
        }

        return named

    case .Attribute:
        return Operand.typeName(attributeType(body.program, id))

    case .Group:
        if body.namesGroup
        {
            return {kind: .Functions, first: id}
        }

        return body.reject(.SemaErrGroupUse, node, {"sym", body.program.names.get(symbol.name)})

    case .Struct, .Enum, .Interface, .Alias:
        return symbol.type == Native.Invalid ? Operand.error() : Operand.typeName(symbol.type)

    case .Constant:

        // The value of a constant adapts, whatever gave it its type.
        var value = symbol.value
        value.flags &= ~.Suffixed
        return symbol.state == .Done ? value : Operand.error()

    case .Global:
        if symbol.state != .Done or symbol.value.type == Native.Invalid
        {
            return Operand.error()
        }

        if body.isConstant and not body.readsGlobals
        {
            return body.reject(.SemaErrExprNotConst, node)
        }

        body.locate(node)
        if symbol.value.count != 0
        {
            if body.program.machine.isDevice
            {
                return deviceVariable(body, symbol, node)
            }

            let place = threadLocalPlace(body, symbol.value, node)
            if body.builder.isStrict
            {
                body.builder.marks.strict.add(StrictMark{.Thread, place.first, 0, id, 0})
            }

            return place
        }

        let address = body.builder.compute(.GlobalAddress, .I64, imm: symbol.value.bits)
        return Operand.place(symbol.value.type, address, flags: symbol.value.flags)

    default:
        return Operand.error()
    }
}
