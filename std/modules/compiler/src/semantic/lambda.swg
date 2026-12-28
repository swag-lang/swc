#global internal
#global namespace Semantic

using Core, Swag

// Holds the function made from a function value.
//
// The code around can be checked several times, and always reaches the same function.
struct Lambda
{
    function: u32        // The function
    outer:    u32        // Function that holds the value, or `NoValue`
    type:     TypeId     // Its type, whose result is unknown when the body tells it
    captures: TypeId     // Record of what it captures, or `Invalid`
    number:   u32        // Number of the macro that holds the value
    previous: u32        // Another one made from the same node plus one, or zero
}

// Holds one value that a closure captures.
struct ClosureCapture
{
    name:      NameId           // Name inside the closure
    token:     TokenId          // Name in the source
    type:      TypeId           // Type of the value, or of the variable at the captured address
    offset:    u64              // Place among the captured bytes
    isAddress: bool             // Captured with `ref` or `const`
    isLent:    bool             // Captured with `const`: the closure only reads it
    isOwned:   bool             // Captured with `#move`: the closure releases it
    reduction: ReductionOp      // Captured with `reduce`: the operator that joins its parts, or `Invalid`
    flags:     OperandFlags     // What the closure can do with it
    isVolume:  bool             // The captured height belongs to a volume
    isFixed:   bool             // The name itself cannot be written, although its fields can
    uses:      u32              // Attributes of the captured variable, in a strict source
}

// Returns the body of a declared function or of a function value.
func bodyOf(program: *const Program, info: FunctionInfo)->NodeId
{
    let tree = program.treeOf(info.unit)
    return tree.child(info.node, info.isLambda ? bodySlot(tree, info.node) : cast(u32, Slot.FunctionDecl.Body))
}

// Returns the type of the result that a function states, or zero.
func resultNodeOf(program: *const Program, info: FunctionInfo)->NodeId
{
    let tree = program.treeOf(info.unit)
    return tree.child(info.node, info.isLambda ? resultSlot(tree, info.node) : cast(u32, Slot.FunctionDecl.ReturnType))
}

// Evaluates `func(x) => x + 1`, whose parameters and result can come from the expected type.
func evaluateLambda(body: *Body, node: NodeId, expected: TypeId, captured: maybe *Array!{Operand} = null, gridWidth = NoValue, gridHeight = NoValue, isVolume = false,
                    partition: maybe *u32 = null)->Operand
{
    let program   = body.program
    let tree      = body.tree()
    let flags     = tree.node(node).flags
    let isClosure = tree.kindOf(node) == .ClosureExpr
    if flags & NodeFlag.FuncMethod != 0 and body.receiver == Native.Invalid
    {
        return body.unsupported(node, "a closure with a receiver")
    }

    let destination = body.destination
    var captures: Array!{ClosureCapture}
    var values:   Array!{Operand}
    body.destination = {}
    if isClosure and not gatherCaptures(body, tree.childList(node, Slot.ClosureExpr.Captures), flags & NodeFlag.FuncParallelBody != 0,
                                        ref captures, ref values, gridWidth, gridHeight, isVolume)
    {
        return Operand.error()
    }

    let isMoved  = hasMoved(tree, node)
    let goal     = closureGoal(program, expected)
    let wanted   = deref body.typeOf(goal)
    let hasGoal  = wanted.kind == .Function or wanted.kind == .Closure
    let children = tree.childList(node, paramsSlot(tree, node))
    var inner    = openConstant(body)
    let isMethod = flags & NodeFlag.FuncMethod != 0 and body.receiver != Native.Invalid
    let owner    = isMethod ? program.types.pointerTo(body.receiver) : Native.Invalid
    let skipped  = isMethod and wanted.count == children.count + 1 ? 1_u64 : 0_u64
    let isRight  = hasGoal ? checkCount(body, node, children, wanted.count - skipped) : true
    var params: Array!{Parameter}
    if isMethod
    {
        params.add(Parameter{type: owner, name: ReceiverName, token: tree.node(node).token})
    }

    var isWrong = not isRight
    for child, i in children where isRight
    {
        let isGiven = hasGoal and i + skipped < wanted.count
        let isOwn   = not isGiven or tree.child(child, Slot.LambdaParam.Type) != 0
        var param   = readParam(ref inner, child, isOwn ? statedNode(tree, children, i) : 0_u32, isGiven ? program.types.paramOf(goal, i + skipped) : Native.Invalid)
        param.isMove = param.isMove or not isOwn and program.types.movesParam(goal, i + skipped)
        isWrong      = isWrong or param.type == Native.Invalid
        params.add(param)
    }

    // A short function whose result nothing states has the type of its value.
    let resultNode = tree.child(node, resultSlot(tree, node))
    let isShort    = tree.kindOf(tree.child(node, bodySlot(tree, node))) != .EmbeddedBlock
    let isInferred = resultNode == 0 and isShort and not (hasGoal and wanted.element != Native.Invalid)
    let result     = resultNode != 0 ? resolveType(ref inner, resultNode) : hasGoal ? wanted.element : Native.Void
    closeConstant(body, ref inner)
    completeType(program, result)
    if isWrong or result == Native.Invalid and not isInferred
    {
        return Operand.error()
    }

    let isFallible = flags & NodeFlag.FuncFallible != 0
    let known      = typeOfParams(program, params.toSlice(), Native.Invalid, isFallible, body)
    let index      = lambdaFor(body, node, params.toSlice(), isInferred ? Native.Invalid : result, isInferred, isFallible, known, captures.toSlice(), isClosure or wanted.kind == .Closure)
    if partition != null
    {
        deref partition = index
    }

    let returned = returnTypeOf(body, index, node)
    if returned == Native.Invalid
    {
        return Operand.error()
    }

    let type  = typeOfParams(program, params.toSlice(), returned, isFallible, body)
    let value = Operand{kind: .Function, type: type, first: targetOf(program, index)}
    if program.quiet == 0
    {
        // Its errors come with those of the code around.
        lowerFunction(program, index)
    }

    if not isClosure
    {
        return value
    }

    let closure = program.types.closureOf(type)
    if captures.isEmpty()
    {
        return closureFrom(body, value, closure)
    }

    if isMoved
    {
        return moveClosure(body, node, value, hasGoal and wanted.kind == .Closure ? goal : closure, captures.toSlice(), values.toSlice())
    }

    body.locate(node)
    let canReuse = destination.kind == .Place and body.kindOf(destination.type) == .Closure
    let place    = canReuse ? Operand.place(closure, destination.first, destination.bits, .Temporary) : body.addStorage(closure)
    writeFunctionPart(body, place, value)
    for ref item, i in captures
    {
        let offset = place.bits + 8 + item.offset
        if item.isAddress
        {
            body.builder.store(.I64, place.first, offset, body.addressOf(values[i]))
        }
        else
        {
            body.store(Operand.place(item.type, place.first, offset), values[i])
        }
    }

    // Give device lowering the original places, never a second evaluation of a capture.
    if captured != null
    {
        deref captured = #move values
    }

    return place
}

// Evaluates what a closure captures, and gives a place to each value.
private func gatherCaptures(body: *Body, children: [..] const NodeId, isPartition: bool, captures: *Array!{ClosureCapture},
                            values: *Array!{Operand}, gridWidth, gridHeight: IrValue, isVolume: bool)->bool
{
    let program = body.program
    let tree    = body.tree()
    var end     = 0_u64
    var isRight = true
    for child in children
    {
        let flags   = tree.node(child).flags
        let isPart  = flags & NodeFlag.CaptureReduce != 0
        let renamed = isPart ? NoToken : tree.child(child, Slot.ClosureArgument.Alias)
        let node    = tree.child(child, Slot.ClosureArgument.Value)
        let last    = tree.kindOf(node) == .MemberAccessExpr ? tree.child(node, Slot.MemberAccessExpr.Name) : node
        let token   = renamed != NoToken ? renamed : tree.node(last).token
        var item    = ClosureCapture{name: program.nameOf(body.unit, token), token: token}
        item.isLent    = flags & NodeFlag.CaptureConst != 0
        item.isAddress = item.isLent or flags & NodeFlag.CaptureAddress != 0
        item.isOwned   = flags & NodeFlag.CaptureMove != 0
        let text = program.names.get(item.name)
        for ref known in deref captures where known.name == item.name
        {
            program.reportToken(body.unit, .SemaErrClosureCaptureDuplicate, token, {"sym", text})
            program.reportToken(body.unit, .SemaNotePreviousCapture, known.token, {"tok", text})
            return false
        }

        if item.isAddress and flags & NodeFlag.CaptureVar != 0
        {
            program.reportToken(body.unit, .SemaErrClosureCaptureVarByRef, token, {"sym", text})
            return false
        }

        writeContract(body, node, 0)
        var value = readCapture(body, node, renamed == NoToken, ref item)
        if value.isError()
        {
            isRight = false
            continue
        }

        if isPart
        {
            let sign = tree.child(child, Slot.ClosureArgument.Alias)
            if not checkReduction(body, value.type, isPartition, tree.node(child).token, sign, text)
            {
                isRight = false
                continue
            }

            item.reduction = reductionOp(body, sign)
        }

        // Only a parallel partition is guaranteed to finish before its caller
        // continues. Its closure can borrow a 16-byte-aligned snapshot, which
        // cannot fit the ordinary capture alignment. Copy now, before another
        // initializer can change the original. Never lend to an escaping closure.
        if isPartition and
           flags == 0 and
           isVector(program, value.type) and
           (body.typeOf(value.type).element == Native.U32 or body.typeOf(value.type).element == Native.F32) and
           body.typeOf(value.type).count == 4
        {
            let copy = body.addStorage(value.type)
            body.store(copy, value)
            value          = copy
            item.isAddress = true
            item.isLent    = true
        }

        item.type    = value.type
        item.isFixed = not item.isAddress and flags & (NodeFlag.CaptureVar | NodeFlag.CaptureMove) == 0
        let isOwn = item.isAddress and
                    not item.isLent and
                    value.flags & .Parameter != .Zero and
                    not body.isAggregate(value.type)

        // What a closure holds without 'var' is read-only as a whole, like a 'let'. What it only points at is not.
        item.flags = isOwn or flags & (NodeFlag.CaptureVar | NodeFlag.CaptureMove) != 0
                     ? .Mutable
                     : item.isLent ? .Zero
                     : item.isAddress ? value.flags & (OperandFlags.Mutable | .Parameter)
                     : body.isAggregate(value.type) ? .Let : .Parameter
        let record = deref body.typeOf(value.type)
        let size   = item.isAddress ? 8_u64 : record.size
        let align  = item.isAddress ? 8_u64 : Math.max(cast(u64, record.align), 1)
        item.offset = (end + align - 1) & ~(align - 1)
        end         = item.offset + size
        if end > ClosureCaptureSize
        {
            return not body.rejectToken(.SemaErrClosureCaptureTooLarge, node, {"type", program.typeName(value.type)}, {"value", Format.toString("%", ClosureCaptureSize)}).isError()
        }

        if align > 8
        {
            return not body.unsupported(node, "the capture of a value with this alignment").isError()
        }

        item.uses = body.builder.isStrict and tree.kindOf(node) == .Identifier ? usesOf(body, program.nameOf(body.unit, tree.node(last).token)) : 0
        captures.add(item)
        values.add(value)
    }

    if gridWidth != NoValue
    {
        // Append anonymous extents, keeping every user capture at its ordinary offset.
        let offset = (end + 3) & ~3_u64
        if offset + 8 > ClosureCaptureSize
        {
            return not body.rejectToken(.SemaErrClosureCaptureTooLarge, children[children.count - 1], {"type", "u32"}, {"value", Format.toString("%", ClosureCaptureSize)}).isError()
        }

        captures.add(ClosureCapture{token: NoToken, type: Native.U32, offset: offset, isFixed: true})
        values.add(Operand.value(Native.U32, gridWidth))
        captures.add(ClosureCapture{token: NoToken, type: Native.U32, offset: offset + 4, isFixed: true, isVolume: isVolume})
        values.add(Operand.value(Native.U32, gridHeight))
    }

    return isRight
}

// Returns the attributes of a variable of the function, or zero.
private func usesOf(body: *const Body, name: NameId)->u32
{
    let program = body.program
    for i in reversed(body.locals.count) where body.locals[i].name == name
    {
        let local = ref body.locals[i]
        if not local.isParam or body.function >= program.functions.count
        {
            return local.uses
        }

        let info = ref program.functions[body.function]
        for i in info.firstParam until info.firstParam + info.paramCount where program.params[i].name == name
        {
            return program.params[i].uses
        }

        return local.uses
    }

    return 0
}

// Checks a variable captured with `reduce`, whose parts are joined in any order: the result has to be the same in each one.
private func checkReduction(body: *Body, type: TypeId, isPartition: bool, first, sign: TokenId, name: string)->bool
{
    let program = body.program
    if not isPartition
    {
        program.reportToken(body.unit, .SemaErrReductionInvalid, first)
        return false
    }

    let operator = reductionOp(body, sign)
    if operator == .Min or operator == .Max
    {
        if type != Native.U32
        {
            program.reportToken(body.unit, .SemaErrReductionInvalid, first, {"operation", program.tokenText(body.unit, sign)})
            return false
        }

        return true
    }

    if operator == .Invalid
    {
        program.reportToken(body.unit, .SemaErrReductionInvalid, sign, {"tok", program.tokenText(body.unit, sign)})
        return false
    }

    if not TypeTable.isInteger(body.kindOf(type)) or program.types.sizeOf(type) > #sizeof(u64)
    {
        program.reportToken(body.unit, .SemaErrReductionInvalid, first, {"sym", name}, {"type", program.typeName(type)})
        return false
    }

    return true
}

// Returns the copy of a parameter of a macro, which the closure can change without reaching the argument.
private func takeParam(body: *Body, value: Operand, name: NameId)->Operand
{
    var place = value
    if value.kind != .Place or not body.taken.contains(name)
    {
        // The function is written again with a copy made before the code of the macro.
        body.taken.add(name)
        place = body.addStorage(value.type)
        body.store(place, value)
    }

    place.flags = .Mutable
    return place
}

// Evaluates one captured value, or the variable whose address is captured.
private func readCapture(body: *Body, node: NodeId, isName: bool, item: *ClosureCapture)->Operand
{
    let program = body.program
    let text    = program.names.get(item.name)
    body.isCapturing = true
    var value = isName ? evaluate(body, node) : evaluateGiven(body, node)
    body.isCapturing = false
    if value.isError()
    {
        return value
    }

    let isLocal = value.local != 0 or value.kind == .Place and not (value.flags & .Constant)
    if isName and (not value.isValue() or value.flags & .Constant or not isLocal)
    {
        let family = value.kind == .Functions ? "a function" : value.kind == .Type ? "a type" : value.kind == .Scope ? "a namespace" : "a constant"
        return body.rejectToken(.SemaErrClosureCaptureInvalid, node, {"sym", text}, {"a-sym-fam", family})
    }

    if item.isAddress
    {
        let held = item.isLent ? 0 : readOnlyCapture(body, value, node)
        if held != 0
        {
            return body.rejectToken(.SemaErrCaptureByRef, node, {"sym", program.names.get(body.locals[held - 1].name)})
        }

        if value.flags & .Let and not item.isLent
        {
            return body.rejectToken(.SemaErrClosureCaptureLetByRef, node, {"sym", program.names.get(body.nameOf(node))})
        }

        // What holds the address can change the place without being seen.
        let path = value.path != 0 ? value.path : pathOf(body, node)
        if not item.isLent
        {
            forgetPath(body, value.path)
        }

        if path != 0 and not item.isLent
        {
            body.locals[rootOf(body, path) - 1].isShared = true
        }

        if path != 0 and
           body.locals[rootOf(body, path) - 1].isExpanded and
           not body.locals[rootOf(body, path) - 1].isDefault and
           body.paths[path - 1].parent == 0 and
           lifetimeOf(program, value.type) == .Zero
        {
            return takeParam(body, value, body.locals[rootOf(body, path) - 1].name)
        }

        if value.kind == .Value and value.local != 0
        {
            // The function is written again with this name in memory.
            let name = body.locals[value.local - 1].name
            if not body.boxed.contains(name)
            {
                body.boxed.add(name)
            }

            let place = body.addStorage(value.type)
            body.store(place, value)
            value = Operand.place(value.type, place.first, place.bits, value.flags)
        }

        return value.kind == .Place and (value.local != 0 or not (value.flags & .Temporary)) ? value : body.reject(.SemaErrTakeAddressNotLvalue, node)
    }

    if item.isOwned
    {
        completeType(program, value.type)
        return evaluateMove(body, node, Native.Invalid)
    }

    value = settle(body, valueOfType(body, value), node)
    if not value.isValue()
    {
        return rejectNonValue(body, value, node)
    }

    completeType(program, value.type)

    let life = lifetimeOf(program, value.type)
    if life & .Unique and not (life & (LifetimeFlags.Drop | .PostCopy | .PostMove))
    {
        return body.rejectToken(.SemaErrClosureCaptureNocopy, node, {"type", program.typeName(value.type)})
    }

    return life != .Zero
           ? body.rejectToken(.SemaErrClosureCaptureLifecycle, node, {"type", program.typeName(value.type)})
           : body.detach(value)
}

// Returns whether a function value takes something for itself.
func hasMoved(tree: *const SyntaxTree, node: NodeId)->bool
{
    if tree.kindOf(node) != .ClosureExpr
    {
        return false
    }

    for child in tree.childList(node, Slot.ClosureExpr.Captures) where tree.node(child).flags & NodeFlag.CaptureMove != 0
    {
        return true
    }

    return false
}

// Returns the type of the closure in a `Swag.MovedFunc`, or the type itself.
func closureGoal(program: *Program, type: TypeId)->TypeId
{
    if not isMovedFunc(program, type)
    {
        return type
    }

    completeType(program, type)
    return program.types.withoutFlags(program.types.fields[program.types.structOf(type).firstField].type, .Maybe)
}

// Makes the `Swag.MovedFunc` of a closure that owns something, with the functions of the lifetime of what it owns.
private func moveClosure(body: *Body, node: NodeId, function: Operand, closure: TypeId, captures: [..] const ClosureCapture, values: [..] const Operand)->Operand
{
    let program = body.program
    let tree    = body.tree()
    if tree.node(node).flags & NodeFlag.FuncParallelBody != 0
    {
        for ref item in captures where item.isOwned
        {
            program.reportToken(body.unit, .SemaErrClosureCaptureMoveParallel, item.token, {"sym", program.names.get(item.name)})
        }

        return Operand.error()
    }

    let type = movedFuncOf(body, closure, node)
    if type == Native.Invalid
    {
        return Operand.error()
    }

    body.locate(node)
    let place = body.addStorage(type)
    writeFunctionPart(body, place, function)
    var shapes: Array!{u32}
    let nodes = tree.childList(node, Slot.ClosureExpr.Captures)
    for ref item, i in captures
    {
        let offset = place.bits + 8 + item.offset
        shapes.add(item.name)
        shapes.add(item.isAddress ? program.types.pointerTo(item.type) : item.type)
        if item.isAddress
        {
            body.builder.store(.I64, place.first, offset, body.addressOf(values[i]))
            continue
        }

        let source = tree.child(nodes[i], Slot.ClosureArgument.Value)
        if not give(body, Operand.place(item.type, place.first, offset), values[i], source)
        {
            return Operand.error()
        }
    }

    let record = program.types.recordOf(shapes.toSlice())
    let first  = program.types.structOf(type).firstField
    completeType(program, record)
    for hook, i in [LifetimeFlags.Drop, .PostMove]
    {
        let field = program.types.fields[first + 1 + i]
        let goal  = Operand.place(field.type, place.first, place.bits + field.offset)
        if lifetimeOf(program, record) & hook
        {
            body.store(goal, Operand{kind: .Function, type: field.type, first: hookTarget(program, record, hook)})
        }
        else
        {
            body.builder.clearMemory(goal.first, goal.bits, 8)
        }
    }

    return own(body, place)
}

// Writes the function of a closure, and clears what it captures.
//
// The bytes that no value uses must be known, since two closures are compared as a whole.
private func writeFunctionPart(body: *Body, place, function: Operand)
{
    body.builder.store(.I64, place.first, place.bits, body.scalar(function))
    body.builder.clearMemory(place.first, place.bits + 8, ClosureCaptureSize)
}

// Makes a closure that captures nothing from a function, which ignores the captures it receives.
func closureFrom(body: *Body, value: Operand, type: TypeId)->Operand
{
    let program = body.program
    if value.kind == .Constant
    {
        return Operand.constant(type, 0)
    }

    if value.kind != .Function
    {
        let place = body.addStorage(type)
        writeFunctionPart(body, place, value)
        return place
    }

    let known = program.closureData.tryFind(value.first)
    if known != null
    {
        return Operand.data(type, known.value - 1)
    }

    let offset = program.addData(8 + ClosureCaptureSize, 8)
    program.relocate(offset, value.first, true)
    program.closureData.add(value.first, cast(u32, offset + 1))
    return Operand.data(type, offset)
}

// Returns the place in the data of a closure that is null.
func nullClosure(program: *Program)->u64
    where ends program.dataMap.starts
    where ends program.module.variables
{
    if program.noClosure == 0
    {
        program.noClosure = program.addData(8 + ClosureCaptureSize, 8) + 1
    }

    return program.noClosure - 1
}

// Returns whether a function value without all of its types has as many parameters as expected.
private func checkCount(body: *Body, node: NodeId, children: [..] const NodeId, count: u64)->bool
{
    let tree  = body.tree()
    var isSet = true
    for child, i in children
    {
        isSet = isSet and (statedNode(tree, children, i) != 0 or tree.child(child, Slot.LambdaParam.Default) != 0)
    }

    // The conversion tells what differs when every type is stated.
    let isRight = isSet or children.count == count
    if not isRight
    {
        discard body.rejectToken(.SemaErrLambdaParameterCount, node, {"value", Format.toString("%", children.count)}, {"count", Format.toString("%", count)})
    }

    return isRight
}

// Returns the type that a parameter states, or zero. `x, y: s32` gives one type to both.
private func statedNode(tree: *const SyntaxTree, children: [..] const NodeId, index: u64)->NodeId
{
    for i in index until children.count
    {
        let type = tree.child(children[i], Slot.LambdaParam.Type)
        if type != 0 or tree.child(children[i], Slot.LambdaParam.Default) != 0
        {
            return type
        }
    }

    return 0
}

private func readParam(body: *Body, node, typeNode: NodeId, given: TypeId)->Parameter
{
    let tree  = body.tree()
    let token = tree.node(node).token
    var param = Parameter{token: token, init: tree.child(node, Slot.LambdaParam.Default)}
    param.name     = tree.node(node).flags & NodeFlag.LambdaParamNamed != 0 ? parameterName(body, token) : 0
    param.isMove   = tree.kindOf(typeNode) == .MoveRefType
    param.typeNode = param.isMove ? tree.slot(typeNode, 0) : typeNode
    if param.typeNode != 0
    {
        param.type = resolveType(body, param.typeNode)
    }
    else if given != Native.Invalid
    {
        param.type = given
    }
    else if isCallerLocation(body.program, body.unit, param.init)
    {
        param.type = locationType(body.program)
    }
    else if param.init != 0
    {
        param.type = settle(body, valueOfType(body, evaluate(body, param.init)), param.init).type
    }
    else
    {
        discard body.rejectToken(.SemaErrLambdaParameterTypeNotInferred, node)
    }

    completeType(body.program, param.type)
    param.isVariadic = body.kindOf(param.type) == .Variadic
    return param
}

private func typeOfParams(program: *Program, params: [..] const Parameter, result: TypeId, isFallible: bool, body: *const Body)->TypeId
{
    var types:    Array!{TypeId}
    var names:    Array!{NameId}
    var defaults: Array!{u32}
    var hasNames, hasDefaults: bool
    for ref param in params
    {
        types.add(param.type | (param.isMove ? MovedParam : 0))
        names.add(param.name)
        defaults.add(param.init)
        hasNames    = hasNames or param.name != 0
        hasDefaults = hasDefaults or param.init != 0
    }

    defaults.add(body.unit)
    defaults.add(body.parent)
    return program.types.functionOf(types.toSlice(),
                                    result,
                                    isFallible ? .Fail : .Zero,
                                    hasNames ? names.toSlice() : [],
                                    hasDefaults ? defaults.toSlice() : [])
}

// Returns the function of a function value, which is added the first time.
private func lambdaFor(body: *Body, node: NodeId, params: [..] const Parameter, result: TypeId, isInferred, isFallible: bool, type: TypeId, captures: [..] const ClosureCapture, canCapture: bool)->u32
{
    let program   = body.program
    let isClosure = captures.count != 0
    var shapes: Array!{u32}
    for ref item in captures
    {
        shapes.add(item.name)
        shapes.add(item.isAddress ? program.types.pointerTo(item.type) : item.type)
    }

    let kept  = isClosure ? program.types.recordOf(shapes.toSlice()) : Native.Invalid
    let key   = (cast(u64, body.unit) << 32) | node
    let place = program.lambdaPlaces.tryFind(key)
    var next  = place != null ? place.value : 0_u32
    let last  = next
    while next != 0
    {
        let known = program.lambdas[next - 1]
        let info  = program.function(known.function)
        if known.outer == body.function and
           known.number == program.expansion and
           known.type == type and
           known.captures == kept and
           (isInferred ? info.isInferred : info.returnType == result)
        {
            return known.function
        }

        next = known.previous
    }

    let container = body.function == NoValue ? body.parent : blockSymbol(body)
    let symbol    = cast(u32, program.symbols.count)
    let function  = addFunction(program, {
        kind: .Normal,
        signatureState: .Done,
        isInferred: isInferred,
        isFallible: isFallible,
        isLazy: true,
        isLambda: true,
        isClosure: isClosure,
        canCapture: canCapture,
        isInTrusted: body.isTrusted,
        firstCapture: cast(u32, program.closureCaptures.count),
        captureCount: cast(u32, captures.count),
        symbol: symbol,
        container: container,
        unit: body.unit,
        node: node,
        before: firstNode(body.tree(), node) - 1,
        receiver: body.receiver,
        firstParam: cast(u32, program.params.count),
        paramCount: cast(u32, params.count),
        returnType: result,
        attributes: {flags: body.isStrictFloat ? AttributeFlags.StrictFloat : .Zero, checks: body.checks, warnings: body.warnings}})
    program.params.add(params)
    program.closureCaptures.add(captures)
    program.symbols.add(Symbol{
        kind: .Function,
        state: .Done,
        name: program.names.intern("func"),
        token: body.tree().node(node).token,
        unit: body.unit,
        node: node,
        parent: container,
        index: function})
    captureNames(body, node, container)
    program.lambdas.add(Lambda{function, body.function, type, kept, program.expansion, last})
    if let place = program.lambdaPlaces.tryFind(key)
    {
        place.value = cast(u32, program.lambdas.count)
    }
    else
    {
        program.lambdaPlaces.add(key, cast(u32, program.lambdas.count))
    }

    return function
}

// Returns what the parentheses around an expression hold.
func insideParens(tree: *const SyntaxTree, node: NodeId)->NodeId
{
    var result = node
    while tree.kindOf(result) == .ParenExpr
    {
        result = tree.slot(result, 0)
    }

    return result
}

// Returns the first node of an expression, whose nodes all follow each other.
func firstNode(tree: *const SyntaxTree, node: NodeId)->NodeId
{
    var result = node
    var nodes: Array!{NodeId}
    nodes.add(node)
    while not nodes.isEmpty()
    {
        let item = nodes.popBack()
        if item != 0
        {
            result = Math.min(result, item)
            tree.children(item, ref nodes)
        }
    }

    return result
}

private func paramsSlot(tree: *const SyntaxTree, node: NodeId)->u32
{
    return tree.kindOf(node) == .ClosureExpr ? cast(u32, Slot.ClosureExpr.Params) : cast(u32, Slot.FunctionExpr.Params)
}

private func resultSlot(tree: *const SyntaxTree, node: NodeId)->u32
{
    return tree.kindOf(node) == .ClosureExpr ? cast(u32, Slot.ClosureExpr.ReturnType) : cast(u32, Slot.FunctionExpr.ReturnType)
}

private func bodySlot(tree: *const SyntaxTree, node: NodeId)->u32
{
    return tree.kindOf(node) == .ClosureExpr ? cast(u32, Slot.ClosureExpr.Body) : cast(u32, Slot.FunctionExpr.Body)
}

// ------------------------------------------------------------------------------------------------
// Overloads

// Returns whether a function value can have a type, from what it states only.
func fitsLambda(body: *Body, outer: NodeId, type: TypeId)->bool
{
    let tree      = body.tree()
    let node      = insideParens(tree, outer)
    let isMoved   = isMovedFunc(body.program, type)
    let goal      = closureGoal(body.program, type)
    let record    = deref body.typeOf(goal)
    let children  = tree.childList(node, paramsSlot(tree, node))
    let isClosure = record.kind == .Closure
    if isMoved != hasMoved(tree, node)
    {
        return false
    }

    if record.kind != .Function and not isClosure or children.count != record.count
    {
        return false
    }

    let isFallible = tree.node(node).flags & NodeFlag.FuncFallible != 0
    if isFallible and not (record.flags & .Fail) or tree.kindOf(node) == .ClosureExpr and not isClosure
    {
        return false
    }

    for child, i in children
    {
        let stated = statedType(body, tree.child(child, Slot.LambdaParam.Type))
        if stated != Native.Invalid and stated != body.program.types.paramOf(goal, i)
        {
            return false
        }
    }

    let result = statedType(body, tree.child(node, resultSlot(tree, node)))
    return result == Native.Invalid or result == record.element
}

// Returns whether a function value states that it can fail as a type does. Any other expression does not matter.
func isExactLambda(body: *Body, outer: NodeId, type: TypeId)->bool
{
    let node = insideParens(body.tree(), outer)
    let kind = body.tree().kindOf(node)
    if kind != .FunctionExpr and kind != .ClosureExpr
    {
        return false
    }

    let isFallible = body.tree().node(node).flags & NodeFlag.FuncFallible != 0
    let record     = body.typeOf(closureGoal(body.program, type))
    return isFallible == cast(bool, record.flags & .Fail) and (record.kind == .Closure) == (kind == .ClosureExpr)
}

// Returns whether an expression is a function value that states that it can fail.
func isFallibleLambda(body: *Body, node: NodeId)->bool
{
    return isLambda(body, node) and body.tree().node(insideParens(body.tree(), node)).flags & NodeFlag.FuncFallible != 0
}

// Returns whether an expression is a function value.
func isLambda(body: *Body, node: NodeId)->bool
{
    let kind = node == 0 ? AstKind.Invalid : body.tree().kindOf(insideParens(body.tree(), node))
    return kind == .FunctionExpr or kind == .ClosureExpr
}

// Returns the types that a function value states for its parameters, then for its result, or `Invalid`.
func statedTypes(body: *Body, outer: NodeId)->Array!{TypeId}
{
    let tree     = body.tree()
    let node     = insideParens(tree, outer)
    let children = tree.childList(node, paramsSlot(tree, node))
    var result: Array!{TypeId}
    for i in children.count
    {
        result.add(statedType(body, statedNode(tree, children, i)))
    }

    result.add(statedType(body, tree.child(node, resultSlot(tree, node))))
    return result
}

// Returns the type that a node names, or `Invalid`, without any message.
private func statedType(body: *Body, node: NodeId)->TypeId
{
    if node == 0
    {
        return Native.Invalid
    }

    let tried  = beginAttempt(body.program)
    let result = resolveType(body, node)
    endAttempt(body.program, tried)
    return result
}

// ------------------------------------------------------------------------------------------------
// Calls

// Returns the declared function that a constant names, or `NoValue`.
private func functionNamed(program: *Program, value: Operand)->u32
{
    for i in program.functions.count where program.function(cast(u32, i)).target == value.first
    {
        // Those that the compiler writes state no parameter.
        let info = program.function(cast(u32, i))
        return info.generic == 0 and info.paramCount == program.types.get(value.type).count ? cast(u32, i) : NoValue
    }

    return NoValue
}

// Returns the function that states what a function value expects, for the call of `node`.
func describeCallee(body: *Body, target: Operand, node: NodeId)->u32
{
    let program = body.program
    let types   = ref program.types
    let record  = deref types.get(target.type)
    let tree    = body.tree()
    var named   = node
    while tree.kindOf(named) == .MemberAccessExpr
    {
        named = tree.child(named, Slot.MemberAccessExpr.Name)
    }

    // The messages name the variable that holds the value.
    let isName = tree.kindOf(named) == .Identifier
    let local  = isName and named == node ? body.findLocal(body.nameOf(named)) : 0_u32
    let isNear = local != 0 and body.locals[local - 1].source == body.unit
    var info   = FunctionInfo{
        kind: .Prototype,
        signatureState: .Done,
        isFallible: record.flags & .Fail != .Zero,
        symbol: cast(u32, program.symbols.count),
        container: body.parent,
        unit: body.unit,
        node: node,
        firstParam: cast(u32, program.params.count),
        paramCount: cast(u32, record.count),
        returnType: record.element,
        attributes: {flags: record.flags & .Native ? .Native : .Zero},
        target: NoValue}
    program.symbols.add(Symbol{
        kind: .Function,
        state: .Done,
        name: isName ? body.nameOf(named) : program.names.intern("func"),
        token: isNear ? body.locals[local - 1].token : tree.node(named).token,
        unit: body.unit,
        node: node,
        parent: body.parent})
    let names    = record.index + record.count
    let defaults = names + (record.flags & .Named ? record.count : 0)
    if record.flags & .Default
    {
        info.unit      = types.lists[defaults + record.count]
        info.container = types.lists[defaults + record.count + 1]
    }

    // The value of a declared function keeps the default values of its parameters.
    // A type that is written states none.
    let isTyped = local != 0 and body.locals[local - 1].isTyped
    let source  = target.kind == .Function and not isTyped and not (record.flags & .Default) ? functionNamed(program, target) : NoValue

    if source != NoValue
    {
        info.unit      = program.function(source).unit
        info.container = program.function(source).container
    }

    for i in record.count
    {
        let type  = types.paramOf(target.type, i)
        let given = source == NoValue ? 0_u32 : program.params[program.function(source).firstParam + i].init
        program.params.add(Parameter{
            name: record.flags & .Named ? types.lists[names + i] : 0,
            token: NoToken,
            type: type,
            init: record.flags & .Default ? types.lists[defaults + i] : given,
            isMove: types.movesParam(target.type, i),
            isVariadic: types.kindOf(type) == .Variadic})
    }

    return addFunction(program, info)
}
