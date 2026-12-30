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
    fillsLanes:  bool                     // A number can fill the lanes of a vector: no function takes the arguments as they are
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

    let inner = insideParens(tree, callee)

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
func lendsAddress(body: *Body, value: Operand, type: TypeId)->bool
{
    return value.isValue() and
           TypeTable.isAddress(body.kindOf(value.type)) and
           not TypeTable.isAddress(body.kindOf(type)) and
           body.isAggregate(type)
}

func countText(count: u64)->String
{
    return Format.toString("% %", count, count == 1 ? "argument" : "arguments")
}

// Returns whether a method accepts the value it is called on.
//
// An operator can also be called on a constant that it could change.
func acceptsReceiver(body: *Body, value: Operand, type: TypeId, isOperator: bool)->bool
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
func isOperator(program: *const Program, function: u32)->bool
{
    return isReserved(program.simpleName(program.functions[function].symbol))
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
    if (info.returnType == Native.U32 or info.returnType == Native.F32) and program.quiet == 0 and body.function != NoValue
    {
        noteParallelHelper(body, site, index)
    }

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
        let place    = placeOfArgument(order, count, cast(u32, i))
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
            if isBareAddress(ref program.types, value.type) or info.kind == .Host and body.kindOf(param.type) == .BlockPointer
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

    if not isWrong and not checkFormatCall(body, ref info, site, order.toSlice(), values.toSlice(), rest.count)
    {
        return Operand.error()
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

        let name = program.simpleName(info.symbol)
        if name != "compare" and not given.isEmpty()
        {
            let fill   = name == "clear" ? Operand.constant(Native.U8, 0) : name == "set" ? values[1] : Operand.nothing()
            let source = given.count > 1 ? given[1] : Operand.nothing()
            if not writesValues(body, given[0], source, fill)
            {
                markRaw(body, .Memory, site.node, index)
            }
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

// Returns the parameter that receives an argument. The last one receives those that no other does.
private func placeOfArgument(order: *const Array!{u32}, count, argument: u32)->u32
{
    var place = 0_u32
    while place + 1 < count and order[place] != argument
    {
        place += 1
    }

    return place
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
        let place = placeOfArgument(order, count, cast(u32, i))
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
    if body.builder.isStrict
    {
        body.builder.markPlace(.VariadicPack, place.first, place.type, body.builder.position)
    }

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
        let name = program.simpleName(info.symbol)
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
    let name    = program.simpleName(info.symbol)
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
    if capture != NoValue and op == .CallIndirect and not builder.isDead
    {
        builder.target.code.backPtr().detail = ClosureCall
    }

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
