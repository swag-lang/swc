#global internal
#global namespace Semantic

using Core

// Holds one argument of a call.
struct CallArgument
{
    node:        NodeId      // Its value in the source, or zero for the receiver
    name:        NameId      // Parameter it names, or zero
    nameNode:    NodeId      // Where the name is written
    value:       Operand     // Its value, once evaluated
    element:     Operand     // Common type of the elements of an array literal, as a value nobody has
    least:       Operand     // The furthest one below zero, when they are literals and `element` is the furthest one above
    isLiteral:   bool        // `element` is known
    isEvaluated: bool        // `value` is known
    isLookedAt:  bool        // Only what `value` is matters: one before it has to be computed first
    isTried:     bool        // It was looked at for what it proves
    isCode:      bool        // One of the functions receives it as code
    isTrailing:  bool        // Block written after the call
}

// Tells why a function that is generic or has constraints cannot take a call.
struct Rejection
{
    function: u32     // The function
    reason:   DiagnosticId     // Error that calling it alone would report
}

// Holds the pieces of a call while the function it reaches is chosen.
struct CallSite
{
    node:        NodeId                   // The whole call
    calleeNode:  NodeId                   // What is called
    arguments:   Array!{CallArgument}     // Arguments, the receiver first when there is one
    hasReceiver: bool                     // The first argument is written before the dot
    destination: Operand                  // Where the result can be built
    explicit:    maybe [..] const u32     // Generic arguments between braces, or null
    lender:      SymbolId                 // The alias that gives the first generic arguments, or zero
    rejected:    Array!{Rejection}        // Generic functions that refused the call
    given:       Operand                  // Generic argument that an operator gives
    isCommuted:  bool                     // The receiver is written after the other operand
    target:      Operand                  // The function value that is called, or nothing for a declared function
}

func evaluateCall(body: *Body, node: NodeId, expected: TypeId)->Operand
{
    let tree   = body.tree()
    var callee = tree.child(node, Slot.CallExpr.Callee)
    var site   = CallSite{node: node, calleeNode: callee}
    let after  = body.trailingCall == node ? body.trailing : 0_u32
    body.trailing    = after != 0 ? 0 : body.trailing
    site.destination = body.destination
    body.destination = {}
    if tree.kindOf(callee) == .GenericArgListExpr
    {
        site.explicit = tree.childList(callee, Slot.GenericArgListExpr.Arguments)
        callee        = tree.child(callee, Slot.GenericArgListExpr.What)
    }

    var inner = callee
    while tree.kindOf(inner) == .ParenExpr
    {
        inner = tree.slot(inner, 0)
    }

    callee         = tree.kindOf(inner) == .MemberAccessExpr ? inner : callee
    site.arguments = body.program.takeArguments()
    defer body.program.giveArguments(#move site.arguments)
    var target: Operand
    switch tree.kindOf(callee)
    {
    case .MemberAccessExpr:     target = findCallee(body, ref site, callee)
    case .AutoMemberAccessExpr: target = findAutoCallee(body, ref site, callee, expected)
    default: target = evaluate(body, callee)
    }

    addArguments(body, ref site, node)

    if after != 0
    {
        site.arguments.add(CallArgument{node: after, isTrailing: true})
    }

    if target.isError()
    {
        // The arguments are still checked, and count as used.
        for ref argument in site.arguments where argument.node != 0
        {
            discard evaluateQuietly(body, argument.node)
        }

        return target
    }

    target = readLate(body, target, callee)
    if target.kind != .Functions and site.explicit != null
    {
        target = evaluateSpecialized(body, site.calleeNode)
        if target.isError()
        {
            return target
        }
    }

    if target.kind == .Functions
    {
        site.lender = cast(u32, target.bits)
        return callFunctions(body, target.first, target.second, ref site)
    }

    if after != 0
    {
        return body.reject(.SemaErrBlockAfterCallNotCode, after)
    }

    if target.isValue() and isMovedFunc(body.program, target.type)
    {
        // Its closure is called where it is, since the call can change what it owns.
        let holder  = body.placeOf(target)
        let closure = Operand.place(closureGoal(body.program, target.type), holder.first, holder.bits, holder.flags)
        if body.has(.Null)
        {
            // It was handed over to something else.
            body.locate(callee)
            let entry = body.builder.load(.I64, closure.first, closure.bits)
            body.builder.trapWhen(body.builder.compare(.Eq, .I64, entry, body.builder.constant(.I64, 0)), .NullAddress)
        }

        return callValue(body, closure, ref site)
    }

    if target.isValue() and (body.kindOf(target.type) == .Function or body.kindOf(target.type) == .Closure)
    {
        return callValue(body, target, ref site)
    }

    if target.kind == .Type
    {
        return rejectFamily(body, .SemaErrNotCallable, target, callee)
    }

    let named = insideParens(body.tree(), callee)
    if target.isValue() and body.tree().kindOf(named) == .Identifier
    {
        let name = body.program.names.get(body.nameOf(named))
        return body.reject(.SemaErrNotCallable, callee, {"sym", name}, {"a-sym-fam", describeType(body.program, target.type)})
    }

    return target.isValue()
           ? body.reject(.SemaErrNotCallable, callee, {"type", body.program.typeName(target.type)})
           : rejectFamily(body, .SemaErrNotCallable, target, callee)
}

// Adds the arguments that a call writes, without looking at them.
func addArguments(body: *Body, site: *CallSite, node: NodeId)
    where ends site.arguments
{
    addValues(body, site, body.tree().childList(node, Slot.CallExpr.Arguments))
}

// Adds the arguments of a list, without looking at them.
func addValues(body: *Body, site: *CallSite, list: [..] const u32)
    where ends site.arguments
{
    let tree = body.tree()
    site.arguments.reserve(site.arguments.count + list.count + 1)
    for child in list
    {
        if tree.kindOf(child) == .NamedArgument and tree.node(child).flags & NodeFlag.ArgumentShorthand == 0
        {
            site.arguments.add(CallArgument{node: tree.child(child, Slot.NamedArgument.Value), name: body.nameOf(child), nameNode: child})
        }
        else
        {
            site.arguments.add(CallArgument{node: child})
        }
    }
}

// Evaluates a value that something wrong was to receive, for the names it uses.
func evaluateQuietly(body: *Body, node: NodeId)->Operand
{
    switch body.tree().kindOf(node)
    {
    case .AutoMemberAccessExpr:
        return Operand.error()

    case .BinaryExpr where joinsMembers(body, node):
        return Operand.error()

    case .StructInitializerList where isCase(body.tree(), node):
        return Operand.error()

    case .StructLiteral, .ArrayLiteral, .FunctionExpr, .ClosureExpr,
         .CompilerCodeBlock, .CompilerCodeExpr, .EmbeddedBlock:
        markNames(body, node)
        return Operand.error()

    default:
        return evaluate(body, node)
    }
}

// Counts the variables that a node names as used, whatever it does with them.
func markNames(body: *Body, node: NodeId, depth = 0_u32)
{
    let tree = body.tree()
    if tree.kindOf(node) == .Identifier
    {
        let local = body.findLocal(body.nameOf(node))
        if local != 0
        {
            body.locals[local - 1].isUsed = true
        }
    }

    var children = body.program.takeList()
    defer body.program.giveList(#move children)
    tree.children(node, ref children)
    for child in children where depth < DepthLimit
    {
        markNames(body, child, depth + 1)
    }
}

// Resolves `left.name` in front of an argument list.
private func findCallee(body: *Body, site: *CallSite, node: NodeId)->Operand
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

private func findAutoCallee(body: *Body, site: *CallSite, node: NodeId, expected: TypeId)->Operand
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
private func callFurther(body: *Body, site: *CallSite, first, second, next: SymbolId)->Operand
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

// ------------------------------------------------------------------------------------------------
// Overloads

// Returns the parameter each argument is for in `order`, or tells why the function cannot take them.
func matchArguments(body: *Body, site: *const CallSite, function: u32, order: *Array!{u32}, problem: maybe *bool = null)->bool
    where ends order
{
    let params = body.program.paramsOf(function)
    order.clear()
    for ref place in order.emplaceAddress(cast(u32, params.count))[0 until params.count]
    {
        deref place = NoValue
    }

    let isOpen   = params.count != 0 and params[params.count - 1].isVariadic
    var isOk     = isOpen or site.arguments.count <= params.count
    var position = 0_u64
    var hasNames: bool

    // Most calls only have arguments without a name, each one for the parameter at its place.
    while not isOpen and position < site.arguments.count and position < params.count
    {
        let argument = ref site.arguments[position]
        if argument.name != 0 or argument.isTrailing
        {
            break
        }

        let param = ref params[position]
        if param.uses != 0
        {
            isOk = isOk and not lacksName(body.program, argument, param)
        }

        order[position] = cast(u32, position)
        position        += 1
    }

    let placed = position
    for i in placed until site.arguments.count
    {
        let argument = ref site.arguments[i]
        var index    = position
        if argument.name != 0
        {
            index = params.count
            for ref param, j in params where param.name == argument.name
            {
                index = j
            }

            hasNames = true
        }
        else
        {
            isOk     = isOk and (not hasNames or argument.isTrailing)
            position += 1
        }

        if argument.isTrailing and params.count != 0
        {
            // The block is for the last parameter, whatever those before it are given.
            index = params.count - 1
        }

        if isOpen and argument.name == 0 and index >= params.count - 1
        {
            // The last parameter takes them all, the first one standing for the others.
            order[params.count - 1] = Math.min(order[params.count - 1], cast(u32, i))
            continue
        }

        if index >= params.count or order[index] != NoValue
        {
            isOk = false
            continue
        }

        order[index] = cast(u32, i)
        isOk         = isOk and not lacksName(body.program, argument, ref params[index])
    }

    for i in placed until params.count
    {
        let param = ref params[i]
        isOk = isOk and (order[i] != NoValue or param.init != 0 or param.isVariadic)
    }

    if problem != null
    {
        deref problem = not isOk
    }

    return isOk
}

// Returns whether a parameter marked `Swag.Named` receives an argument without its name.
private func lacksName(program: *const Program, argument: *const CallArgument, param: *const Parameter)->bool
{
    return param.uses != 0 and
           argument.name == 0 and
           not argument.isTrailing and
           nodeOfUse(program, param.uses, "Named") != 0
}

// Returns whether the runtime copies an error here, which the errors of this compiler need help for.
private func isCopyOfError(body: *Body, function: SymbolId, site: *CallSite)->bool
{
    let program = body.program
    return not program.hasRuntime and
           site.arguments.count == 1 and
           program.units[program.symbols[function].unit].isOwn and
           program.names.get(program.symbols[function].name) == "__copyErrRecord" and
           program.symbols[program.find(runtimeScope(program), program.names.intern("__recordOfError"))].unit != body.unit
}

// Returns whether an argument is an array that may have no value yet.
func isUnfilled(body: *Body, argument: *const CallArgument)->bool
{
    let node  = argument.isEvaluated or argument.name != 0 ? 0_u32 : argument.node
    let local = node != 0 and body.tree().kindOf(node) == .Identifier ? body.findLocal(body.nameOf(node)) : 0_u32
    return local != 0 and
           body.locals[local - 1].isUnset and
           body.kindOf(body.locals[local - 1].value.type) == .Array
}

// Takes an array without a value yet as filled by the call when every function receives it as a slice to write in.
private func assignFilled(body: *Body, argument: *const CallArgument, index: u64, functions: [..] const u32)
{
    let program = body.program
    if not isUnfilled(body, argument)
    {
        return
    }

    for function in functions
    {
        let info = deref program.function(function)
        let type = index < info.paramCount ? program.params[info.firstParam + index].type : Native.Invalid
        if body.kindOf(type) != .Slice or program.types.get(type).flags & .Const
        {
            return
        }
    }

    if functions.count != 0
    {
        markAssigned(body, pathOf(body, argument.node))
    }
}

// Calls the function that fits a call best among those that start at `first`, or that come after them.
//
// `isWhole` asks to look at each of them, even when they are many.
func callFunctions(body: *Body, first, second: SymbolId, site: *CallSite, isWhole = false)->Operand
{
    let program = body.program
    if not program.hasRuntime and
       site.arguments.count == 1 and
       program.units[program.symbols[first].unit].isOwn and
       program.names.get(program.symbols[first].name) == "__setOwnedErrRecord"
    {
        return failWithRecord(body, site.arguments[0].node, site.node)
    }

    if isCopyOfError(body, first, site)
    {
        return callLibrary(body, "__recordOfError", [evaluateValue(body, site.arguments[0].node)], site.node)
    }

    if program.function(program.symbols[first].index).slot != 0 and not site.hasReceiver
    {
        // The methods of an interface have no name for the object they are called on.
        let name = program.names.get(program.symbols[first].name)
        if body.tree().kindOf(site.calleeNode) == .Identifier
        {
            return body.reject(.SemaErrUnknownSymbol, site.calleeNode, {"sym", name})
        }

        return site.arguments.count == 0
               ? body.unsupported(site.node, "a method of an interface without its object")
               : body.reject(.SemaErrTooManyArguments, site.arguments[0].node, {"sym", name}, {"what", countText(0)}, {"value", Format.toString("%", site.arguments.count)})
    }

    // A function called on a type rather than on a value does not get a receiver.
    var candidates = program.takeList()
    var fitting    = program.takeList()
    var order      = program.takeList()
    defer
    {
        program.giveList(#move candidates)
        program.giveList(#move fitting)
        program.giveList(#move order)
    }

    let place   = program.symbols[program.symbols[first].parent].kind
    let isOwned = place == .Struct or place == .Enum or place == .Implementation or place == .Interface
    let isNear  = not isWhole and chooseNearest(body, first, site, ref candidates)
    var symbol  = isNear ? 0_u32 : first
    while symbol != 0
    {
        let item = deref ref program.symbols[symbol]
        if item.kind == .Function and (isReachable(program, body.unit, symbol) or isOwned and isInsideType(body, item.parent))
        {
            // Arguments between braces are for a generic function.
            if site.explicit == null and site.lender == 0 or program.function(item.index).generic != 0
            {
                resolveSignature(program, item.index)
                candidates.add(item.index)

                // Choosing between overloads needs the types of all of them.
                let info    = program.function(item.index)
                let isAlone = symbol == first and item.next == 0
                if info.isInferred and
                   info.bodyState == .Running and
                   not isAlone and
                   info.returnType == Native.Invalid
                {
                    discard returnTypeOf(body, item.index, site.node)
                    return Operand.error()
                }
            }
        }

        symbol = item.next
    }

    if candidates.count == 0 and (site.explicit != null or site.lender != 0)
    {
        return body.unsupported(site.calleeNode, "generic arguments for a function without generic parameters")
    }

    if not markCode(body, site, candidates.toSlice())
    {
        return Operand.error()
    }

    for index in candidates where not site.hasReceiver or takesReceiver(program, index, site)
    {
        if matchArguments(body, site, index, ref order)
        {
            fitting.add(index)
        }
    }

    // A leading dot writes no value: it can name a function of the type that takes no receiver.
    if site.hasReceiver and
       fitting.count == 0 and
       body.tree().kindOf(site.calleeNode) == .AutoMemberAccessExpr
    {
        let receiver = site.arguments[0]
        var takes    = false
        var members: Array!{u32}
        for index in candidates
        {
            if takesReceiver(program, index, site)
            {
                takes = true
            }
            else
            {
                members.add(index)
            }
        }

        if not members.isEmpty()
        {
            site.arguments.removeAtOrdered(0)
            site.hasReceiver = false
            for index in members
            {
                if matchArguments(body, site, index, ref order)
                {
                    fitting.add(index)
                }
            }

            if takes and fitting.count == 0
            {
                site.arguments.insertAt(0, receiver)
                site.hasReceiver = true
            }
        }
    }

    for ref argument, i in site.arguments
    {
        assignFilled(body, argument, i, candidates.toSlice())
    }

    let hasGenerics = narrowFitting(body, site, ref fitting, second != 0)
    if hasGenerics and evaluateArguments(body, site) == false
    {
        return Operand.error()
    }

    let isNamed = body.tree().kindOf(site.calleeNode) == .Identifier
    let isPart  = site.hasReceiver and fitting.count == 0
    var next    = second == 0 and (isNamed or isPart) ? findNextFunctions(body, program.symbols[first].name, first) : second
    if next != 0 and evaluateArguments(body, site) and not hasAccepted(body, site, fitting.toSlice())
    {
        // Those of the scopes that lend their names, then of those around, come after. The first ones are named
        // in the error when none can take the call.
        while next != second and next != 0 and not canTake(body, site, next)
        {
            next = findNextFunctions(body, program.symbols[first].name, next)
        }

        if next != 0
        {
            return callFurther(body, site, first, second, next)
        }
    }

    if next != 0 and fitting.count != 0 and suitsBetter(body, site, next, fitting.toSlice())
    {
        return callFurther(body, site, first, second, next)
    }

    // A value written before the dot is never dropped.
    if site.hasReceiver and
       fitting.count == 0 and
       not hasReceiverParam(body, candidates.toSlice(), site)
    {
        return body.reject(.SemaErrNoReceiver, site.calleeNode, {"sym", program.names.get(program.symbols[first].name)})
    }

    // One function that has the right parameters is the one, unless its name is known to have others.
    let name     = program.symbols[first].name
    let isSingle = not isNear and candidates.count == 1 and fitting.count == 1 and not isSharedName(program, name)
    if second == 0 and
       isNamed and
       not isSingle and
       evaluateArguments(body, site) and
       not hasAccepted(body, site, fitting.toSlice())
    {
        let last = findRuntimeFunctions(body, name, first)
        if last != 0 and canTake(body, site, last)
        {
            return callFunctions(body, last, 0, site)
        }
    }

    if not isNear and candidates.count == 1
    {
        return callFunction(body, fitting.count == 1 ? fitting[0] : candidates[0], site)
    }

    if fitting.count == 1
    {
        if isNear and not takesAsGiven(body, site, fitting[0])
        {
            return callFunctions(body, first, second, site, true)
        }

        return takesArguments(body, site, fitting[0])
               ? callFunction(body, fitting[0], site)
               : rejectOverloads(body, site, program.names.get(program.symbols[first].name), site.calleeNode, candidates.toSlice())
    }

    if fitting.count == 0
    {
        for ref argument in site.arguments where argument.node != 0
        {
            discard evaluateQuietly(body, argument.node)
        }

        return rejectOverloads(body, site, program.names.get(program.symbols[first].name), site.calleeNode, candidates.toSlice())
    }

    // The arguments that have a type of their own choose the function.
    if not evaluateArguments(body, site)
    {
        return Operand.error()
    }

    for ref argument in site.arguments where not argument.isEvaluated and argument.node != 0
    {
        let node = insideParens(body.tree(), argument.node)
        if body.tree().kindOf(node) == .ArrayLiteral
        {
            // The first element names the type, unless a parameter does, and none is chosen yet.
            let children = body.tree().childList(node, Slot.ArrayLiteral.Children)
            if children.count != 0 and body.tree().kindOf(children[0]) == .AutoMemberAccessExpr
            {
                return body.reject(.SemaErrCannotComputeAutoScope, children[0])
            }

            argument.element   = elementOfLiteral(body, node, ref argument.least)
            argument.isLiteral = argument.element.isValue()
        }
    }

    var accepted = program.takeList()
    defer program.giveList(#move accepted)
    for index in fitting where acceptsArguments(body, site, index)
    {
        accepted.add(index)
    }

    // The one that no other fits better. Two that nothing tells apart can both be worse than a third one.
    var best      = accepted.count != 0 ? accepted[0] : NoValue
    var choices: Array!{SymbolId}     // The functions that no other one beats
    var unbeaten  = 0_u32
    var strongest = NoValue
    var isOwnBest = false
    var isRanked  = accepted.count > 1 and hasRanks(body, site)
    var ranks:   Array!{u64}
    var highest   = 0_u64
    for index in accepted where isRanked
    {
        ranks.add(rankOf(body, site, index, ref order))
        highest  = Math.max(highest, ranks.back())
        isRanked = highest != NoRank
    }

    for index, i in accepted
    {
        // What fits better than one function often does than the next ones.
        var isBeaten = not isRanked and strongest != NoValue and compareFunctions(body, site, strongest, index) > 0
        if isRanked
        {
            // The highest rank is never beaten, but it does not beat all the lower ones.
            for other in ranks where ranks[i] < highest and outranks(other, ranks[i])
            {
                isBeaten = true
                break
            }
        }
        else if not isBeaten
        {
            for other, j in accepted where i != j
            {
                if compareFunctions(body, site, other, index) > 0
                {
                    isBeaten  = true
                    strongest = other
                    break
                }
            }
        }

        if not isBeaten
        {
            // What the source keeps for itself comes before what the others declare.
            let symbol = ref program.symbols[program.function(index).symbol]
            let isOwn  = symbol.isPrivate and symbol.unit == body.unit
            if isOwn and not isOwnBest
            {
                isOwnBest = true
                unbeaten  = 0
                choices.clear()
            }

            if isOwn == isOwnBest
            {
                best     = index
                unbeaten += 1
                choices.add(program.function(index).symbol)
            }
        }
    }

    if best == NoValue
    {
        return rejectOverloads(body, site, program.names.get(program.symbols[first].name), site.calleeNode, candidates.toSlice())
    }

    if isNear and (unbeaten != 1 or copiesUnique(body, site, best) or not takesAsGiven(body, site, best))
    {
        // Every function has a part in what is said then.
        return callFunctions(body, first, second, site, true)
    }

    if unbeaten != 1
    {
        // The function that the source keeps for itself comes before one of the module that takes the same.
        best = ownedBy(program, body.unit, accepted.toSlice())
    }

    if best == NoValue
    {
        return rejectAmbiguous(body, site.calleeNode, program.symbols[first].name, choices.toSlice())
    }

    if copiesUnique(body, site, best)
    {
        // The form that copies does not exist for this type.
        return rejectOverloads(body, site, program.names.get(program.symbols[first].name), site.calleeNode, candidates.toSlice())
    }

    return callFunction(body, best, site)
}

// Returns whether no function can take an argument after the first one more directly than `function` does.
// [[chooseNearest]] keeps of a large set the functions that suit the first argument, which leaves out none that
// takes this one better.
private func takesAsGiven(body: *Body, site: *CallSite, function: u32)->bool
{
    let start = site.hasReceiver ? 2_u64 : 1_u64
    if site.arguments.count <= start
    {
        return true
    }

    if not evaluateArguments(body, site)
    {
        return true
    }

    var order = body.program.takeList()
    defer body.program.giveList(#move order)
    discard matchArguments(body, site, function, ref order)
    for i in start until site.arguments.count
    {
        // Nothing is written with the type of a literal, so one that goes where it is taken fits at its best.
        let given = body.kindOf(site.arguments[i].value.type)
        let best  = site.arguments[i].isEvaluated and TypeTable.isLiteral(given) ? AskedFit : ExactFit
        if fitOf(body, ref site.arguments[i], paramFor(body, function, ref order, i)) < best
        {
            return false
        }
    }

    return true
}

// Returns the only one of the functions that is private to a source, or `NoValue`.
private func ownedBy(program: *const Program, unit: u32, functions: [..] const u32)->u32
{
    var result = NoValue
    for index in functions
    {
        let info   = ref program.functions[index]
        let symbol = ref program.symbols[info.symbol]
        if not symbol.isPrivate or symbol.unit != unit
        {
            continue
        }

        if result != NoValue
        {
            return NoValue
        }

        result = index
    }

    return result
}

// Finds the arguments that a function receives as code, which are not evaluated.
func markCode(body: *Body, site: *CallSite, functions: [..] const u32)->bool
{
    let program  = body.program
    var hasTaken = false
    for index in functions
    {
        let params  = program.paramsOf(index)
        let unit    = program.function(index).unit
        var hasCode = false
        for ref param in params
        {
            hasCode = hasCode or isCodeParam(program, unit, param)
        }

        if not hasCode
        {
            continue
        }

        hasTaken = hasTaken or isCodeParam(program, unit, ref params[params.count - 1])
        var order: Array!{u32}
        discard matchArguments(body, site, index, ref order)
        for ref param, i in params where order[i] != NoValue and isCodeParam(program, unit, param)
        {
            site.arguments[order[i]].isCode = true
        }
    }

    for ref argument in site.arguments where argument.isTrailing and not hasTaken
    {
        body.report(.SemaErrBlockAfterCallNotCode, argument.node)
        markNames(body, argument.node)
        return false
    }

    return true
}

// Replaces the generic functions by the instance that the call asks for, and removes those that
// refuse it. Returns whether one of them is generic or has constraints.
//
// A function that is alone is left as it is, unless `hasOthers` tells that another scope lends some:
// calling it tells what is wrong.
private func narrowFitting(body: *Body, site: *CallSite, fitting: *Array!{u32}, hasOthers: bool)->bool
{
    let program = body.program
    var isOpen  = false
    for index in deref fitting
    {
        isOpen = isOpen or program.function(index).generic != 0 or program.function(index).hasConstraints
    }

    if not isOpen or fitting.count < 2 and not hasOthers or not evaluateArguments(body, site)
    {
        return isOpen
    }

    var kept: Array!{u32}
    for index in deref fitting
    {
        let tried    = beginAttempt(program)
        let instance = specializeFor(body, index, site)
        endAttempt(program, tried)
        if instance != NoValue
        {
            kept.add(instance)
        }
        else
        {
            site.rejected.add({index, program.lastHushed})
        }
    }

    deref fitting = kept
    return true
}

// Returns the function that a call reaches in `function`, which is another one when it is generic.
//
// Returns `NoValue` after an error. One that takes another number of arguments is returned as it is.
func specializeFor(body: *Body, function: u32, site: *CallSite)->u32
{
    let program = body.program
    let info    = deref program.function(function)
    var request = GenericRequest{node: site.node, hasMe: site.hasReceiver}
    if info.generic == 0 and not info.hasConstraints
    {
        return function
    }

    var order = program.takeList()
    defer program.giveList(#move order)
    if not matchArguments(body, site, function, ref order)
    {
        return function
    }

    if not evaluateArguments(body, site)
    {
        return NoValue
    }

    for ref argument in site.arguments
    {
        request.values.add(argument.value.isValue() ? argument.value : Operand.nothing())
        request.nodes.add(argument.node)
    }

    request.explicit = site.explicit
    request.lender   = site.lender
    request.given    = site.given
    request.order    = #move order
    return specialize(body, function, ref request)
}

// Evaluates the arguments that have a type of their own, and returns whether they are all right.
func evaluateArguments(body: *Body, site: *CallSite)->bool
{
    var isRight   = true
    var isWaiting = false
    var facts     = saveFacts(body)
    for ref argument in site.arguments where argument.node != 0
    {
        if argument.isEvaluated
        {
            isRight   = isRight and not argument.value.isError()
            isWaiting = isWaiting or argument.isLookedAt
            continue
        }

        if argument.isCode or isCodeNode(body.tree(), argument.node)
        {
            continue
        }

        if namesKnown(body, site, argument.node)
        {
            continue
        }

        switch body.tree().kindOf(insideParens(body.tree(), argument.node))
        {
        case .AutoMemberAccessExpr where not isAroundMember(body, argument.node):
            break

        case .StructLiteral, .ArrayLiteral:

            // It is written once its type is chosen, and what follows it must wait.
            if not body.isConstant and not argument.isTried and runsCode(body, argument.node)
            {
                isWaiting        = true
                argument.isTried = true
                discard lookQuietly(body, argument.node, true)
            }

            isWaiting = isWaiting or argument.isTried

        case .ClosureExpr:
            let captures = body.tree().childList(insideParens(body.tree(), argument.node), Slot.ClosureExpr.Captures)
            isWaiting = isWaiting or not body.isConstant and captures.count != 0

        case .FunctionExpr:
            break

        case .BinaryExpr where joinsMembers(body, argument.node):
            break

        case .StructInitializerList where isCase(body.tree(), insideParens(body.tree(), argument.node)):
            break

        case .ConditionalExpr where choosesMembers(body, argument.node):
            isWaiting = isWaiting or not body.isConstant and runsCode(body, argument.node)

        case .SuffixLiteral, .UnaryExpr where ownSuffixOf(body, argument.node) != 0:
            break

        case .ConditionalExpr where isLooseChoice(body, insideParens(body.tree(), argument.node)):

            // What it is given to decides the type of the literals.
            argument.value = evaluateItemQuietly(body, argument.node)
            isRight        = isRight and not argument.value.isError()
            isWaiting      = isWaiting or not body.isConstant and runsCode(body, argument.node)

        case where isWaiting and not body.isConstant and changes(body, argument.node):
            argument.value       = lookAtArgument(body, argument.node)
            argument.isEvaluated = true
            argument.isLookedAt  = true
            isRight              = isRight and not argument.value.isError()

        default:
            argument.value       = body.detach(evaluateGivenItem(body, argument.node))
            argument.isEvaluated = true
            isRight              = isRight and not argument.value.isError()
            if argument.value.kind == .Place and
               body.kindOf(argument.value.type) == .Struct and
               guardsBorrows(body)
            {
                // The call holds it while the next ones are computed.
                isWaiting = true
            }

            if not isWaiting
            {
                facts = saveFacts(body)
            }
        }
    }

    if isWaiting
    {
        // What the ones that wait prove is only known once they are written.
        restoreFacts(body, ref facts)
    }

    return isRight
}

// Returns the value of an argument whose code is written later, after the one of an argument before it.
private func lookAtArgument(body: *Body, node: NodeId)->Operand
{
    let mark       = body.builder.mark()
    let ends       = body.defers.count
    let wasLooking = body.isLooking
    body.isLooking = true
    let value = evaluateGivenItem(body, node)
    body.isLooking = wasLooking
    body.builder.rewind(mark)
    body.defers.resize(ends)
    return value
}

// Returns the value of an argument when its turn comes.
private func takeArgument(body: *Body, argument: *CallArgument, type: TypeId)->Operand
{
    if argument.isEvaluated and not argument.isLookedAt
    {
        return argument.value
    }

    let result = argument.isLookedAt ? evaluateGivenItem(body, argument.node) : evaluateArgument(body, argument.node, type)
    if argument.isLookedAt
    {
        argument.value      = result
        argument.isLookedAt = false
    }

    return result
}

// Returns whether the value of an expression can depend on when it is computed.
private func changes(body: *Body, node: NodeId)->bool
{
    switch body.tree().kindOf(insideParens(body.tree(), node))
    {
    case .IntegerLiteral, .HexaLiteral, .BinaryLiteral, .FloatLiteral, .SuffixLiteral,
         .CharacterLiteral, .StringLiteral, .BoolLiteral, .NullLiteral:
        return false

    default: return true
    }
}

// Returns whether computing an expression can change something, or prove something.
private func runsCode(body: *Body, node: NodeId)->bool
{
    let tree = body.tree()
    if node == 0
    {
        return false
    }

    switch tree.kindOf(node)
    {
    case .IntegerLiteral, .HexaLiteral, .BinaryLiteral, .FloatLiteral,
         .SuffixLiteral, .CharacterLiteral, .StringLiteral, .BoolLiteral,
         .NullLiteral, .Identifier, .AutoMemberAccessExpr, .FunctionExpr:
        return false

    case .ParenExpr, .MemberAccessExpr, .ArrayLiteral, .StructLiteral, .NamedArgument,
         .ConditionalExpr, .BinaryExpr, .RelationalExpr, .LogicalExpr, .CastExpr:
        var children: Array!{NodeId}
        tree.children(node, ref children)
        for child in children where runsCode(body, child)
        {
            return true
        }

        return false

    case .UnaryExpr: return body.operatorOf(node) != .SymMinus or runsCode(body, tree.slot(node, 0))
    default:         return true
    }
}

// Returns whether an argument is a `.Name`, or some that are joined, of the enum of an argument before it.
//
// The parameter gives it its type, whatever has that name around the call.
private func namesKnown(body: *Body, site: *CallSite, node: NodeId)->bool
{
    let tree = body.tree()
    var item = insideParens(tree, node)
    while tree.kindOf(item) == .BinaryExpr
    {
        if not namesKnown(body, site, tree.child(item, Slot.BinaryExpr.Right))
        {
            return false
        }

        item = insideParens(tree, tree.child(item, Slot.BinaryExpr.Left))
    }

    if tree.kindOf(item) != .AutoMemberAccessExpr
    {
        return false
    }

    let types = ref body.program.types
    let name  = body.nameOf(tree.child(item, Slot.AutoMemberAccessExpr.Name))
    for ref argument in site.arguments where argument.isEvaluated and argument.value.isValue()
    {
        let isLink = types.kindOf(argument.value.type) == .Pointer
        let type   = types.plainOf(isLink ? types.get(argument.value.type).element : argument.value.type)
        if types.kindOf(type) == .Enum and enumValue(body.program, type, name).kind != .Nothing
        {
            return true
        }
    }

    return false
}

// Returns whether an expression chooses between names whose enum is not told.
private func choosesMembers(body: *Body, node: NodeId)->bool
{
    let tree = body.tree()
    let item = insideParens(tree, node)
    if tree.kindOf(item) != .ConditionalExpr
    {
        return joinsMembers(body, item)
    }

    return choosesMembers(body, tree.child(item, Slot.ConditionalExpr.Then)) and
           choosesMembers(body, tree.child(item, Slot.ConditionalExpr.Else))
}

// Returns whether an expression only joins the values of an enum that is not named, as `.Read | .Write`.
private func joinsMembers(body: *Body, node: NodeId)->bool
{
    let tree = body.tree()
    var item = insideParens(tree, node)
    while tree.kindOf(item) == .BinaryExpr
    {
        // The left side of a chain is the deep one.
        if not joinsMembers(body, tree.child(item, Slot.BinaryExpr.Right))
        {
            return false
        }

        item = insideParens(tree, tree.child(item, Slot.BinaryExpr.Left))
    }

    return tree.kindOf(item) == .AutoMemberAccessExpr and not isAroundMember(body, item)
}

// Returns whether one of the functions that start at `first` can take a call.
private func canTake(body: *Body, site: *CallSite, first: SymbolId)->bool
{
    let program = body.program
    var order   = program.takeList()
    var fitting = program.takeList()
    defer
    {
        program.giveList(#move order)
        program.giveList(#move fitting)
    }

    var symbol = first
    while symbol != 0
    {
        let item = deref ref program.symbols[symbol]
        if item.kind == .Function and isReachable(program, body.unit, symbol)
        {
            resolveSignature(program, item.index)
            if matchArguments(body, site, item.index, ref order)
            {
                // A short name only means something once the arguments decided the types of a generic function.
                let isOpen   = program.function(item.index).generic != 0
                let tried    = beginAttempt(program)
                let instance = isOpen ? specializeFor(body, item.index, site) : item.index
                endAttempt(program, tried)
                if instance != NoValue
                {
                    fitting.add(instance)
                }
            }
        }

        symbol = item.next
    }

    return hasAccepted(body, site, fitting.toSlice())
}

// Returns whether one of the functions that start at `first` takes the arguments more directly than all of `known`.
private func suitsBetter(body: *Body, site: *CallSite, first: SymbolId, known: [..] const u32)->bool
{
    let program = body.program
    var symbol  = first
    while symbol != 0
    {
        let item = deref ref program.symbols[symbol]
        symbol = item.next
        if item.kind != .Function or
           program.function(item.index).generic != 0 or
           program.function(item.index).hasConstraints or
           not canTakeOne(body, site, item.index)
        {
            continue
        }

        var isBest = true
        for other in known where isBest and acceptsArguments(body, site, other)
        {
            var leftOrder, rightOrder: Array!{u32}
            discard matchArguments(body, site, item.index, ref leftOrder)
            discard matchArguments(body, site, other, ref rightOrder)
            isBest = compareArguments(body, site, item.index, other, ref leftOrder, ref rightOrder) > 0
        }

        if isBest
        {
            return true
        }
    }

    return false
}

private func canTakeOne(body: *Body, site: *CallSite, function: u32)->bool
{
    var order: Array!{u32}
    resolveSignature(body.program, function)
    return matchArguments(body, site, function, ref order) and
           evaluateArguments(body, site) and
           acceptsArguments(body, site, function)
}

// Returns whether one of the functions accepts the arguments, which are only looked at.
private func hasAccepted(body: *Body, site: *CallSite, functions: [..] const u32)->bool
{
    for index in functions
    {
        if acceptsArguments(body, site, index)
        {
            return true
        }
    }

    return false
}

// Returns whether a function can be called on a value, which is its first argument.
private func takesReceiver(program: *Program, function: u32, site: *const CallSite)->bool
{
    let known = program.function(function)
    if known.paramCount != 0 and site.hasReceiver
    {
        // One without `me` also accepts a value of its own type first.
        let type   = program.types.get(program.params[known.firstParam].type)
        let given  = site.arguments[0].value.type
        let isSame = program.params[known.firstParam].type == given or
                     type.kind == .Pointer and
                     type.element == given
        if isSame
        {
            return true
        }
    }

    return known.receiver == Native.Invalid or known.paramCount != 0 and program.params[known.firstParam].isMe
}

// Returns whether one of the functions has a parameter for the value before the dot.
//
// When the arguments do not fit, a function whose first parameter cannot take the value is reported for the
// receiver it lacks, not for a count of arguments that includes it.
private func hasReceiverParam(body: *Body, candidates: [..] const u32, site: *const CallSite)->bool
{
    let program = body.program
    let isAuto  = body.tree().kindOf(site.calleeNode) == .AutoMemberAccessExpr
    for index in candidates where takesReceiver(program, index, site)
    {
        let known = program.function(index)
        if known.paramCount == 0
        {
            continue
        }

        let param = deref ref program.params[known.firstParam]

        // With room for the value, a written one is reported on the type of that parameter.
        let hasRoom = not isAuto and known.paramCount >= site.arguments.count
        if hasRoom or param.isMe or known.generic != 0
        {
            return true
        }

        let given  = site.arguments[0].value
        let record = body.typeOf(param.type)
        if record.kind == .Pointer and record.element == given.type or acceptsReceiver(body, given, param.type, false)
        {
            return true
        }
    }

    return false
}

func acceptsArguments(body: *Body, site: *const CallSite, function: u32)->bool
{
    let owner = signalOwner(body, site, function)
    var order = body.program.takeList()
    defer body.program.giveList(#move order)
    discard matchArguments(body, site, function, ref order)
    let params = body.program.paramsOf(function)
    for i in params.count
    {
        if order[i] == NoValue or isForwarded(site, order[i], params[i])
        {
            continue
        }

        let last = params[i].isVariadic ? cast(u32, site.arguments.count - 1) : order[i]
        for j in order[i] to last
        {
            let base = params[i].isVariadic ? body.typeOf(params[i].type).element : params[i].type
            let type = signalType(body, base, owner, site.arguments[j].value)
            if params[i].isMove and lendsAddress(body, site.arguments[j].value, type)
            {
                return false
            }

            if owner != Native.Invalid and
               not site.arguments[j].isEvaluated and
               isLambda(body, site.arguments[j].node) and
               fitsSignal(body, site.arguments[j].node, base, owner)
            {
                continue
            }

            if not acceptsArgument(body, site, function, j, type, params[i].isVariadic and body.typeOf(params[i].type).flags & .Open != .Zero)
            {
                return false
            }
        }
    }

    return true
}

// Returns whether the arguments that a function received are the ones that another one takes, unchanged.
func isForwarded(site: *const CallSite, first: u32, param: Parameter)->bool
{
    return param.isVariadic and
           first != NoValue and
           first + 1 == site.arguments.count and
           site.arguments[first].isEvaluated and
           site.arguments[first].value.type == param.type
}

private func rejectLent(body: *Body, value: Operand, type: TypeId, node: NodeId, context: CastContext)->Operand
{
    let program = body.program
    let goal    = Format.toString("#move %", program.typeName(type))
    let given   = Format.toString(isTakenFromLet(value) ? "#move const %" : "%", program.typeName(value.type))
    let index   = Format.toString("%", context.index)
    return body.reject(.SemaErrCannotCast,
                       node,
                       {"type", given},
                       {"requested-type", goal},
                       {"index", index},
                       {"sym", program.names.get(context.callee)},
                       {"param", program.names.get(context.name)})
}

// Returns whether a value is the address of what a parameter takes: nothing tells there that it is handed over.
private func lendsAddress(body: *Body, value: Operand, type: TypeId)->bool
{
    return value.isValue() and
           TypeTable.isAddress(body.kindOf(value.type)) and
           not TypeTable.isAddress(body.kindOf(type)) and
           body.isAggregate(type)
}

private func acceptsArgument(body: *Body, site: *const CallSite, function, index: u32, type: TypeId, isOpen: bool)->bool
{
    let argument = ref site.arguments[index]
    if argument.value.kind == .Code
    {
        return body.kindOf(type) == .Code
    }

    if body.kindOf(type) == .Code or isCodeNode(body.tree(), argument.node)
    {
        return body.kindOf(type) == .Code and not argument.isEvaluated
    }

    if argument.isCode and not argument.isEvaluated
    {
        return true
    }

    if not argument.isEvaluated
    {
        if body.kindOf(type) == .Slice and
           not (body.typeOf(type).flags & .Const) and
           body.tree().kindOf(insideParens(body.tree(), argument.node)) == .ArrayLiteral
        {
            // Nothing can write in the literal.
            return false
        }

        if argument.isLiteral and (body.kindOf(type) == .Slice or body.kindOf(type) == .Array)
        {
            let element = body.typeOf(type).element
            return accepts(body.program, argument.element, element, {role: .Argument}) and
                   (not argument.least.isValue() or accepts(body.program, argument.least, element, {role: .Argument}))
        }

        // The shape of a literal rules out most types.
        return isLambda(body, argument.node)
               ? fitsLambda(body, argument.node, type)
               : switchContextual(body, insideParens(body.tree(), argument.node), type)
    }

    if index == 0 and site.hasReceiver
    {
        return acceptsReceiver(body, argument.value, type, isOperator(body.program, function))
    }

    return accepts(body.program, argument.value, type, {role: .Argument, isOpen: isOpen})
}

// Returns whether `.Name` names something in an enum or in a struct.
private func hasShortName(body: *Body, node: NodeId, type: TypeId)->bool
{
    let program = body.program
    let name    = body.nameOf(body.tree().child(node, Slot.AutoMemberAccessExpr.Name))
    completeType(program, type)
    if body.kindOf(type) == .Enum and enumValue(program, type, name).kind != .Nothing
    {
        return true
    }

    let symbol = body.kindOf(type) == .Enum ? program.types.enumOf(type).symbol : program.types.structOf(type).symbol
    return symbol != 0 and (findVisible(program, body.unit, symbol, name) != 0 or findLent(program, body.unit, symbol, name).symbol != 0)
}

private func switchContextual(body: *Body, node: NodeId, type: TypeId)->bool
{
    let kind = body.kindOf(type)
    if kind == .Struct and isTagged(body.program, type)
    {
        return fitsCase(body, node, type)
    }

    switch body.tree().kindOf(node)
    {
    case .AutoMemberAccessExpr: return (kind == .Enum or kind == .Struct) and hasShortName(body, node, type)
    case .BinaryExpr:           return kind == .Enum
    case .ConditionalExpr:      return fitsChoice(body, node, type)
    case .StructLiteral:        return fitsStruct(body, node, type)
    case .ArrayLiteral:         return (kind == .Array or kind == .Slice) and fitsElement(body, node, body.typeOf(type).element)
    default: return kind == .Function
    }
}

// Returns whether the first element of an array literal can be given to a type.
private func fitsElement(body: *Body, node: NodeId, type: TypeId)->bool
{
    let tree     = body.tree()
    let children = tree.childList(node, Slot.ArrayLiteral.Children)
    if children.count == 0 or type == Native.Invalid
    {
        return true
    }

    switch tree.kindOf(insideParens(tree, children[0]))
    {
    case .IntegerLiteral, .StringLiteral, .FloatLiteral, .BoolLiteral, .CharacterLiteral: return accepts(body.program, evaluateItemQuietly(body, children[0]), type, {role: .Argument})
    default: return true
    }
}

// Returns whether both arms of `?:` can be given to a type.
private func fitsChoice(body: *Body, node: NodeId, type: TypeId)->bool
{
    let tree = body.tree()
    for slot in [Slot.ConditionalExpr.Then, Slot.ConditionalExpr.Else]
    {
        let arm    = insideParens(tree, tree.child(node, slot))
        let isKept = tree.kindOf(arm) == .ConditionalExpr or joinsMembers(body, arm)
        let isTold = isKept
                     ? switchContextual(body, arm, type)
                     : accepts(body.program, evaluateItemQuietly(body, arm), type, {role: .Argument})
        if not isTold
        {
            return false
        }
    }

    return true
}

// Tells which of two functions fits a call better: above zero for `left`, below for `right`.
//
// A function that takes each argument at least as directly as the other one, and one more directly, is
// better. When each takes an argument more directly than the other, neither is. When nothing in the
// arguments tells them apart, the parameters that keep their default value decide, then being generic, and
// the receiver last.
func compareFunctions(body: *Body, site: *const CallSite, left, right: u32)->s32
{
    let program    = body.program
    var leftOrder  = program.takeList()
    var rightOrder = program.takeList()
    defer
    {
        program.giveList(#move leftOrder)
        program.giveList(#move rightOrder)
    }

    discard matchArguments(body, site, left, ref leftOrder)
    discard matchArguments(body, site, right, ref rightOrder)
    var isSplit  = false
    let isBetter = compareArguments(body, site, left, right, ref leftOrder, ref rightOrder, ref isSplit)
    if isBetter != 0 or isSplit
    {
        return isBetter
    }

    let leftDefaults  = usesDefaults(program, left, ref leftOrder)
    let rightDefaults = usesDefaults(program, right, ref rightOrder)
    if leftDefaults != rightDefaults
    {
        return rightDefaults ? 1 : -1
    }

    let isLeftPlain  = program.function(left).bindings == 0
    let isRightPlain = program.function(right).bindings == 0
    if isLeftPlain != isRightPlain
    {
        return isLeftPlain ? 1 : -1
    }

    // A method is preferred on a value, and a function without `me` on a type.
    let isLeftMethod  = program.function(left).isMethod
    let isRightMethod = program.function(right).isMethod
    if isLeftMethod != isRightMethod
    {
        return isLeftMethod == site.hasReceiver ? 1 : -1
    }

    if not site.hasReceiver
    {
        return 0
    }

    let first  = fitOf(body, ref site.arguments[0], paramFor(body, left, ref leftOrder, 0))
    let second = fitOf(body, ref site.arguments[0], paramFor(body, right, ref rightOrder, 0))
    return first == second ? 0 : first > second ? 1 : -1
}

// Returns whether each of two functions takes an argument of the call more directly than the other one.
func splitsArguments(body: *Body, site: *const CallSite, left, right: u32)->bool
{
    let program    = body.program
    var leftOrder  = program.takeList()
    var rightOrder = program.takeList()
    defer
    {
        program.giveList(#move leftOrder)
        program.giveList(#move rightOrder)
    }

    discard matchArguments(body, site, left, ref leftOrder)
    discard matchArguments(body, site, right, ref rightOrder)
    var isSplit = false
    discard compareArguments(body, site, left, right, ref leftOrder, ref rightOrder, ref isSplit)
    return isSplit
}

// Tells which of two functions takes the arguments of a call more directly, as [[compareFunctions]] does.
// Sets `isSplit`, and returns zero, when each takes one of them more directly than the other.
private func compareArguments(body: *Body, site: *const CallSite, left, right: u32, leftOrder, rightOrder: *const Array!{u32}, isSplit: maybe *bool = null)->s32
{
    let program = body.program
    let start   = site.hasReceiver ? 1_u64 : 0_u64

    // The two forms of a `#fwd` declaration are one function: a call that mixes values to copy and to move
    // takes the form that the first parameter to differ asks for.
    if areForwardForms(program, left, right)
    {
        for param, i in program.paramsOf(left) where leftOrder[i] != NoValue and leftOrder[i] >= start
        {
            let argument = ref site.arguments[leftOrder[i]]
            let way      = compareArgument(body, argument, left, right, param, program.paramsOf(right)[i])
            if way != 0
            {
                return way
            }
        }

        return 0
    }

    var result = 0_s32
    for i in start until site.arguments.count
    {
        let way = compareArgument(body, ref site.arguments[i], left, right, paramFor(body, left, leftOrder, i), paramFor(body, right, rightOrder, i))
        if way == 0
        {
            continue
        }

        if result != 0 and result != way
        {
            if isSplit != null
            {
                deref isSplit = true
            }

            return 0
        }

        result = way
    }

    return result
}

// Returns whether two functions are the two forms of one declaration with a `#fwd` parameter.
private func areForwardForms(program: *const Program, left, right: u32)->bool
{
    let first  = ref program.symbols[program.functions[left].symbol]
    let second = ref program.symbols[program.functions[right].symbol]
    return first.unit == second.unit and first.token == second.token and hasForward(program, left)
}

// Tells which of two parameters takes an argument more directly, as [[compareArguments]] does.
private func compareArgument(body: *Body, argument: *const CallArgument, left, right: u32, leftParam, rightParam: Parameter)->s32
{
    let program = body.program
    let first   = fitOf(body, argument, leftParam)
    let second  = fitOf(body, argument, rightParam)
    if first != second
    {
        return first > second ? 1 : -1
    }

    // A function becomes a closure for both, and only one of them fails as it does.
    let leftType  = deref body.typeOf(closureGoal(program, leftParam.type))
    let rightType = deref body.typeOf(closureGoal(program, rightParam.type))
    if leftType.kind == .Closure and
       rightType.kind == .Closure and
       (leftType.flags ^ rightType.flags) & .Fail != .Zero
    {
        let canFail = argument.isEvaluated ? cast(bool, body.typeOf(argument.value.type).flags & .Fail) : isFallibleLambda(body, argument.node)
        return canFail == cast(bool, leftType.flags & .Fail) ? 1 : -1
    }

    // A generic function takes a literal with the type it has when nothing asks for another. The types
    // of floating point numbers are not told apart. For a character, it wins over a plain `rune` too.
    let given = body.kindOf(argument.value.type)
    if TypeTable.isLiteral(given) and
       given != .FloatLiteral and
       (given == .CharacterLiteral or leftParam.type != rightParam.type)
    {
        let usual   = settle(body, argument.value, argument.node).type
        let isLeft  = program.function(left).bindings != 0 and leftParam.type == usual
        let isRight = program.function(right).bindings != 0 and rightParam.type == usual
        if isLeft != isRight
        {
            return isLeft ? 1 : -1
        }
    }

    return 0
}

// Returns whether [[rankOf]] tells all that [[compareFunctions]] looks at: a literal is compared by pairs.
private func hasRanks(body: *Body, site: *const CallSite)->bool
{
    const MaxArguments = 18_u64
    if site.arguments.count > MaxArguments
    {
        return false
    }

    for ref argument in site.arguments
    {
        let given = body.kindOf(argument.value.type)
        if TypeTable.isLiteral(given) and given != .FloatLiteral
        {
            return false
        }
    }

    return true
}

// Stands for the rank of a function that takes a closure or a `#fwd` parameter, which is compared by pairs too.
private const NoRank = Swag.U64.Max

// The bits of a rank below those of the arguments, which take three bits each.
private const TieBits = 6

// The lowest [[fitOf]] of an argument that has the type of its parameter.
private const ExactFit = 6_u32

// The lowest [[fitOf]] of an argument that is copied or moved as its parameter asks.
private const AskedFit = 4_u32

// Returns whether the function of the rank `first` is better than the one of `second`: no argument fits it
// less, and one fits it more or what comes after the arguments is higher.
private func outranks(first, second: u64)->bool
{
    var left  = first >> TieBits
    var right = second >> TieBits
    if left == right
    {
        return first > second
    }

    while right != 0
    {
        if left & 7 < right & 7
        {
            return false
        }

        left  >>= 3
        right >>= 3
    }

    return true
}

// Returns what [[outranks]] compares of a function, as [[compareFunctions]] says.
private func rankOf(body: *Body, site: *const CallSite, function: u32, order: *Array!{u32})->u64
{
    let program = body.program
    let info    = program.function(function)
    var result  = 0_u64
    if hasForward(program, function)
    {
        return NoRank
    }

    discard matchArguments(body, site, function, order)
    for i in (site.hasReceiver ? 1_u64 : 0_u64) until site.arguments.count
    {
        let param = paramFor(body, function, order, i)
        if body.kindOf(closureGoal(program, param.type)) == .Closure
        {
            return NoRank
        }

        result = result << 3 | fitOf(body, ref site.arguments[i], param)
    }

    result = result << 1 | (usesDefaults(program, function, order) ? 0_u64 : 1_u64)
    result = result << 1 | (info.bindings == 0 ? 1_u64 : 0_u64)
    result = result << 1 | (info.isMethod == site.hasReceiver ? 1_u64 : 0_u64)
    return result << 3 | (site.hasReceiver ? fitOf(body, ref site.arguments[0], paramFor(body, function, order, 0)) : 0_u32)
}

private func usesDefaults(program: *const Program, function: u32, order: *const Array!{u32})->bool
{
    for param, i in program.paramsOf(function) where order[i] == NoValue and not param.isVariadic
    {
        return true
    }

    return false
}

private func paramFor(body: *Body, function: u32, order: *const Array!{u32}, argument: u64)->Parameter
{
    for ref param, i in body.program.paramsOf(function)
    {
        if order[i] == argument
        {
            return deref param
        }
    }

    return {}
}

// Returns how directly an argument fits a parameter: a value that is moved rather goes where it is
// taken, as does one without name when both forms come from `#fwd`.
private func fitOf(body: *Body, argument: *const CallArgument, param: Parameter)->u32
{
    let value   = argument.value
    let isBare  = not argument.isEvaluated or isFresh(value)
    let isTaken = value.flags & .Moved or param.isForward and isBare
    let isAsked = param.isMove == isTaken
    let isSame  = argument.isEvaluated
                  ? isExact(body, value, param.type)
                  : value.isValue()
                  ? value.type == param.type
                  : argument.isLiteral
                  ? isExact(body, argument.element, body.typeOf(param.type).element)
                  : isExactLambda(body, argument.node, param.type)
    let isNear = not isSame and isNearest(body, argument, param.type)

    // Nothing can be written in a literal, so a slice that can be written comes last.
    if not argument.isEvaluated and argument.isLiteral
    {
        let record     = body.typeOf(param.type)
        let isWritable = record.kind == .Slice and not (record.flags & .Const)
        return (isAsked ? 4_u32 : 0) + (isWritable ? 0 : isSame ? 3 : 1)
    }

    return (isAsked ? isSame ? 6_u32 : 4 : isSame ? 2 : 0) + (isNear ? 1 : 0)
}

// Returns whether a parameter is the natural one for an argument that has another type, or none: the elements of an
// array that can be written stay so, those of a literal do not, and a name after a dot is first one of the enum
// around it.
private func isNearest(body: *Body, argument: *const CallArgument, type: TypeId)->bool
{
    let node = argument.node != 0 ? insideParens(body.tree(), argument.node) : 0_u32
    if node != 0 and body.tree().kindOf(node) == .ArrayLiteral
    {
        return body.kindOf(type) == .Slice and cast(bool, body.typeOf(type).flags & .Const)
    }

    if not argument.isEvaluated
    {
        return body.openEnums.contains(type) and body.tree().kindOf(node) == .AutoMemberAccessExpr
    }

    return argument.value.type != 0 and
           body.kindOf(argument.value.type) == .Array and
           body.kindOf(type) == .Slice and
           cast(bool, body.typeOf(type).flags & .Const) != cast(bool, argument.value.flags & .Mutable)
}

func isExact(body: *Body, value: Operand, type: TypeId)->bool
{
    if value.type == type
    {
        return true
    }

    // The address of the receiver is taken without converting it.
    let record = body.typeOf(type)
    if record.kind == .Function
    {
        return body.typeOf(value.type).flags & .Fail == record.flags & .Fail and hasSameSignature(ref body.program.types, value.type, type)
    }

    return record.kind == .Pointer and
           record.element == value.type and
           cast(bool, record.flags & .Const) != cast(bool, value.flags & .Mutable)
}

func countText(count: u64)->String
{
    return Format.toString("% %", count, count == 1 ? "argument" : "arguments")
}

// ------------------------------------------------------------------------------------------------
// Calls

// Returns whether a method accepts the value it is called on.
//
// An operator can also be called on a constant that it could change.
private func acceptsReceiver(body: *Body, value: Operand, type: TypeId, isOperator: bool)->bool
{
    let record = body.typeOf(type)
    if body.kindOf(value.type) == .Interface
    {
        return record.element == Native.Void
    }

    if record.kind == .Pointer and record.element == value.type
    {
        return cast(bool, record.flags & .Const) or
               cast(bool, value.flags & .Mutable) or
               isHeldByLet(value) or
               value.kind == .Place and
               value.flags & .Dotted or
               value.kind == .Data and
               (isOperator or not (value.flags & .Constant))
    }

    return accepts(body.program, value, type, {})
}

// Returns whether an operator of the language calls a function.
private func isOperator(program: *const Program, function: u32)->bool
{
    return isReserved(program.names.get(program.symbols[program.functions[function].symbol].name))
}

// Returns whether a value is a whole `let` variable that has a place of its own.
func isHeldByLet(value: Operand)->bool
{
    return value.kind == .Place and cast(bool, value.flags & .Let)
}

// Converts the value written before the dot to the first parameter of a function, taking its address
// if needed.
func convertReceiver(body: *Body, value: Operand, type: TypeId, node: NodeId, function: u32)->Operand
{
    let program = body.program
    let record  = deref body.typeOf(type)
    if body.kindOf(value.type) == .Interface and record.element == Native.Void
    {
        return Operand.value(type, body.pair(value).first)
    }

    let callee = program.symbols[program.function(function).symbol].name
    if record.kind != .Pointer or record.element != value.type
    {
        return convert(body, value, type, node, {role: .Argument, name: ReceiverName, callee: callee, index: 1})
    }

    if program.types.kindOf(value.type) == .Struct and isBroken(program, value.type)
    {
        // Nothing is known about what its methods do.
        return Operand.error()
    }

    // What a method does to a temporary value would be lost, unless the value has an end of its own.
    let isLost = value.flags & .Temporary and value.kind != .Data

    // A function that is no method names what it writes.
    let isKept = isLost and (lifetimeOf(program, value.type) != .Zero or not program.function(function).isMethod)

    // A `let` takes any method, and so does a part of the receiver around the call when a dot comes
    // first, as in `.part.act()`, and the result of a call. One that is proven to change the value is refused.
    //
    // The address of an element does not outlive a value that goes away.
    //
    // What the code given to a macro does cannot be read in the macro: it works on a copy of a known value.
    let isMacro    = program.function(function).attributes.flags & .Macro != .Zero
    let isExpanded = value.kind == .Data and isMacro and not (record.flags & .Const)
    let isPlace    = program.names.get(callee) == "opIndexPtr"
    let isKnown    = isLost and not isPlace or cast(bool, value.flags & (OperandFlags.Let | .Dotted)) or value.kind == .Data and (isOperator(program, function) or not (value.flags & .Constant))
    let isHeld     = isKnown and not writesReceiver(program, function)
    if not (record.flags & .Const) and
       not (value.flags & .Mutable) and
       not isKept and
       not isHeld and
       not isExpanded
    {
        let source = program.typeName(isLost or value.flags & .Constant ? value.type : program.types.pointerTo(value.type, .Const))
        let name   = program.names.get(callee)
        let held   = readOnlyCapture(body, value, node)
        if held != 0
        {
            let local   = body.locals[held - 1]
            let capture = program.names.get(local.name)
            body.report(.SemaErrCaptureReceiver, node, {"receiver-fn", name}, {"sym", capture})
            program.reportToken(local.source, .SemaNoteCaptureDeclaredHere, local.token, {"sym", capture})
            return Operand.error()
        }

        return body.reject(.SemaErrCannotCastConst, node, {"type", source}, {"requested-type", program.typeName(type)}, {"receiver-fn", name})
    }

    if value.kind == .Data and not isExpanded
    {
        return Operand.data(type, value.bits)
    }

    if value.kind == .Place
    {
        return Operand.value(type, body.addressOf(value))
    }

    // A value without an address is copied to the stack.
    boxLocal(body, value)
    let copy = body.addStorage(value.type)
    body.store(copy, value)
    return Operand.value(type, body.addressOf(copy))
}

// Returns the form of a function that a call uses: the code of an inline one takes the place of the call, and does not
// make the checks that the code around has given up, unless its own attributes ask for them.
private func checkedLike(body: *Body, function: u32)->u32
{
    let program = body.program
    let info    = deref program.function(function)
    let kept    = info.attributes.checks & (body.checks | program.rareOf(ref info.attributes).asked | ~SafetyChecks.All)
    let isBound = info.captureCount != 0 or info.isLambda or info.kind != .Normal or info.bodyState == .Failed
    if not (info.attributes.flags & .Inline) or isBound or kept == info.attributes.checks
    {
        return function
    }

    for ref form in program.unchecked where form.function == function and form.checks == kept
    {
        return form.written
    }

    var added = info
    added.attributes.checks = kept
    added.bodyState         = .Waiting
    added.isLazy            = true
    let written = addFunction(program, added)
    program.unchecked.add({function, kept, written})
    return written
}

func callFunction(body: *Body, function: u32, site: *CallSite)->Operand
{
    let program = body.program
    let index   = specializeFor(body, function, site)
    if index == NoValue
    {
        return Operand.error()
    }

    let info   = deref program.function(index)
    let symbol = deref ref program.symbols[info.symbol]
    var order  = program.takeList()
    defer program.giveList(#move order)
    if info.signatureState == .Running
    {
        return reportNeeds(program, info.symbol) ? Operand.error() : body.reject(.SemaErrCyclicDependency, site.node, {"sym", program.names.get(symbol.name)})
    }

    // A parameter whose type is wrong was already reported.
    var isKnown = true
    for ref param in program.paramsOf(index)
    {
        isKnown = isKnown and (param.type != Native.Invalid or info.generic != 0)
    }

    if not isKnown or not matchArguments(body, site, index, ref order)
    {
        for ref argument in site.arguments where argument.node != 0
        {
            discard evaluateQuietly(body, argument.node)
        }

        return isKnown ? reportMismatch(body, index, site, ref order) : Operand.error()
    }

    noteCall(body, site.calleeNode, info.symbol)
    markDanger(body, index, site.node)
    if info.attributes.flags & (AttributeFlags.Macro | .Mixin) != .Zero
    {
        return expandCall(body, index, site, ref order)
    }

    var values = program.takeOperands()
    defer program.giveOperands(#move values)
    var rest:   Array!{Operand}
    var opened: Array!{Operand}
    var isWrong = false
    let holds   = guardsBorrows(body) and info.kind != .Foreign and info.kind != .Host
    let count   = info.paramCount
    let owner   = signalOwner(body, site, index)
    let isCount = body.builder.isStrict and countsBytes(program, ref info)
    var given:  Array!{Operand}
    var shown:  Array!{NodeId}
    values.resize(count)

    // The arguments are evaluated in the order they are written, even when names change their place.
    for ref argument, i in site.arguments
    {
        var place = 0_u32
        while place + 1 < count and order[place] != i
        {
            place += 1
        }

        var param    = deref ref program.params[info.firstParam + place]
        let isPassed = isForwarded(site, cast(u32, i), param)
        var isOpen: bool
        if param.isVariadic and not isPassed
        {
            let given = deref body.typeOf(param.type)
            isOpen     = given.flags & .Open != .Zero
            param.type = given.element
        }

        // The callback of a signal takes the owner of the signal, which is what it always gets.
        let base = param.type
        param.type = signalType(body, base, owner, argument.value)

        // Only a name stands for arguments that a function received.
        let isAlone = param.isVariadic and not isPassed and order[place] == i and i + 1 == site.arguments.count
        let isName  = isAlone and body.tree().kindOf(argument.node) == .Identifier
        var value   = takeArgument(body, argument, param.type)
        param.type = signalType(body, base, owner, value)
        if isOpen and info.kind == .Foreign
        {
            // C receives each one as it is, and not in an `any`.
            value   = passExtra(body, value, argument.node)
            isWrong = isWrong or value.isError()
            rest.add(value)
            continue
        }

        if isName and body.kindOf(value.type) == .Variadic
        {
            argument.value       = value
            argument.isEvaluated = true
            let whole = program.params[info.firstParam + place].type
            if value.type == whole
            {
                values[place] = value
                continue
            }
        }

        // The conversion below forgets what the address shows.
        if isCount and place + 1 < count and body.kindOf(param.type) == .BlockPointer
        {
            given.add(value)
            shown.add(argument.node)
        }

        // What a function of a source that is not strict makes of an address without a type is not known.
        let isUnknown = site.target.isValue() and site.target.kind != .Function
        if body.builder.isStrict and
           (isUnknown or not program.units[info.unit].isStrict and not isForeignCode(program, ref info))
        {
            if isBareAddress(ref program.types, value.type)
            {
                markRaw(body, .Bare, argument.node != 0 ? argument.node : site.node)
            }
        }

        if i == 0 and site.hasReceiver
        {
            value = convertReceiver(body, value, param.type, site.calleeNode, index)
        }
        else
        {
            let number    = cast(u32, i + (site.hasReceiver ? 0_u64 : 1_u64))
            let isNative  = info.kind == .Foreign or info.attributes.flags & .Native != .Zero
            let context   = CastContext{role: .Argument, isOpen: isOpen, isNative: isNative, name: param.name, callee: symbol.name, index: number, isMoved: param.isMove and not param.isForward}
            let hadErrors = program.errors
            if holds and isOpen and body.sizeOf(value.type) > 8
            {
                // The `any` made of it refers to it.
                value = openBorrow(body, value, ref param, index, argument.node, ref opened)
            }

            value = info.shared != 0 ? fitErased(program, value, param.type) : value
            value = param.isMove and (lendsAddress(body, value, param.type) or not param.isForward and isTakenFromLet(value))
                    ? rejectLent(body, value, param.type, argument.node, context)
                    : convert(body, value, param.type, argument.node, context)
            if param.type != base and value.isValue()
            {
                param.type = base
                value.type = base
            }

            if value.isError() and
               program.errors != hadErrors and
               program.lastPlace.id == .SemaErrCannotCast and
               param.token != NoToken and
               param.name != 0 and
               program.names.get(param.name).count != 0
            {
                noteParameter(body, param, symbol)
            }
        }

        value = lendArray(body, passValue(body, value, ref param, argument.node))
        if body.builder.isStrict and argument.node != 0
        {
            requireStarted(body, value, ref param, index, argument.node)
        }

        if holds and
           not param.isVariadic and
           argument.node != 0 and
           not isPassedByCopy(body, value, info.attributes.flags & .Native != .Zero)
        {
            value = openBorrow(body, value, ref param, index, argument.node, ref opened)
        }

        // An inline function takes the value before the next arguments, which can change it.
        let last = site.arguments.back().node
        if info.attributes.flags & .Inline and
           argument.node != 0 and
           last > argument.node and
           value.kind == .Place and
           not (value.flags & .Temporary) and
           lifetimeOf(program, value.type) == .Zero and
           actsBetween(body, argument.node, last)
        {
            let copy = body.addStorage(value.type)
            body.store(copy, value)
            value = copy
        }
        else if info.attributes.flags & .Inline and
                body.kindOf(value.type) == .Array and
                not (value.flags & .Temporary) and
                (lifetimeOf(program, value.type) & (LifetimeFlags.PostCopy | .Unique)) == .PostCopy
        {
            value = ownCopy(body, value, argument.node)
        }
        else if not (info.attributes.flags & .Inline) and isPassedByCopy(body, value, info.attributes.flags & .Native != .Zero)
        {
            // It travels as a number does: what the function changes elsewhere does not reach it. An
            // inline function makes this copy itself when it needs one.
            let copy = body.addStorage(value.type)
            body.store(copy, value)
            value = copy
        }

        // The next arguments can change the variable a value was read from.
        isWrong = isWrong or value.isError()
        if param.isVariadic and not isPassed
        {
            rest.add(value.isError() ? value : body.detach(value))
            continue
        }

        values[place] = i + 1 == site.arguments.count or value.isError() or body.isAggregate(value.type)
                        ? value
                        : body.detach(value)
    }

    if isWrong
    {
        return Operand.error()
    }

    for i in count
    {
        let param = deref ref program.params[info.firstParam + i]
        if info.kind == .Foreign and param.isVariadic
        {
            if order[i] != NoValue and isForwarded(site, order[i], param)
            {
                return body.unsupported(site.node, "the arguments a function received as those of a foreign function")
            }

            continue
        }

        if param.isVariadic and (order[i] == NoValue or not isForwarded(site, order[i], param))
        {
            values[i] = packArguments(body, param.type, rest.toSlice())
        }
        else if order[i] == NoValue
        {
            values[i] = missingArgument(body, info, param, site.node)
            isWrong   = isWrong or values[i].isError()
        }
    }

    let result = returnTypeOf(body, index, site.node)
    if isWrong or result == Native.Invalid
    {
        endWhenNoReturn(body, info)
        return Operand.error()
    }

    if info.hasConstraints and hasConditions(program, index)
    {
        testConditions(body, index, values.toSlice(), site.node)
    }

    var givesClosure = site.target.isValue() and body.kindOf(site.target.type) == .Closure
    for i in count
    {
        givesClosure = givesClosure or body.kindOf(values[i].type) == .Closure
    }

    if givesClosure
    {
        forgetShared(body)
    }

    if isCount
    {
        for ref address, i in given where not provesBytes(body, address, values[count - 1], shown[i])
        {
            markRaw(body, .Counted, site.node, index)
            break
        }
    }

    // The table of an interface tells which function its object has.
    let isSlot  = info.slot != 0 and site.hasReceiver and body.kindOf(site.arguments[0].value.type) == .Interface
    let isValue = site.target.isValue()
    if info.kind == .Prototype and not isSlot and not isValue
    {
        return info.slot == 0
               ? body.reject(.SemaErrUnknownSymbol, site.calleeNode, {"sym", program.names.get(symbol.name)})
               : body.unsupported(site.node, "a method of an interface without its object")
    }

    body.isDiscardable = info.attributes.flags & .Discardable != .Zero
    if info.kind == .Device
    {
        let value = callDevice(body, index, values.toSlice(), result, site)
        endWhenNoReturn(body, info)
        return value
    }

    if not isValue and isForeignCode(program, ref info)
    {
        markRaw(body, .Foreign, site.node)
    }

    if info.kind == .Foreign
    {
        return callForeign(body, index, ref values, rest.toSlice(), result, site)
    }

    let targetFlags = isValue and site.target.kind != .Function ? body.typeOf(site.target.type).flags : .Zero
    if targetFlags & .Native
    {
        for i in values.count
        {
            values[i] = lendArray(body, values[i])
        }

        let isWindows = targetFlags & .Windows != .Zero
        let value     = emitNativeCall(body, NoValue, body.scalar(site.target), values.toSlice(), count, result, site.destination, site.node, isWindows)
        endWhenNoReturn(body, info)
        return value
    }

    var op      = isSlot ? IrOp.CallIndirect : info.kind == .Host ? IrOp.CallHost : IrOp.Call
    var callee  = 0_u32
    var canFail = info.isFallible
    var capture = NoValue
    if isValue
    {
        // A known function does not need its address, nor to be called as one that can fail.
        let place   = body.kindOf(site.target.type) == .Closure ? body.placeOf(site.target) : Operand.nothing()
        let isKnown = site.target.kind == .Function
        op      = isKnown ? .Call : .CallIndirect
        callee  = isKnown ? withoutEntry(program, site.target.first) : place.kind == .Place ? body.builder.load(.I64, place.first, place.bits) : body.scalar(site.target)
        capture = place.kind == .Place ? body.builder.addressAt(place.first, place.bits + 8) : NoValue
        canFail = canFail and (not isKnown or program.function(program.owners[site.target.first]).isFallible)
        if info.isFallible and not canFail
        {
            if not requireHandler(body, info, site.node)
            {
                return Operand.error()
            }

            body.failures += 1
        }
    }
    else
    {
        callee = isSlot
                 ? body.builder.load(.I64, body.pair(site.arguments[0].value).second, cast(u64, info.slot) * 8)
                 : targetOf(program, checkedLike(body, index))
    }

    let first = body.builder.target.code.count
    if not canFail
    {
        let value = emitCall(body, op, callee, values.toSlice(), result, site.destination, site.node, capture: capture)
        markStructure(body, ref info, first)
        closeBorrows(body, ref opened)
        if isSlot
        {
            markRequest(body, info)
            body.builder.markMethod(index, first)
        }

        endWhenNoReturn(body, info)
        return value
    }

    // What the call fails to give must not reach the place its result is for.
    let state = requireHandler(body, info, site.node) ? errorState(body) : NoValue
    if state == NoValue
    {
        return Operand.error()
    }

    let value = emitCall(body, op, callee, values.toSlice(), result, site.destination.flags & .Loose ? site.destination : {}, site.node, state, capture)
    markStructure(body, ref info, first)
    if isSlot
    {
        body.builder.markMethod(index, first)
    }

    closeBorrows(body, ref opened)
    endWhenNoReturn(body, info)
    return value
}

// Tells that nothing runs after the call of a function that does not come back.
private func endWhenNoReturn(body: *Body, info: FunctionInfo)
{
    if info.attributes.flags & .NoReturn
    {
        body.builder.trap(.Unreachable)
    }
}

// Calls a function of a shared library, whose extra arguments are `rest`.
private func callForeign(body: *Body, function: u32, values: *Array!{Operand}, rest: [..] const Operand, result: TypeId, site: *const CallSite)->Operand
{
    let program = body.program
    let info    = deref program.function(function)
    let origin  = program.origins[program.rareOf(ref info.attributes).foreign - 1]
    if origin.convention != .C
    {
        return body.unsupported(site.node, "the call of a foreign function that does not follow the C convention")
    }

    let params = program.paramsOf(function)
    var named  = params.count
    if named != 0 and params[named - 1].isVariadic
    {
        named -= 1
        values.resize(named)
        values.add(rest)
    }

    let value = emitNativeCall(body, function, NoValue, values.toSlice(), named, result, site.destination, site.node)
    endWhenNoReturn(body, info)
    return value
}

// Reads an extra argument of a C function, which no parameter gives a type to.
private func passExtra(body: *Body, given: Operand, node: NodeId)->Operand
{
    return body.detach(lendArray(body, settleMove(body, settle(body, given, node), node)))
}

// Returns the type that a parameter of a macro has in its code. One declared `maybe` that is given
// a value never null is not `maybe` there, and a method that lets a `maybe *void` out keeps the
// pointer it receives.
private func typeOfGiven(body: *const Body, given: Operand, param: Parameter, node: NodeId, isMethod: bool)->TypeId
{
    let types = ref body.program.types
    if not types.allowsNull(param.type) or
       body.kindOf(given.type) == .Null or
       given.kind == .Constant and
       body.tree().kindOf(node) == .Identifier or
       types.allowsNull(given.type) and
       given.flags & .Checked == .Zero
    {
        return param.type
    }

    let plain  = types.withoutFlags(param.type, .Maybe)
    let source = types.withoutFlags(given.type, .Maybe)
    if types.allowsNull(given.type) or
       types.withoutFlags(types.plainOf(given.type), .Maybe) == types.withoutFlags(types.plainOf(param.type), .Maybe)
    {
        return plain
    }

    let isOpaque = body.kindOf(plain) == .Pointer and body.kindOf(body.typeOf(plain).element) == .Void
    return isMethod and param.init != 0 and isOpaque and body.kindOf(source) == .Pointer ? source : param.type
}

// Evaluates the arguments of a call to a macro or to a mixin, then writes its code.
//
// A variable is given as it is, so that both sides see its changes.
private func expandCall(body: *Body, index: u32, site: *CallSite, order: *const Array!{u32})->Operand
{
    let program = body.program
    let info    = deref program.function(index)
    let symbol  = deref ref program.symbols[info.symbol]
    let count   = info.paramCount
    var values: Array!{Operand}
    var rest:   Array!{Operand}
    var isWrong = false
    values.resize(count)
    for ref argument, i in site.arguments
    {
        var place = 0_u32
        while place + 1 < count and order[place] != i
        {
            place += 1
        }

        var param = deref ref program.params[info.firstParam + place]
        if body.kindOf(param.type) == .Code
        {
            values[place] = argument.value.kind == .Code
                            ? typeCode(body, argument.value, ref param)
                            : captureCode(body, argument.node, ref param)
            isWrong = isWrong or values[place].isError()
            continue
        }

        let isPacked = param.isVariadic and not isForwarded(site, cast(u32, i), param)
        let whole    = param.type
        var isOpen: bool
        if isPacked
        {
            isOpen     = body.typeOf(whole).flags & .Open != .Zero
            param.type = body.typeOf(whole).element
        }

        var value = takeArgument(body, argument, param.type)
        if isPacked and
           i + 1 == site.arguments.count and
           order[place] == i and
           value.type == whole and
           value.isValue()
        {
            // The arguments that a function received go on as they are.
            argument.value       = value
            argument.isEvaluated = true
            values[place]        = value
            continue
        }

        if i == 0 and site.hasReceiver
        {
            value = convertReceiver(body, value, param.type, site.calleeNode, index)
        }
        else
        {
            let isMoved = cast(bool, value.flags & .Moved)
            if value.isValue() and isMoved != param.isMove and body.kindOf(value.type) == .Struct
            {
                value = body.reject(isMoved ? .SemaErrMoveArgMacroValue : .SemaErrMoveArgMacro, argument.node)
            }

            let number = cast(u32, i + (site.hasReceiver ? 0_u64 : 1_u64))
            let given  = value
            value = convert(body, value, param.type, argument.node, {role: .Argument, isOpen: isOpen, name: param.name, callee: symbol.name, index: number})
            if value.isValue() and not isPacked
            {
                value.type = typeOfGiven(body, given, param, argument.node, site.hasReceiver)
            }
        }

        if isPacked
        {
            isWrong = isWrong or value.isError()
            rest.add(value.isError() ? value : body.detach(lendArray(body, value)))
            continue
        }

        // A value that is no variable is computed once.
        values[place] = lendArray(body, value)
        isWrong       = isWrong or value.isError()
    }

    if isWrong
    {
        return Operand.error()
    }

    for i in count
    {
        let param = deref ref program.params[info.firstParam + i]
        if param.isVariadic and (order[i] == NoValue or not isForwarded(site, order[i], param))
        {
            values[i] = packArguments(body, param.type, rest.toSlice())
        }
        else if order[i] == NoValue
        {
            values[i]       = missingArgument(body, info, param, site.node)
            values[i].flags |= .Late     // A default value, for `bindParam`
            isWrong         = isWrong or values[i].isError()
        }
    }

    body.isDiscardable = info.attributes.flags & .Discardable != .Zero
    let isHandled = not info.isFallible or requireHandler(body, info, site.node)
    if isWrong or not isHandled
    {
        return Operand.error()
    }

    if info.hasConstraints and hasConditions(program, index)
    {
        testConditions(body, index, values.toSlice(), site.node)
    }

    // The calls of the expanded code say nothing about this one.
    let expanded = expand(body, index, values.toSlice(), site.destination, site.node)
    body.isDiscardable = info.attributes.flags & .Discardable != .Zero
    return expanded
}

// Puts the last arguments of a call side by side, and returns the slice that views them.
private func packArguments(body: *Body, type: TypeId, values: [..] const Operand)->Operand
{
    let element = body.typeOf(type).element
    if values.count == 0
    {
        return Operand.data(type, 0)
    }

    let size  = body.sizeOf(element)
    let place = body.addStorage(body.program.types.arrayOf(element, values.count))
    for value, i in values
    {
        body.store(Operand.place(element, place.first, place.bits + i * size), value)
    }

    return Operand.value(type, body.addressOf(place), body.builder.constant(.I64, values.count))
}

private func fitsRegister(size: u64)->bool => size != 0 and size <= 8 and size & (size - 1) == 0

// Returns whether a parameter of a type is a struct or a closure that the caller lends.
//
// Nothing can write to it before the call ends: a program that does is wrong, and a check finds that in
// its `devmode` configuration. No function needs a copy of it.
func isLentStruct(program: *Program, type: TypeId)->bool
{
    let kind = program.types.kindOf(type)
    return kind == .Closure or (kind == .Struct or kind == .Record) and not fitsRegister(program.types.sizeOf(type))
}

// Returns whether a value is a variable whose type is a plain struct of 1, 2, 4 or 8 bytes, or any plain struct for a
// function with the C convention, which receives a copy.
private func isPassedByCopy(body: *Body, value: Operand, isNative: bool)->bool
{
    let kind = value.kind == .Place ? body.kindOf(value.type) : TypeKind.Invalid
    let size = kind == .Struct or kind == .Record ? body.program.types.sizeOf(value.type) : 0
    return size != 0 and
           (isNative or fitsRegister(size)) and
           not (value.flags & (OperandFlags.Temporary | .Owned)) and
           cast(bool, value.flags & .Mutable) and
           lifetimeOf(body.program, value.type) == .Zero
}

// Returns the array a call receives, which is a copy when the caller cannot change it.
//
// The called function can write the elements of an array it receives.
private func lendArray(body: *Body, value: Operand)->Operand
{
    if value.isValue() and isVector(body.program, value.type)
    {
        return heldVector(body, value)
    }

    let isArray = value.isValue() and body.kindOf(value.type) == .Array
    if not isArray or
       value.hasWritableElements() or
       cast(bool, value.flags & .Temporary) or
       cast(bool, body.typeOf(value.type).flags & .Const)
    {
        return value
    }

    if lifetimeOf(body.program, value.type) & .Unique
    {
        return value
    }

    return ownCopy(body, value, 0)
}

private func noteParameter(body: *Body, param: Parameter, symbol: Symbol)
{
    let name     = body.program.names.get(param.name)
    let function = body.program.names.get(symbol.name)
    body.program.reportToken(symbol.unit, .SemaNoteParameterDeclaredHere, param.token, {"param", name}, {"sym", function})
}

// Returns what a call gives to a parameter it leaves out.
private func missingArgument(body: *Body, info: FunctionInfo, param: Parameter, node: NodeId)->Operand
{
    if body.kindOf(param.type) == .Code
    {
        // The macro takes it from its own declaration.
        return Operand.nothing()
    }

    return isCallerLocation(body.program, info.unit, param.init) and param.type == locationType(body.program)
           ? expressionLocation(body, node)
           : defaultArgument(body.program, info, param)
}

// Evaluates the default value of a parameter where the function is declared.
func defaultArgument(program: *Program, info: FunctionInfo, param: Parameter)->Operand
{
    var body = Body.forConstants(program, info.unit, info.container)
    body.receiver = info.receiver
    if isCallerLocation(program, info.unit, param.init)
    {
        // Only the type matters here.
        let place = expressionLocation(ref body, param.init)
        return convert(ref body, place, param.type, param.init, {role: .Initial, name: param.name})
    }

    return requireKnown(ref body, evaluateInitial(ref body, param.init, param.type, param.name), param.init)
}

// Checks the default values of the parameters of a function, which no call may use.
func checkDefaults(program: *Program, info: FunctionInfo)
{
    for i in info.paramCount
    {
        var param = deref ref program.params[info.firstParam + i]
        if param.init != 0 and
           param.type != Native.Invalid and
           program.types.kindOf(param.type) != .Code
        {
            param.name = 0
            discard defaultArgument(program, info, param)
        }
    }
}

// Returns the type of the result of a function, lowering its body first when that tells it.
func returnTypeOf(body: *Body, index: u32, node: NodeId)->TypeId
{
    let program = body.program
    let info    = deref program.function(index)
    if not info.isInferred or info.returnType != Native.Invalid
    {
        return info.returnType
    }

    if info.bodyState == .Waiting
    {
        lowerFunction(program, index)
        return program.function(index).returnType
    }

    if info.bodyState == .Running
    {
        let name = program.names.get(program.symbols[info.symbol].name)
        if not reportNeeds(program, info.symbol)
        {
            body.report(.SemaErrCyclicDependency, node, {"sym", name})
        }

        body.report(.SemaNoteCyclicInferredReturn, node, {"tok", name})
    }

    return Native.Invalid
}

// Shows the argument that the parameter `name` already has.
private func notePrevious(body: *Body, site: *const CallSite, order: *const Array!{u32}, params: [..] const Parameter, name: NameId)
{
    for i in params.count where params[i].name == name and order[i] != NoValue
    {
        let first = ref site.arguments[order[i]]
        if first.nameNode != 0
        {
            discard body.rejectToken(.SemaNotePreviousNamedArgument, first.nameNode, {"value", body.program.names.get(name)})
        }
        else if first.node != 0
        {
            body.report(.SemaNotePreviousNamedArgument, first.node, {"value", body.program.names.get(name)})
        }
    }
}

func reportMismatch(body: *Body, index: u32, site: *const CallSite, order: *const Array!{u32})->Operand
    where ends any Program.kept
{
    let program = body.program
    let info    = deref program.function(index)
    let name    = program.names.get(program.symbols[info.symbol].name)
    let params  = program.paramsOf(index)
    let hidden  = site.hasReceiver ? 1_u64 : 0_u64
    let given   = Format.toString("%", site.arguments.count - hidden)
    for ref argument, i in site.arguments where argument.name != 0
    {
        var isKnown = false
        for ref param in params
        {
            isKnown = isKnown or param.name == argument.name
        }

        if not isKnown
        {
            var names: NameList
            for i in hidden until params.count where params[i].name != 0
            {
                names.add(program.names.get(params[i].name))
            }

            discard body.rejectToken(.SemaErrNamedArgumentUnknown, argument.nameNode, {"value", program.names.get(argument.name)}, {"sym", name})
            if names.count == 0
            {
                program.explain(.SemaNoteCallHasNoNamedArguments)
            }
            else
            {
                program.explain(.SemaNoteAvailableNamedArguments, {"values", names.text})
            }

            return Operand.error()
        }

        var isPlaced = false
        for value in deref order
        {
            isPlaced = isPlaced or value == i
        }

        if not isPlaced
        {
            discard body.rejectToken(.SemaErrNamedArgumentDuplicate, argument.nameNode, {"value", program.names.get(argument.name)}, {"sym", name})
            notePrevious(body, site, order, params, argument.name)
            return Operand.error()
        }
    }

    var hasNames: bool
    for ref argument in site.arguments
    {
        hasNames = hasNames or argument.name != 0
        if hasNames and argument.name == 0 and not argument.isTrailing
        {
            return body.reject(.SemaErrUnnamedParameter, argument.node, {"sym", name})
        }
    }

    var required = 0_u64
    for ref param in params
    {
        required += param.init == 0 ? 1 : 0
    }

    for ref argument, i in site.arguments where i < params.count and lacksName(program, argument, ref params[i])
    {
        return body.reject(.SemaErrArgumentNeedsName, argument.node, {"value", program.names.get(params[i].name)}, {"sym", name})
    }

    let limit = Math.max(params.count, hidden) - hidden
    if site.arguments.count > params.count
    {
        let isExactCount = required == params.count
        let accepted     = isExactCount
                           ? countText(limit)
                           : Format.toString("at most %", countText(limit).toString())
        let extra = site.arguments[params.count].node
        return body.reject(.SemaErrTooManyArguments, extra != 0 ? extra : site.node, {"sym", name}, {"what", accepted}, {"value", given})
    }

    let isExactCount = required == params.count
    let least        = countText(Math.max(required, hidden) - hidden)
    let needed       = isExactCount ? least : Format.toString("at least %", least.toString())
    for ref param, i in params
    {
        if order[i] == NoValue and param.init == 0 and param.name != 0
        {
            discard body.rejectCall(.SemaErrTooFewArguments,
                                    site.node,
                                    {"sym", name},
                                    {"param", program.names.get(param.name)},
                                    {"what", needed},
                                    {"value", given})
            if param.token != NoToken
            {
                noteParameter(body, param, program.symbols[info.symbol])
            }

            return Operand.error()
        }
    }

    return body.rejectCall(.SemaErrTooFewArguments, site.node, {"sym", name}, {"what", needed}, {"value", given})
}

// Calls the function a value points at.
private func callValue(body: *Body, target: Operand, site: *CallSite)->Operand
{
    let program = body.program
    let record  = deref body.typeOf(target.type)
    let known   = withPath(body, target, pathOf(body, site.calleeNode))
    if record.flags & .Maybe and not (known.flags & .Checked)
    {
        return body.reject(.SemaErrNullableCall, site.calleeNode, {"type", program.typeName(target.type)})
    }

    // The extra arguments of a C function are not packed.
    let last       = record.count != 0 ? program.types.paramOf(target.type, record.count - 1) : Native.Void
    let isVariadic = body.typeOf(last).flags & .Open != .Zero
    let isEntry    = target.kind == .Function and program.function(program.owners[target.first]).kind == .Entry
    let isNative   = record.flags & .Native != .Zero and (target.kind != .Function or isEntry)
    if not isNative or not isVariadic
    {
        site.target = body.detach(target)
        return callFunction(body, describeCallee(body, target, site.calleeNode), site)
    }

    if site.arguments.count + 1 < record.count
    {
        let given = Format.toString("%", site.arguments.count)
        return body.reject(.SemaErrTooFewArguments, site.node, {"what", countText(record.count)}, {"value", given})
    }

    var values: Array!{Operand}
    var isWrong = false
    for ref argument, i in site.arguments
    {
        if i + 1 >= record.count
        {
            values.add(passExtra(body, evaluateGiven(body, argument.node), argument.node))
            isWrong = isWrong or values.back().isError()
            continue
        }

        let type  = program.types.paramOf(target.type, i)
        let given = evaluateGiven(body, argument.node, type)
        let value = convert(body, given, type, argument.node, {isNative: true})
        isWrong = isWrong or value.isError()
        values.add(lendArray(body, settleMove(body, value, argument.node)))
    }

    if isWrong
    {
        return Operand.error()
    }

    return emitNativeCall(body, NoValue, body.scalar(target), values.toSlice(), record.count - 1, record.element, site.destination, site.node, record.flags & .Windows != .Zero)
}

// Writes a call whose arguments are ready.
//
// A string or a slice takes two registers. A struct or an array is passed by address. A result
// that does not fit one register is written at an address given before the other arguments. The place of
// an error comes after them, then the values of a closure: a function that needs neither ignores them.
func emitCall(body: *Body, op: IrOp, callee: u32, values: [..] const Operand, result: TypeId, destination: Operand, node: NodeId, state: IrValue = NoValue, capture: IrValue = NoValue)->Operand
{
    let builder   = ref body.builder
    let inMemory  = returnsInMemory(body.program, result)
    var storage: Operand
    var registers = body.program.takeList()
    defer body.program.giveList(#move registers)
    registers.reserve(values.count * 2 + 3)
    body.locate(node)
    if inMemory
    {
        storage = destination.kind == .Place and destination.type == result
                  ? destination
                  : body.addStorage(result)
        nameResult(body, storage)
        registers.add(body.addressOf(storage))
    }

    for ref value in values
    {
        if body.isPair(value.type)
        {
            let parts = body.pair(deref value)
            registers.add(parts.first)
            registers.add(parts.second)
        }
        else if body.isAggregate(value.type)
        {
            registers.add(body.addressOf(deref value))
        }
        else
        {
            registers.add(body.scalar(deref value))
        }
    }

    if state != NoValue
    {
        registers.add(state)
    }

    if capture != NoValue
    {
        if state == NoValue
        {
            registers.add(builder.constant(.I64, 0))
        }

        registers.add(capture)
    }

    body.locate(node)
    let type  = inMemory or result == Native.Void ? IrType.Void : body.irType(result)
    let first = builder.call(op, type, callee, registers.toSlice())
    if state != NoValue
    {
        propagateFailure(body, state)
    }

    if result == Native.Void
    {
        return Operand.nothing()
    }

    if not inMemory
    {
        return Operand.value(result, isNumber(body.program, result) ? builder.markCount(first) : first)
    }

    return body.isPair(result) ? body.detach(storage) : own(body, storage)
}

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
        let name = program.names.get(program.symbols[program.function(found).symbol].name)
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

    if body.isConstant and program.units[body.unit].isStrict
    {
        // No code around says who answers for the calls: a constant, a variable of the program or a default value.
        let danger = program.names.get(program.rareOf(ref program.function(found).attributes).danger)
        if danger.count != 0
        {
            let name = program.names.get(program.symbols[program.function(found).symbol].name)
            return body.reject(.StrictErrUntrustedOperation, node, {"sym", name}, {"reason", danger})
        }

        if isForeignCode(program, program.function(found))
        {
            return body.reject(.StrictErrUntrustedOperation, node, {"what", "what a foreign function does"})
        }
    }

    markDanger(body, found, node)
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
        return body.reject(.SemaErrUnknownSymbol, node, {"sym", program.names.get(program.symbols[value.first].name)})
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
