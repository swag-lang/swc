#global internal
#global namespace Semantic

using Core

// Bytes that a kept error has for its value. A larger one is refused.
private const ErrorCapacity = 496_u64

// Offset of the value in `Swag.Error`, after the word that tells its type.
internal const ErrorContent = 16_u64

// Offset in `Swag.Error` of the address its texts were written for, or zero.
private const ErrorOrigin = 8_u64

// Holds where a failure goes while an expression or a block that handles it is lowered.
struct ErrorTarget
{
    state:     IrValue     // Address of the `Swag.Error` that receives the error
    keeper:    IrValue = NoValue     // Address of the one that `into` names, which takes it then
    onFail:    u32         // Block that handles it
    defers:    u64         // Number of `defer` statements active outside
    isAssumed: bool        // The failure is impossible, and never tested
}

// Holds the parts of an expression or a statement that handles errors.
private struct Guard
{
    word:    TokenKind     // `try`, `catch`, `expect` or `assume`
    operand: NodeId        // What can fail
    capture: NodeId        // Variable that keeps the error, or zero
    handler: NodeId        // What runs on failure, or zero
    name:    TokenId       // Name given to the error, or `NoToken`
}

// ------------------------------------------------------------------------------------------------
// Where a failure goes

// Returns whether an error can leave the current position.
private func canPropagate(body: *Body)->bool
{
    if body.errors.count != 0
    {
        return true
    }

    return body.function != NoValue and (body.errorAddress != NoValue or isProgramEntry(body))
}

// Returns whether an error that leaves the function ends the program.
private func isProgramEntry(body: *Body)->bool
{
    let kind = body.program.function(body.function).kind
    return kind == .Main or kind == .Init or kind == .PreMain or kind == .Drop
}

private func rejectOutside(body: *Body, id: DiagnosticId, node: NodeId)->Operand
{
    let program = body.program
    if body.function == NoValue
    {
        return body.reject(id, node)
    }

    let info = deref program.function(body.function)
    if info.kind != .Normal
    {
        let what = program.tokenText(info.unit, program.treeOf(info.unit).node(info.node).token)
        body.report(id, node, {"what", what})
        program.reportToken(info.unit, .SemaNoteFunctionDeclaredHere, program.treeOf(info.unit).node(info.node).token, {"what", what})
        return Operand.error()
    }

    body.report(id, node)
    noteFunction(body, info)
    return Operand.error()
}

func noteFunction(body: *Body, info: FunctionInfo)
{
    let symbol = deref ref body.program.symbols[info.symbol]
    if info.isLambda or body.program.names.get(symbol.name).count == 0
    {
        // It has no name to show.
        return
    }

    body.program.reportToken(symbol.unit, .SemaNoteFunctionDeclaredHere, symbol.token, {"sym", body.program.names.get(symbol.name)})
}

// Reports a call that can fail and says nothing about it.
func requireHandler(body: *Body, info: FunctionInfo, node: NodeId)->bool
{
    if body.acceptsFailure or body.propagates
    {
        return true
    }

    body.report(.SemaErrFallibleCallRequiresHandler, node, {"sym", body.program.simpleName(info.symbol)})
    noteFunction(body, info)
    return false
}

// Returns the address where a call that can fail writes its error.
func errorState(body: *Body)->IrValue
{
    // A `defer` can run because of an error, which only one of its own replaces.
    let isInside = body.isDeferring and body.errors.count == body.errorStart
    return isInside ? newErrorState(body) : outerState(body)
}

// Returns the address of the error that leaves the current position.
private func outerState(body: *Body)->IrValue
{
    if body.errors.count != 0
    {
        return body.errors.back().state
    }

    // Nothing handles the error of an entry point, whose program stops.
    return body.errorAddress != NoValue ? body.errorAddress : newErrorState(body)
}

private func newErrorState(body: *Body)->IrValue
{
    let record = deref body.typeOf(errorType(body.program))
    let state  = body.builder.addSlot(record.size, cast(u32, record.align))
    body.builder.store(.I64, state, 0, body.builder.constant(.I64, 0))
    return state
}

// Leaves to what handles errors when the call that just ended has failed.
func propagateFailure(body: *Body, state: IrValue)
{
    body.failures += 1
    let isInside = body.errors.count != 0
    if isInside and body.errors.back().isAssumed
    {
        return
    }

    let builder = ref body.builder
    let failed  = builder.addBlock()
    let passed  = builder.addBlock()
    let kind    = builder.load(.I64, state)
    builder.branch(builder.compare(.Ne, .I64, kind, builder.constant(.I64, 0)), failed, passed)
    builder.begin(failed)
    if body.isDeferring and body.errors.count == body.errorStart
    {
        builder.copyMemory(outerState(body), 0, state, 0, body.sizeOf(errorType(body.program)))
    }

    leaveFailed(body, state)
    builder.begin(passed)
}

// Goes to what handles the error already written at the address `state`.
private func leaveFailed(body: *Body, state: IrValue)
{
    let builder = ref body.builder
    let first   = body.errors.count != 0 ? body.errors.back().defers : 0_u64
    var isCleaning: bool
    for i in first until body.defers.count where body.defers[i].kind == .Statement and body.defers[i].modifiers == NodeModifier.Fail
    {
        isCleaning = true
    }

    // The error holds a copy of its texts: those that the cleanup makes serve nothing after it.
    //
    // The cleanup can be in another source than the call that failed, whose position these calls take.
    let isMaking = isCleaning and not body.program.units[body.unit].isOwn and makesMessages(body.program)
    let mark     = isMaking ? markMessages(body, 0) : MessageMark{}
    runDefers(body, first, false, true)
    if isMaking and not builder.isDead
    {
        closeMessages(body, mark, Operand.value(body.program.types.pointerTo(errorType(body.program)), state), 0)
    }

    if body.errors.count != 0
    {
        builder.jump(body.errors.back().onFail)
        return
    }

    if builder.isDead
    {
        return
    }

    if body.errorAddress == NoValue
    {
        let error = Operand.value(body.program.types.pointerTo(errorType(body.program)), state)
        discard callLibrary(body, "reportError", [error], 0)
        builder.trap(.Uncaught)
        return
    }

    // The caller never reads the result of a call that failed.
    let type   = builder.target.returnType
    let result = type == .Void ? NoValue : builder.constant(type, 0)
    builder.marks.failures.add(cast(u32, builder.target.code.count))
    builder.leave(result)
}

// Stops the program for the error at the address `state`, that `node` does not expect.
private func stopWithError(body: *Body, state: IrValue, node: NodeId)
{
    let program = body.program
    body.locate(node)
    if not program.hasRuntime
    {
        discard loadProcess(program)
        let host  = Operand.value(Native.U64, hostContext(body))
        let error = Operand.value(program.types.pointerTo(errorType(program)), state)
        discard callLibrary(body, "__stopWithError", [host, error, expressionLocation(body, node)], node)
    }

    body.builder.trap(.Uncaught)
}

// ------------------------------------------------------------------------------------------------
// Raising

// Remembers where the runtime keeps the texts made from now on.
private func markMessages(body: *Body, node: NodeId)->MessageMark
{
    discard loadContext(body.program)
    var result = MessageMark{errors: body.errors.count}
    result.start = body.detach(callLibrary(body, "__messagePlace", [], node))
    result.block = body.detach(callLibrary(body, "__messageBlock", [], node))
    return result
}

// Frees the texts made since `mark`, which the error at the address `target` holds copies of.
private func closeMessages(body: *Body, mark: MessageMark, target: Operand, node: NodeId)
{
    discard callLibrary(body, "__closeMessages", [target, mark.start, mark.block], node)
}

// Marks the texts that the value of a variable makes, when a `fail` of the function uses the variable.
func markVariable(body: *Body, tokens: [..] const u32, init: NodeId)
{
    let program  = body.program
    let name     = tokens.count == 1 ? program.nameOf(body.unit, tokens[0]) : 0_u32
    let kind     = body.tree().kindOf(init)
    let canStart = body.errorAddress != NoValue and body.expansion == 0 and not body.isDeferring and name != 0
    if not canStart or
       kind != .CallExpr and
       kind != .ErrorManagementExpr or
       program.units[body.unit].isOwn or
       not makesMessages(program)
    {
        return
    }

    if not body.hasFailNames
    {
        body.hasFailNames = true
        collectFailNames(body, bodyOf(program, program.function(body.function)), false)
    }

    if body.failNames.contains(name)
    {
        var mark = markMessages(body, init)
        mark.name  = name
        mark.token = tokens[0]
        body.messageMarks.add(mark)
    }
}

// Adds the names that the operands of the `fail` statements below a node use.
private func collectFailNames(body: *Body, node: NodeId, isInside: bool)
{
    let tree = body.tree()
    let kind = tree.kindOf(node)
    if node == 0 or kind == .FunctionDecl
    {
        return
    }

    if isInside and kind == .Identifier
    {
        let name = body.nameOf(node)
        if not body.failNames.contains(name)
        {
            body.failNames.add(name)
        }

        return
    }

    var children: Array!{NodeId}
    tree.children(node, ref children)
    for child in children
    {
        collectFailNames(body, child, isInside or kind == .FailExpr)
    }
}

// Returns the first mark of the variables that the operand of a `fail` uses, or a new one.
private func firstMark(body: *Body, valueNode, node: NodeId)->MessageMark
{
    if body.expansion == 0 and not body.messageMarks.isEmpty()
    {
        for i in body.messageMarks.count
        {
            let mark = body.messageMarks[i]
            if mark.errors == body.errors.count and
               isLastMark(body, i) and
               namesLocal(body, valueNode, mark)
            {
                return mark
            }
        }
    }

    return markMessages(body, node)
}

// Tells whether the declaration that a mark precedes was not written again after it.
private func isLastMark(body: *const Body, index: u64)->bool
{
    for i in index + 1 until body.messageMarks.count where body.messageMarks[i].token == body.messageMarks[index].token
    {
        return false
    }

    return true
}

private func namesLocal(body: *Body, node: NodeId, mark: MessageMark)->bool
{
    let tree = body.tree()
    if node == 0
    {
        return false
    }

    if tree.kindOf(node) == .Identifier and body.nameOf(node) == mark.name
    {
        let local = body.findLocal(mark.name)
        return local != 0 and body.locals[local - 1].token == mark.token
    }

    var children: Array!{NodeId}
    tree.children(node, ref children)
    for child in children where namesLocal(body, child, mark)
    {
        return true
    }

    return false
}

// Leaves the function, or the block that handles errors, with an error.
func lowerFail(body: *Body, node: NodeId)
{
    let program   = body.program
    let valueNode = body.tree().child(node, Slot.FailExpr.Value)
    let isMaking  = body.tree().kindOf(insideParens(body.tree(), valueNode)) != .Identifier and makesMessages(program)
    let mark      = isMaking ? firstMark(body, valueNode, node) : MessageMark{}

    let value = settle(body, evaluateGiven(body, valueNode), valueNode)
    if value.isError()
    {
        body.failures       += 1
        body.builder.isDead = true
        return
    }

    if not canPropagate(body)
    {
        discard rejectOutside(body, .SemaErrFailOutsideFallibleContext, node)
        body.builder.isDead = true
        return
    }

    body.failures += 1
    body.locate(node)
    let lifetime = lifetimeOf(program, value.type)
    if lifetime != .Zero
    {
        if body.kindOf(value.type) != .Struct
        {
            discard body.unsupported(valueNode, "an array or a tuple with a lifetime function as an error value")
            body.builder.isDead = true
            return
        }

        // What ends the error finds the functions of its type in its description.
        discard loadReflection(program)
    }

    let isBoxed = body.kindOf(value.type) == .Any
    if value.kind == .Place
    {
        body.builder.markLeave(value.first, value.type, value.bits, body.sizeOf(value.type), isBoxed)
    }
    else if value.kind == .Value
    {
        body.builder.markLeave(value.first, value.type, 0, 0, isBoxed)
    }

    let state = outerState(body)
    let place = Operand.value(program.types.pointerTo(errorType(program)), state)
    if isBoxed
    {
        discard callLibrary(body, "keepError", [place, value], node)
    }
    else
    {
        let record = body.typeOf(value.type)
        if record.size > ErrorCapacity or record.align > ErrorContent
        {
            discard body.unsupported(valueNode, "an error value of this size")
            body.builder.isDead = true
            return
        }

        if value.type == Native.Null
        {
            discard body.unsupported(valueNode, "this error value")
            body.builder.isDead = true
            return
        }

        // The texts are copied with the value. A slice and an `any` stay views of what they were made from.
        //
        // A value without name leaves with the error, unless a copy must do more than keep its bytes.
        let word   = body.builder.compute(.GlobalAddress, .I64, imm: describe(program, value.type))
        let isLeft = value.flags & .Moved or value.flags & .Owned and not (lifetime & .PostCopy)
        if isLeft or value.isKnown() or textsOf(program, value.type, 0) == 0
        {
            let target = Operand.place(value.type, state, ErrorContent)
            if isLeft and lifetime != .Zero
            {
                discard give(body, target, value, valueNode)
            }
            else
            {
                body.store(target, value)
                if value.isKnown() and lifetime & .Drop
                {
                    // Its end runs too, and the value is only there now.
                    body.builder.markLeave(state, value.type, ErrorContent, body.sizeOf(value.type), isBoxed: false)
                }

                emitHook(body, .PostCopy, target)
            }

            body.builder.store(.I64, state, 0, word)
            body.builder.store(.I64, state, ErrorOrigin, body.builder.constant(.I64, 0))
        }
        else
        {
            var source = value
            if value.kind != .Place
            {
                source = body.addStorage(value.type)
                body.store(source, value)
            }

            let target = place
            discard callLibrary(body, "keepError", [target, Operand.value(Native.Any, body.addressOf(source), word)], node)
            if isMaking
            {
                closeMessages(body, mark, target, node)
            }
        }
    }

    leaveFailed(body, state)
}

// Leaves with a copy of the error that a record of the runtime holds, as its function does through the context.
func failWithRecord(body: *Body, valueNode, node: NodeId)->Operand
{
    let program = body.program
    let record  = evaluateValue(body, valueNode)
    if record.isError() or not canPropagate(body)
    {
        return Operand.error()
    }

    body.failures += 1
    let error = callLibrary(body, "__errorOfRecord", [Operand.value(record.type, body.scalar(record))], node)
    let state = outerState(body)
    discard callLibrary(body, "keepError", [Operand.value(program.types.pointerTo(errorType(program)), state), error], node)
    leaveFailed(body, state)
    return Operand.nothing()
}

// Returns which words of an error value of type `type` are the address of a string, one bit each.
private func textsOf(program: *const Program, type: TypeId, offset: u64)->u64
{
    let record = program.types.get(type)
    if offset >= ErrorCapacity
    {
        return 0
    }

    var result = 0_u64
    switch record.kind
    {
    case .String:
        result = 1_u64 << cast(u32, offset / 8)

    case .Array:
        for i in Math.min(record.count, ErrorCapacity)
        {
            result |= textsOf(program, record.element, offset + i * program.types.sizeOf(record.element))
        }

    case .Struct, .Record:
        let layout = program.types.structOf(type)
        for i in layout.fieldCount
        {
            let field = ref program.types.fields[layout.firstField + i]
            result |= textsOf(program, field.type, offset + field.offset)
        }

    default:
        break
    }

    return result
}

// Writes the function that tells which words of an error are texts, once every type is known.
func lowerTexts(program: *Program, index: u32)
{
    let info    = deref program.function(index)
    var body    = Body.forConstants(program, info.unit, info.container)
    let builder = ref body.builder
    builder.start("Swag.textsOf", .I64)
    let kind = builder.newValue(.I64)
    builder.target.paramCount = 1
    var keys: Array!{u64}
    for key in program.infos.order where key < ReadOnlyKey and
                                         program.types.sizeOf(cast(u32, key)) <= ErrorCapacity and
                                         textsOf(program, cast(u32, key), 0) != 0
    {
        keys.add(key)
    }

    keys.sort(func|program|(a, b) => rankOf(program, a) <=> rankOf(program, b))
    for key, i in keys where i == 0 or keys[i - 1] != key
    {
        let type  = cast(u32, key)
        let texts = textsOf(program, type, 0)
        let found = builder.addBlock()
        let next  = builder.addBlock()
        builder.branch(builder.compare(.Eq, .I64, kind, builder.compute(.GlobalAddress, .I64, imm: describe(program, type))), found, next)
        builder.begin(found)
        builder.leave(builder.constant(.I64, texts))
        builder.begin(next)
    }

    // The error can come from another program of the process.
    builder.leave(program.meetsOthers ? builder.call(.Call, .I64, runtimeEntry(program, OtherNames[1]), [kind]) : builder.constant(.I64, 0))
    builder.finish()
    deref ref program.module.functions[info.target] = #move builder.target
    program.function(index).bodyState = .Done
}

// Returns the type that holds an error in flight, which is `Swag.Error` without the sources of the runtime.
private func errorType(program: *Program)->TypeId => libraryType(program, program.hasRuntime ? "__Failure" : "Error")

// Returns the type of the place that an error leaves in, or `Invalid` when no code of the program has one.
func knownErrorType(program: *Program)->TypeId
    where ends program.names
{
    let known = ref program.symbols[librarySymbol(program, program.hasRuntime ? "__Failure" : "Error")]
    return known.state == .Done ? known.type : Native.Invalid
}

// Returns a type the compiler declares in the `Swag` namespace.
func libraryType(program: *Program, name: string)->TypeId
{
    let id = librarySymbol(program, name)
    resolveSymbol(program, id)
    completeType(program, program.symbols[id].type)
    return program.symbols[id].type
}

// Calls a function the compiler declares in the `Swag` namespace.
func callLibrary(body: *Body, name: string, values: [..] const Operand, node: NodeId)->Operand
{
    let program = body.program
    let index   = program.symbols[librarySymbol(program, name)].index
    resolveSignature(program, index)
    return emitCall(body, .Call, targetOf(program, index), values, program.function(index).returnType, {}, node)
}

// ------------------------------------------------------------------------------------------------
// Handling

// Evaluates `try`, `catch`, `expect` or `assume` applied to an expression.
func evaluateGuarded(body: *Body, node: NodeId, expected: TypeId)->Operand
{
    let tree        = body.tree()
    let isDiscarded = body.isDiscarding
    body.isDiscarding = false
    var guard = Guard{
        word: body.operatorOf(node),
        operand: tree.child(node, Slot.ErrorManagementExpr.Value),
        capture: tree.child(node, Slot.ErrorManagementExpr.Capture),
        handler: tree.child(node, Slot.ErrorManagementExpr.Handler),
        name: tree.child(node, Slot.ErrorManagementExpr.ErrorName)}
    let exits = isFallbackExit(tree.kindOf(guard.handler))
    if exits and body.function == NoValue
    {
        return body.reject(.SemaErrOrelseExitOutsideBody, guard.handler)
    }

    if isDiscarded and guard.word == .KwdCatch and tree.kindOf(guard.operand) == .StructLiteral
    {
        // Braces can hold the only expression of a `catch` without a value.
        let list = tree.childList(guard.operand, Slot.StructLiteral.Children)
        guard.operand = list.count == 1 and tree.kindOf(list[0]) != .NamedArgument ? list[0] : guard.operand
    }

    if guard.word == .KwdTry
    {
        warnRedundantTry(body, node)
        return evaluateTry(body, guard, node, expected)
    }

    let builder  = ref body.builder
    let facts    = saveFacts(body)
    let failures = body.failures
    let onFail   = builder.addBlock()
    let after    = builder.addBlock()

    // An error that is caught holds a copy of its texts: the messages made on the way to it serve nothing then.
    let program  = body.program
    let isMaking = guard.word == .KwdCatch and makesMessages(program)
    let messages = isMaking ? markMessages(body, node) : MessageMark{}
    let state    = enterGuard(body, guard, onFail)
    let accepted = body.acceptsFailure
    let assumed  = body.isAssuming
    body.acceptsFailure = true
    body.isAssuming     = guard.word == .KwdAssume

    // A failure leaves nothing in the place of the result, which the fallback can then fill.
    let isFallback = guard.handler != 0 and not exits and tree.kindOf(guard.handler) != .EmbeddedBlock
    let started    = body.defers.count
    let firstCode  = builder.target.code.count
    body.destination.flags |= isFallback and body.destination.kind == .Place ? .Loose : .Zero
    var value = evaluate(body, guard.operand, expected)
    body.destination = {}
    if value.isValue()
    {
        value = body.detach(settle(body, value, guard.operand))
    }
    else if value.kind != .Nothing and not value.isError()
    {
        value = rejectNonValue(body, value, guard.operand)
    }

    body.acceptsFailure = accepted
    body.isAssuming     = assumed
    let target = body.errors.back()
    body.errors.removeBack()
    let hasFailure = body.failures != failures
    body.failures = failures
    var isWrong   = value.isError()
    let isAssumed = guard.word == .KwdAssume and tree.kindOf(insideParens(tree, guard.operand)) == .CastExpr
    if not isWrong and not hasFailure and not isAssumed
    {
        body.report(.SemaErrErrorMgmtOperandNotFallible, node, {"tok", body.program.tokenText(body.unit, tree.node(node).token)})
        isWrong = true
    }

    var result = value
    if isFallback and value.isValue()
    {
        if value.flags & .Owned
        {
            release(body, value)
        }
        else
        {
            result = newResult(body, value.type)
            discard give(body, result, value, guard.operand)
        }
    }

    // What the operand built only exists where it did not fail. The result of a fallback can refer to it.
    var onSuccess: Array!{Deferred}
    if isFallback and value.isValue()
    {
        onSuccess = takeTemporaries(body, started)
    }
    else if isFallback or isDiscarded or not value.isValue()
    {
        finishTemporaries(body, started)
    }

    if not body.isAggregate(value.type)
    {
        endStatements(body, started)
    }

    let built      = setAside(body, started)
    let successEnd = isFallback ? builder.addBlock() : after
    let passed     = beginFailure(body, target, successEnd, onFail, ref facts, guard.operand)
    if guard.word != .KwdCatch
    {
        stopWithError(body, state, node)
        restoreFacts(body, ref passed)
        builder.begin(after)
        body.defers.add(built.toSlice())
        return isWrong ? Operand.error() : value
    }

    var onFailure: Array!{Deferred}
    if isMaking
    {
        closeMessages(body, messages, Operand.value(body.program.types.pointerTo(errorType(body.program)), state), node)
    }

    let mark = openScope(body)
    let held = holdCaught(body, ref guard, target, state)

    if isFallback
    {
        if value.kind == .Nothing and not isWrong
        {
            body.report(.SemaErrCatchFallbackWithoutResult, guard.handler)
            isWrong = true
        }

        if result.kind == .Place and not isWrong
        {
            // This path does not run the instruction that computed the address in the other one.
            builder.repeatAddress(result.first, firstCode)
            body.destination       = result
            body.destination.flags = .Temporary
        }

        var other = evaluateGiven(body, guard.handler, value.isValue() ? value.type : 0)
        body.destination = {}
        other   = isWrong ? other : convert(body, other, value.type, guard.handler)
        isWrong = isWrong or other.isError()
        if not isWrong
        {
            discard give(body, result, other, guard.handler)
        }

        onFailure = takeTemporaries(body, mark.defers)
    }
    else if guard.handler != 0
    {
        lowerHandler(body, guard.handler, held)
        if value.isValue() and not builder.isDead and not isDiscarded and not isWrong
        {
            body.report(.SemaErrCatchHandlerNeedsExit, guard.handler)
            isWrong = true
        }
    }
    else if value.isValue() and not isDiscarded and not isWrong
    {
        discard body.rejectToken(.SemaErrCatchValueNeedsFallback, node, {"type", body.program.typeName(value.type)})
        isWrong = true
    }

    closeScope(body, mark)
    if isFallback
    {
        joinTemporaries(body, ref onSuccess, ref onFailure, successEnd, builder.addBlock())
    }

    joinPaths(body, after, passed)
    body.defers.add(built.toSlice())
    return isWrong ? Operand.error() : isFallback and value.isValue() ? own(body, result) : result
}

// Runs the `defer` statements of the mixins met since there were `count` entries to run, which end with the
// statement that handles their failure. What the same mixins declare ends too.
private func endStatements(body: *Body, count: u64)
{
    var hasStatement = false
    for i in count until body.defers.count
    {
        hasStatement = hasStatement or body.defers[i].kind == .Statement
    }

    if not hasStatement
    {
        return
    }

    runDefers(body, count, true)
    for i in count until body.defers.count where body.defers[i].local != 0
    {
        body.locals[body.defers[i].local - 1].name = 0
    }

    body.defers.resize(count)
}

private func evaluateTry(body: *Body, guard: Guard, node: NodeId, expected: TypeId)->Operand
{
    let failures = body.failures
    let accepted = body.acceptsFailure
    let assumed  = body.isAssuming
    body.acceptsFailure = true
    body.isAssuming     = false
    let value = evaluate(body, guard.operand, expected)
    body.acceptsFailure = accepted
    body.isAssuming     = assumed
    return checkTry(body, value.isError(), failures, node) ? value : Operand.error()
}

// Checks that something fails in a `try`, and that the error can go further.
private func checkTry(body: *Body, isWrong: bool, failures: u64, node: NodeId)->bool
{
    if isWrong
    {
        return false
    }

    if not canPropagate(body)
    {
        discard rejectOutside(body, .SemaErrTryOutsideFallibleContext, node)
        return false
    }

    if body.failures == failures
    {
        body.report(.SemaErrErrorMgmtOperandNotFallible, node, {"tok", "try"})
        return false
    }

    return true
}

// Lowers `try`, `catch`, `expect` or `assume` applied to a block or to a call as a statement.
func lowerGuarded(body: *Body, node: NodeId)
{
    let tree  = body.tree()
    let guard = Guard{
        word: body.operatorOf(node),
        operand: tree.child(node, Slot.ErrorManagementStmt.Body),
        capture: tree.child(node, Slot.ErrorManagementStmt.Capture),
        handler: tree.child(node, Slot.ErrorManagementStmt.Handler),
        name: tree.child(node, Slot.ErrorManagementStmt.ErrorName)}
    let program   = body.program
    let builder   = ref body.builder
    let isTry     = guard.word == .KwdTry
    let failures  = body.failures
    let hadErrors = program.errors
    let accepted  = body.acceptsFailure
    let assumed   = body.isAssuming
    let facts     = saveFacts(body)
    let onFail    = isTry ? 0_u32 : builder.addBlock()
    let after     = isTry ? 0_u32 : builder.addBlock()

    // An error that is caught holds a copy of its texts: the messages made on the way to it serve nothing then.
    let isMaking = guard.word == .KwdCatch and makesMessages(program)
    let messages = isMaking ? markMessages(body, node) : MessageMark{}
    let state    = isTry ? NoValue : enterGuard(body, guard, onFail)
    if isTry
    {
        warnRedundantTry(body, node)
    }

    // Each call of a block tells by itself that it can fail.
    body.acceptsFailure = tree.kindOf(guard.operand) != .EmbeddedBlock
    body.isAssuming     = body.acceptsFailure and guard.word == .KwdAssume
    if guard.word == .KwdExpect and not body.acceptsFailure
    {
        // Nothing follows a failure, so the names of the block are those of the one around.
        lowerList(body, tree.childList(guard.operand, Slot.EmbeddedBlock.Children))
    }
    else if body.acceptsFailure and not isTry
    {
        // What a mixin defers runs with the statement.
        let scoped = openScope(body)
        lowerStatement(body, guard.operand)
        closeScope(body, scoped)
    }
    else
    {
        lowerStatement(body, guard.operand)
    }

    body.acceptsFailure = accepted
    body.isAssuming     = assumed

    // What the operand proves is not known after it.
    forgetProofs(body, ref facts)
    if isTry
    {
        discard checkTry(body, program.errors != hadErrors, failures, node)
        return
    }

    let target = body.errors.back()
    body.errors.removeBack()
    if body.failures == failures and program.errors == hadErrors
    {
        body.report(.SemaErrErrorMgmtOperandNotFallible, node, {"tok", program.tokenText(body.unit, tree.node(node).token)})
    }

    body.failures = failures
    let isDead = builder.isDead
    let passed = beginFailure(body, target, after, onFail, ref facts, guard.operand)
    if guard.word != .KwdCatch
    {
        stopWithError(body, state, node)
        restoreFacts(body, ref passed)
        beginAfter(builder, after)
        return
    }

    if isMaking
    {
        closeMessages(body, messages, Operand.value(body.program.types.pointerTo(errorType(body.program)), state), node)
    }

    let mark = openScope(body)
    let held = holdCaught(body, ref guard, target, state)

    lowerHandler(body, guard.handler, held)
    closeScope(body, mark)
    if isDead
    {
        beginAfter(builder, after)
        return
    }

    joinPaths(body, after, passed)
}

// Writes the statement that runs with an error.
private func lowerHandler(body: *Body, handler: NodeId, state: IrValue)
{
    let outer = body.caught
    body.caught = state
    lowerStatement(body, handler)
    body.caught = outer
}

// Goes on after a handler, with what is known on both paths.
private func joinPaths(body: *Body, after: u32, passed: FactSet)
{
    if body.builder.isDead
    {
        restoreFacts(body, ref passed)
    }
    else
    {
        mergeFacts(body, ref passed)
    }

    beginAfter(ref body.builder, after)
}

// Makes the next failures go to `onFail`, and returns the address of their error.
private func enterGuard(body: *Body, guard: Guard, onFail: u32)->IrValue
{
    let program = body.program
    var keeper  = NoValue
    if guard.name != NoToken
    {
        checkNewName(body, guard.name)
    }

    if guard.capture != 0
    {
        let owner = evaluateValue(body, guard.capture)
        if owner.kind == .Place and
           owner.flags & .Mutable and
           program.types.plainOf(owner.type) == errorType(program)
        {
            keeper = body.addressOf(owner)
        }
        else if not owner.isError()
        {
            body.report(.SemaErrCatchOwnerNotErrorVariable, guard.capture, {"type", program.typeName(owner.type)})
        }
    }

    let state = newErrorState(body)
    body.errors.add({
        state: state,
        keeper: keeper,
        onFail: onFail,
        defers: body.defers.count,
        isAssumed: guard.word == .KwdAssume and not body.has(.Assume)})
    return state
}

// Keeps the caught error for its handler, under the name that the guard gives it, and returns it.
private func holdCaught(body: *Body, guard: *const Guard, target: ErrorTarget, state: IrValue)->IrValue
{
    let held = keepCaught(body, target, true)
    bindError(body, guard.name, held, held == state)
    if guard.name != NoToken and guard.capture == 0
    {
        nameState(body, held, guard.name)
    }

    return held
}

// Ends the code of a guard that did not fail, which goes to `after`, and begins the one that runs when it did. Returns what the first one
// knows, while the second one only knows `facts`, which were known before the operand.
private func beginFailure(body: *Body, target: ErrorTarget, after, onFail: u32, facts: *const FactSet, operand: NodeId)->FactSet
{
    discard keepCaught(body, target, false)
    body.builder.jump(after)
    let passed = saveFacts(body)
    restoreFacts(body, facts)
    forgetChanged(body, operand)
    body.builder.begin(onFail)
    return passed
}

// Gives the variable that `into` names the error of a guard that just ended, or none without a failure.
private func keepCaught(body: *Body, target: ErrorTarget, isFailed: bool)->IrValue
{
    if target.keeper == NoValue
    {
        return target.state
    }

    if not body.builder.isDead
    {
        let type  = body.program.types.pointerTo(errorType(body.program))
        let owner = Operand.value(type, target.keeper)
        discard isFailed
                ? callLibrary(body, "replaceError", [owner, Operand.value(type, target.state)], 0)
                : callLibrary(body, "dropError", [owner], 0)
        markChange(body, .Error, Operand.place(errorType(body.program), target.keeper), "catch")
    }

    return target.keeper
}

// Reports `as name` when `name` is a variable, which was probably meant to keep the error.
private func checkNewName(body: *Body, token: TokenId)
{
    let program = body.program
    let name    = program.nameOf(body.unit, token)
    let local   = body.findLocal(name)
    let symbol  = local != 0 ? 0_u32 : findSymbol(body, name)
    if local == 0 and (symbol == 0 or program.symbols[symbol].kind != .Global)
    {
        return
    }

    program.reportToken(body.unit, .SemaErrCatchAsNamesVariable, token, {"tok", program.names.get(name)})
    let unit  = local != 0 ? body.locals[local - 1].source : program.symbols[symbol].unit
    let other = local != 0 ? body.locals[local - 1].token : program.symbols[symbol].token
    program.reportToken(unit, .SemaNoteOtherDefinition, other, {"tok", program.names.get(name)})
}

// Declares the name a handler gives to its error.
private func bindError(body: *Body, token: TokenId, state: IrValue, isOwn: bool)
{
    if isOwn
    {
        // The error ends with what handles it.
        body.declareLocal(0, NoToken, Operand.place(errorType(body.program), state)).isUsed = true
        ownLocal(body)
    }

    if token == NoToken
    {
        return
    }

    let value = caughtValue(body, state)

    // One that names a variable was already reported.
    let name    = body.program.nameOf(body.unit, token)
    let isKnown = body.findLocal(name) != 0
    body.declareLocal(name, token, value).isUsed = isKnown
}

// Returns the error held at `state`.
func caughtValue(body: *Body, state: IrValue)->Operand
{
    let builder = ref body.builder
    let owner   = Operand.value(body.program.types.pointerTo(errorType(body.program)), state)
    discard callLibrary(body, "settleError", [owner], 0)
    let address = builder.addressAt(state, ErrorContent)
    var result  = Operand.value(Native.Any, address, builder.load(.I64, state))
    result.flags = .Let
    return result
}

// ------------------------------------------------------------------------------------------------
// Values whose type is known at run time

// Added to the key of a view that finds a null value for the `null` of another program.
private const NullViewKey = 0x8000_0000_u32

// Finds where a dynamic value holds a value of type `type`: the address is null when it has none, or when
// `isWritable` asks for one that can be written and this one cannot.
//
// The one that looks for an interface writes it at the address `view`, and returns whether it did. With `isNull`,
// it finds a null value for the `null` of another program too.
private func viewOf(body: *Body, value: Operand, type: TypeId, isWritable = false, view: IrValue = NoValue, isNull = false)->IrValue
{
    let program = body.program
    let key     = type * 2 + (isWritable ? 1_u32 : 0_u32) + (isNull ? NullViewKey : 0_u32)
    var index: u32
    let known   = program.views.tryFind(key)
    if known != null
    {
        index = known.value
    }
    else
    {
        index = addFunction(program, {
            kind: .View,
            signatureState: .Done,
            isWritable: isWritable,
            container: RootSymbol,
            receiver: type})
        program.views.add(key, index)
        if program.isLoaded
        {
            meetOthers(program)
        }

        if program.meetsOthers
        {
            discard describe(program, type)
        }
    }

    let parts  = body.pair(value)
    let target = program.function(index).target
    return view == NoValue
           ? body.builder.call(.Call, .I64, target, [parts.first, parts.second])
           : body.builder.call(.Call, .I64, target, [parts.first, parts.second, view])
}

// Returns whether a type is an interface that objects implement, and not a strict alias of one: only a value
// stored with this alias has it.
private func isPlainInterface(types: *const TypeTable, type: TypeId)->bool
{
    let record = types.get(type)
    return record.kind == .Interface and record.strict == 0
}

// Views a dynamic value as the strict name of an address or of an interface: it holds a value of this type, or
// one that the type behind the name can show.
private func castStrict(body: *Body, value: Operand, type: TypeId, node: NodeId)->Operand
{
    let builder   = ref body.builder
    let types     = ref body.program.types
    let isWritten = not (types.get(type).flags & .Const)
    let result    = body.addStorage(type)
    let zero      = builder.constant(.I64, 0)
    let own       = builder.addBlock()
    let other     = builder.addBlock()
    let after     = builder.addBlock()
    let isMet     = builder.newValue(.I8)
    builder.copyTo(isMet, builder.constant(.I8, 1))
    let exact = viewOf(body, value, type, isWritten)
    builder.branch(builder.compare(.Ne, .I64, exact, zero), own, other)
    builder.begin(own)
    body.store(result, Operand.place(type, exact))
    builder.jump(after)
    builder.begin(other)
    var seen: Operand
    if types.kindOf(type) == .Interface
    {
        seen = viewInterface(body, value, types.plainOf(type), isWritten, node)
        builder.copyTo(isMet, builder.compare(.Ne, .I64, body.pair(seen).second, zero))
    }
    else
    {
        seen = Operand.value(type, viewOf(body, value, types.get(type).element, isWritten))
        builder.copyTo(isMet, builder.compare(.Ne, .I64, body.scalar(seen), zero))
    }

    seen.type = type
    body.store(result, seen)
    builder.jump(after)
    builder.begin(after)
    failCast(body, isMet, node)
    return body.detach(result)
}

// Finds the interface that a dynamic value implements, which is null when it does not.
//
// Nothing tells what object this makes an allocator of, so strict code trusts it, as when the struct is written.
private func viewInterface(body: *Body, value: Operand, type: TypeId, isWritable: bool, node: NodeId)->Operand
{
    let program = body.program
    markRawAllocator(body, type, node)
    discard loadReflection(program)
    let isConst = isWritable ? TypeFlags.Zero : TypeFlags.Const
    let place   = body.addStorage(program.types.withFlags(program.types.interfaceOf(type).type, .Maybe | isConst))
    body.store(place, Operand.constant(place.type, 0))
    discard viewOf(body, value, program.types.interfaceOf(type).type, isWritable, body.addressOf(place))
    return body.detach(place)
}

// Finds where a value of type `type` holds one of type `goal`.
private func findInside(program: *Program, type, goal: TypeId, offset: *u64)->bool
{
    completeType(program, type)
    let types = ref program.types
    return types.withoutFlags(type, .Maybe) == types.withoutFlags(goal, .Maybe) or findBase(program, type, goal, offset)
}

// Tells how a dynamic value gives an interface.
private struct ViewTarget
{
    offset:    u64      // Where the value holds the object, or the pointer to it
    table:     u64      // Table of the object
    isPointer: bool     // It holds a pointer
}

// Finds how a value of type `type` gives the interface `goal`.
private func findShape(program: *Program, type, goal: TypeId, target: *ViewTarget)->bool
{
    completeType(program, type)
    let found = implementerOf(program, type, goal, AllLevels)
    var body  = Body.forConstants(program, 0, RootSymbol)
    let isMet = found.type != Native.Invalid and implementsNow(ref body, found.type, goal, 0)
    let table = isMet ? tableOf(program, found.type, goal, true) : 0_u64
    deref target = {offset: found.offset, table: table, isPointer: found.isPointer}
    return table != 0
}

// Looks for a type in the object of an interface that a dynamic value holds. `isInside` tells whether it holds one.
private func lookInside(program: *Program, body: *Body, index: u32, isInside, address, view: IrValue)
{
    let builder = ref body.builder
    let found   = builder.addBlock()
    let present = builder.addBlock()
    let next    = builder.addBlock()
    builder.branch(isInside, found, next)
    builder.begin(found)
    let table = builder.load(.I64, address, 8)
    builder.branch(builder.compare(.Ne, .I64, table, builder.constant(.I64, 0)), present, next)
    builder.begin(present)
    var values: Array!{IrValue}
    values.add(builder.load(.I64, address))
    values.add(builder.load(.I64, table))
    if view != NoValue
    {
        values.add(view)
    }

    builder.leave(builder.call(.Call, .I64, program.function(index).target, values.toSlice()))
    builder.begin(next)
}

// Looks inside every interface at once: the description of the type tells that it is one.
private func lookInsideInterfaces(program: *Program, body: *Body, index: u32, address, kind, view: IrValue)
{
    const Interface = cast(s64, cast(u8, Swag.TypeInfoKind.Interface))
    const ReadOnly  = cast(s64, cast(u32, Swag.TypeInfoFlags.Const))

    let info    = program.function(index)
    let builder = ref body.builder
    let known   = builder.addBlock()
    let next    = builder.addBlock()
    let zero    = builder.constant(.I64, 0)
    builder.branch(builder.compare(.Ne, .I64, kind, zero), known, next)
    builder.begin(known)
    var isInside = builder.compare(.Eq, .I8, builder.load(.I8, kind, #offsetof(Swag.TypeInfo.kind)), builder.constant(.I8, Interface))
    if info.isWritable
    {
        let flags = builder.compute(.And, .I32, builder.load(.I32, kind, #offsetof(Swag.TypeInfo.flags)), builder.constant(.I32, ReadOnly))
        isInside = builder.compute(.And, .I8, isInside, builder.compare(.Eq, .I32, flags, builder.constant(.I32, 0)))
    }

    lookInside(program, body, index, isInside, address, view)
    builder.jump(next)
    builder.begin(next)
}

// Places a described type among the others.
private struct RankedPlace
{
    rank:  u64     // What [[rankOf]] gives for it
    place: u32     // Its index in [[TypeInfoTable.order]]
}

// Writes the function that finds a value of a type in a dynamic one, once every type is known.
func lowerView(program: *Program, index: u32)
{
    let info    = deref program.function(index)
    let goal    = info.receiver
    let types   = ref program.types
    var body    = Body.forConstants(program, info.unit, info.container)
    let name    = Format.toString("%.is", program.typeName(goal).toString())
    let builder = ref body.builder
    builder.start(name.toString(), .I64)
    let address = builder.newValue(.I64)
    let kind    = builder.newValue(.I64)
    let isShape = isPlainInterface(types, goal)
    var candidates: Array!{u32}
    let view    = isShape ? builder.newValue(.I64) : NoValue
    builder.target.paramCount = isShape ? 3 : 2
    lookInsideInterfaces(program, ref body, index, address, kind, view)
    if not isShape
    {
        candidates = program.viewed.placesOf(program, goal)
    }
    else
    {
        for key, i in program.infos.order
        {
            let type   = cast #wrap (u32, key)
            let record = deref types.get(type)
            var made: ViewTarget
            if record.kind == .Interface or
               findShape(program, type, goal, ref made) or
               record.kind == .Pointer and
               record.element != Native.Invalid and
               findShape(program, record.element, goal, ref made)
            {
                candidates.add(cast(u32, i))
            }
        }
    }

    var ranks: Array!{RankedPlace}
    ranks.reserve(candidates.count)
    for i in candidates
    {
        ranks.add({rankOf(program, program.infos.order[i]), i})
    }

    ranks.sort(func(a, b) => a.rank <=> b.rank)
    var last = Swag.U64.Max
    for ref candidate in ranks
    {
        // A type comes again once its description is complete.
        let key = program.infos.order[candidate.place]
        if key == last
        {
            continue
        }

        last = key
        let type       = cast #wrap (u32, key)
        let record     = deref types.get(type)
        let isReadOnly = key >= ReadOnlyKey
        var offset     = 0_u64

        // A strict alias hides what it stands for, except when it can be null.
        let isSame   = types.withoutFlags(type, .Maybe) == types.withoutFlags(goal, .Maybe)
        let isOpaque = record.strict != 0 and (isSame or not (record.flags & .Maybe))
        if record.kind == .Interface and not isOpaque
        {
            // The description of a strict alias tells that it is an alias.
            if record.strict != 0 and (not info.isWritable or not (record.flags & .Const))
            {
                let given = unwrap program.infos.offsets.tryFind(key)
                let same  = builder.compare(.Eq, .I64, kind, builder.compute(.GlobalAddress, .I64, imm: given.value))
                lookInside(program, ref body, index, same, address, view)
            }

            continue
        }

        // Pointers stand for what they point at.
        var made: ViewTarget
        let isPointer = record.kind == .Pointer and record.strict == 0 and record.element != Native.Invalid
        let isDirect  = isShape ? record.strict == 0 and findShape(program, type, goal, ref made) : findInside(program, type, goal, ref offset)
        let isLink    = not isDirect and
                        isPointer and
                        (isShape ? findShape(program, record.element, goal, ref made) : findInside(program, record.element, goal, ref offset))
        if not isDirect and not isLink or info.isWritable and (isDirect and isReadOnly or isLink and record.flags & .Const)
        {
            continue
        }

        let found = builder.addBlock()
        let next  = builder.addBlock()
        let given = unwrap program.infos.offsets.tryFind(key)
        builder.branch(builder.compare(.Eq, .I64, kind, builder.compute(.GlobalAddress, .I64, imm: given.value)), found, next)
        builder.begin(found)
        var result = address
        if isLink or record.flags & .Maybe and not types.allowsNull(goal)
        {
            // A null address holds nothing.
            let isHeld  = record.kind == .Interface
            let first   = builder.load(.I64, address, isHeld ? 8_u64 : 0_u64)
            let isNull  = builder.compare(.Eq, .I64, first, builder.constant(.I64, 0))
            let missing = builder.addBlock()
            let present = builder.addBlock()
            builder.branch(isNull, missing, present)
            builder.begin(missing)
            builder.leave(builder.constant(.I64, 0))
            builder.begin(present)
            result = isLink ? first : address
        }

        if isShape
        {
            let object = made.isPointer ? builder.load(.I64, result, made.offset) : builder.addressAt(result, made.offset)
            builder.store(.I64, view, 0, object)
            builder.store(.I64, view, 8, builder.compute(.GlobalAddress, .I64, imm: made.table))
            builder.leave(builder.constant(.I64, 1))
        }
        else
        {
            builder.leave(builder.addressAt(result, offset))
        }

        builder.begin(next)
    }

    if program.meetsOthers
    {
        // The value can come from another program of the process.
        let zero  = builder.constant(.I64, 0)
        let nulls = program.views.tryFind(goal * 2 + NullViewKey)
        if nulls != null and nulls.value == index
        {
            let given = Operand.value(types.withFlags(infoPointer(program), .Maybe), kind)
            let same  = compareInfos(ref body, given, Operand{kind: .Data, type: infoPointer(program), bits: describe(program, Native.Null)})
            let found = builder.addBlock()
            let next  = builder.addBlock()
            builder.branch(body.scalar(same), found, next)
            builder.begin(found)
            builder.leave(builder.compute(.GlobalAddress, .I64, imm: program.addData(8, 8)))
            builder.begin(next)
        }

        let target = builder.compute(.GlobalAddress, .I64, imm: describe(program, goal))
        let writes = builder.constant(.I8, info.isWritable ? 0_u64 : 1_u64)
        let found  = builder.call(.Call, .I64, runtimeEntry(program, OtherNames[0]), [kind, address, target, isShape ? view : zero, writes])
        if isShape
        {
            // The runtime only returns the object.
            builder.store(.I64, view, 0, found)
        }

        builder.leave(isShape ? builder.compute(.ExtendU, .I64, builder.compare(.Ne, .I64, builder.load(.I64, view, 8), zero)) : found)
    }
    else
    {
        builder.leave(builder.constant(.I64, 0))
    }

    builder.finish()
    deref ref program.module.functions[info.target] = #move builder.target
    program.function(index).bodyState = .Done
}

// Evaluates `value is Type`.
func evaluateIs(body: *Body, node: NodeId)->Operand
{
    let value = lowerTypeTest(body, node)
    return value.isError() or value.type == Native.Bool ? value : testNonZero(body, value)
}

// Tests the type of a dynamic value, and returns the address of the value it holds, which can be
// null, or a `bool` when the answer is known.
//
// `isBound` tells that a name is given to this address, which can write the value unless it is `const`.
func lowerTypeTest(body: *Body, node: NodeId, isBound = false)->Operand
{
    let program = body.program
    let tree    = body.tree()
    let left    = tree.child(node, Slot.IsTypeExpr.Value)
    var value   = evaluate(body, left)
    if tree.kindOf(tree.child(node, Slot.IsTypeExpr.Type)) == .AutoMemberAccessExpr
    {
        return testCase(body, node, value)
    }

    let right   = tree.child(node, Slot.IsTypeExpr.Type)
    let goal    = targetInfo(body, right)
    var type    = typeOfInfo(program, goal)
    let isPlain = body.kindOf(value.type) == .Pointer and program.types.kindOf(body.typeOf(value.type).element) != .Struct
    if goal.isValue() and (type == Native.Invalid or value.isValue() and isPlain)
    {
        return value.isError() ? value : testRuntime(body, value, goal, node)
    }

    type = goal.kind == .Nothing ? resolveType(body, right) : type
    if value.isError() or type == Native.Invalid
    {
        return Operand.error()
    }

    completeType(program, type)
    if body.kindOf(type) == .Pointer
    {
        value = pointAt(body, value)
    }

    if value.kind == .Type
    {
        completeType(program, value.type)
        return Operand.boolean(isCompatible(body, value.type, type, node) or isDescribedAs(program, value.type, type))
    }

    if not value.isValue()
    {
        return rejectNonValue(body, value, left)
    }

    body.locate(node)
    if isInfoPointer(program, value.type) and
       not isInfoPointer(program, type) and
       (program.types.kindOf(type) != .Struct or not isInfoStruct(program, type))
    {
        let known = typeOfInfo(program, value)
        return known != Native.Invalid
               ? Operand.boolean(isCompatible(body, known, type, node))
               : testInfo(body, value, Operand.data(infoPointer(program), describe(program, type)), node)
    }

    let fixed = fixedView(body, value, type, node)
    if fixed.kind != .Nothing
    {
        return fixed
    }

    var held = value
    if isDynamicPointer(program, value.type)
    {
        let near = nearPart(body, value, type, node)
        if near.kind != .Nothing
        {
            return near
        }

        held = boxWhole(body, value, node)
    }
    else if body.kindOf(value.type) == .Interface
    {
        held = boxObject(body, value)
    }
    else if body.kindOf(value.type) != .Any
    {
        return body.reject(.SemaErrCannotCast, left, {"type", program.typeName(value.type)}, {"requested-type", program.typeName(type)})
    }

    // A pointer to a description is looked for as what it points at.
    let record = deref body.typeOf(type)
    let isInfo = isDynamicPointer(program, value.type) and isDynamicPointer(program, type) and record.strict == 0
    return testDynamic(body, held, isInfo ? record.element : type, isBound, node)
}

// Tells whether a value has a type that only a description names.
private func testRuntime(body: *Body, value, goal: Operand, node: NodeId)->Operand
{
    let program = body.program
    body.locate(node)
    if value.kind == .Type or isInfoPointer(program, value.type)
    {
        return testInfo(body, valueOfType(body, value), goal, node)
    }

    let record = deref body.typeOf(value.type)
    let isLink = record.kind == .Pointer and record.strict == 0 and record.element != Native.Void
    if value.isValue() and (record.kind == .Any or isDynamicPointer(program, value.type))
    {
        return testInfo(body, record.kind == .Any ? value : boxWhole(body, value, node), goal, node)
    }

    if not value.isValue() or not isLink
    {
        return body.unsupported(node, "a type known at run time as the target of 'is' for this value")
    }

    let held  = body.detach(value)
    let known = Operand.data(infoPointer(program), describe(program, record.element))
    let isMet = body.scalar(testInfo(body, known, goal, node))
    let isSet = body.builder.compare(.Ne, .I64, body.scalar(held), body.builder.constant(.I64, 0))
    return Operand.value(Native.Bool, body.builder.compute(.And, .I8, isMet, isSet))
}

// Looks for a part of a struct whose type is known, which can be behind the pointers that it lends. Returns
// nothing when it has none, or when its type is only known at run time.
private func fixedView(body: *Body, value: Operand, type: TypeId, node: NodeId)->Operand
{
    let program = body.program
    let record  = deref body.typeOf(value.type)
    if record.kind != .Pointer or
       record.strict != 0 or
       program.types.kindOf(record.element) != .Struct or
       isInfoPointer(program, value.type)
    {
        return Operand.nothing()
    }

    var path: ViewPath
    let isShape = isPlainInterface(ref program.types, type)
    if isShape and not isDynamicPointer(program, value.type) and not (record.flags & .Maybe)
    {
        return implementsNow(body, value.type, program.types.interfaceOf(type).type, node)
               ? convert(body, value, program.types.withFlags(type, .Maybe), node)
               : Operand.boolean(false)
    }

    if isShape or program.types.kindOf(type) != .Struct
    {
        return Operand.nothing()
    }

    let isFound = findThrough(program, record.element, type, ref path)
    if not isFound and not isDynamicPointer(program, value.type)
    {
        return body.reject(.SemaErrDowncastDynamic, body.tree().child(node, Slot.IsTypeExpr.Value), {"type", program.typeName(record.element)})
    }

    if not isFound or path.offsets.count == 1 and isDynamicPointer(program, value.type)
    {
        return Operand.nothing()
    }

    // A part that can only be read is seen all the same.
    let isConst = path.isConst ? TypeFlags.Const : record.flags & .Const
    return Operand.value(program.types.pointerTo(type, .Maybe | isConst), followPath(body, body.scalar(value), ref path))
}

// Looks for a type around the part that a pointer names, or inside it: they come before the other parts of the
// whole. Returns the address, which can be null, or nothing when this type is related to neither.
func nearPart(body: *Body, value: Operand, type: TypeId, node: NodeId)->Operand
{
    let program = body.program
    let source  = body.typeOf(value.type).element
    var offset  = 0_u64
    if isInfoPointer(program, value.type) or program.types.kindOf(type) != .Struct
    {
        return Operand.nothing()
    }

    let isConst = body.typeOf(value.type).flags & .Const
    let result  = program.types.pointerTo(type, .Maybe | isConst)
    if findBase(program, type, source, ref offset)
    {
        return Operand.value(result, ownerOf(body, value, type, node))
    }

    return type == source or findBase(program, source, type, ref offset)
           ? convert(body, value, result, node)
           : Operand.nothing()
}

// Finds whether a dynamic value holds a value of type `type`, and returns the address of this value, which
// can be null.
func testDynamic(body: *Body, value: Operand, type: TypeId, isBound: bool, node: NodeId)->Operand
{
    let isConst = body.typeOf(value.type).flags & .Const
    if isPlainInterface(ref body.program.types, type)
    {
        return viewInterface(body, value, type, isConst == .Zero, node)
    }

    let types   = ref body.program.types
    let result  = types.pointerTo(type, .Maybe | isConst)
    let address = viewOf(body, value, type, isBound and isConst == .Zero)
    if types.kindOf(type) != .Interface or isBound
    {
        return Operand.value(result, address)
    }

    // The strict name of an interface is also met by what implements the interface.
    let builder = ref body.builder
    let zero    = builder.constant(.I64, 0)
    let seen    = viewInterface(body, value, types.plainOf(type), isConst == .Zero, node)
    let isOwn   = builder.compare(.Ne, .I64, address, zero)
    return Operand.value(Native.Bool, builder.compute(.Or, .I8, isOwn, builder.compare(.Ne, .I64, body.pair(seen).second, zero)))
}

// Converts a dynamic value to the type it is expected to have.
func castDynamic(body: *Body, value: Operand, type: TypeId, node: NodeId)->Operand
{
    let builder = ref body.builder
    let record  = deref body.typeOf(type)
    if not body.acceptsFailure and not body.propagates
    {
        return body.reject(.SemaErrFallibleCastRequiresHandler, node)
    }

    body.locate(node)
    if body.kindOf(value.type) != .Any and not isDynamicCast(body.program, value.type, type, value.isKnown())
    {
        // Only the presence is not known.
        let held = body.detach(value)
        failCast(body, body.scalar(testNonZero(body, held)), node)
        var present = held
        present.flags |= .Checked
        return convert(body, present, type, node, {role: .Explicit})
    }

    var path: ViewPath
    if goesThrough(body.program, value.type, type, ref path)
    {
        if body.typeOf(value.type).flags & .Const and not (record.flags & .Const)
        {
            return body.reject(.SemaErrCannotCastConst, node, {"type", body.program.typeName(value.type)}, {"requested-type", body.program.typeName(type)})
        }

        let held    = body.detach(value)
        let isShut  = path.isConst and not (record.flags & .Const)
        let address = isShut ? builder.constant(.I64, 0) : followPath(body, body.scalar(held), ref path)
        var isMet   = builder.compare(.Ne, .I64, address, builder.constant(.I64, 0))
        if record.flags & .Maybe
        {
            isMet = builder.compute(.Or, .I8, isMet, builder.compare(.Eq, .I64, body.scalar(held), builder.constant(.I64, 0)))
        }

        failCast(body, isMet, node)
        return Operand.value(type, address)
    }

    let kind   = body.kindOf(value.type)
    let isPart = kind == .Pointer and
                 record.kind == .Pointer and
                 record.strict == 0 and
                 not isInfoPointer(body.program, value.type)
    let held      = kind == .Any ? value : kind == .Interface ? boxObject(body, value) : boxWhole(body, value, node)
    let source    = deref body.typeOf(held.type)
    let isView    = record.kind == .Pointer and record.strict == 0
    let isShape   = isPlainInterface(ref body.program.types, type)
    let isWritten = (isView or
                     isShape or
                     record.kind == .BlockPointer or
                     record.kind == .Slice or
                     record.kind == .CString) and
                    not (record.flags & .Const)
    if isWritten and source.flags & .Const
    {
        return body.reject(.SemaErrCannotCastConst, node, {"type", body.program.typeName(value.type)}, {"requested-type", body.program.typeName(type)})
    }

    if kind == .Any and record.strict != 0 and (record.kind == .Pointer or record.kind == .Interface)
    {
        return castStrict(body, held, type, node)
    }

    if isShape
    {
        var found = viewInterface(body, held, type, isWritten, node)
        var isMet = builder.compare(.Ne, .I64, found.second, builder.constant(.I64, 0))
        if record.flags & .Maybe
        {
            isMet = builder.compute(.Or, .I8, isMet, builder.compare(.Eq, .I64, body.pair(held).second, builder.constant(.I64, 0)))
        }

        failCast(body, isMet, node)
        found.type = type
        return found
    }

    let goal = isView ? record.element : type
    if body.isAssuming and not body.has(.Assume) and kind == .Any and not isView
    {
        // Without its guard, the value is taken for one of this type.
        body.failures += 1
        return body.detach(Operand.place(type, body.pair(held).first))
    }

    let address = isPart ? ownerOf(body, value, goal, node) : viewOf(body, held, goal, isWritten)
    let zero    = builder.constant(.I64, 0)
    var isFound = builder.compare(.Ne, .I64, address, zero)
    if record.flags & .Maybe
    {
        if not isView
        {
            if value.isKnown() and value.kind == .Constant
            {
                return reportCast(body, .SemaErrCannotCast, value, type, node, {role: .Explicit})
            }

            // Nothing at all has no type, so it is no null of this one.
            failCast(body, isFound, node)
            return body.detach(Operand.place(type, address))
        }

        // Nothing at all, or a null address, gives null.
        let parts = body.pair(held)
        isFound = builder.compute(.Or, .I8, isFound, holdsNull(body, held, type, parts.first))
        for i in 2
        {
            // `null` itself is the value of any pointer that can be null.
            let info = builder.compute(.GlobalAddress, .I64, imm: describe(body.program, Native.Null, i != 0))
            isFound = builder.compute(.Or, .I8, isFound, builder.compare(.Eq, .I64, parts.second, info))
        }
    }

    failCast(body, isFound, node)
    return isView ? Operand.value(type, address) : body.detach(Operand.place(type, address))
}

// Returns whether a pointer names a part of another type behind a pointer that its target lends.
private func goesThrough(program: *Program, source, target: TypeId, path: *ViewPath)->bool
{
    let from   = deref program.types.get(source)
    let result = deref program.types.get(target)
    return from.kind == .Pointer and
           from.strict == 0 and
           result.kind == .Pointer and
           result.strict == 0 and
           program.types.kindOf(from.element) == .Struct and
           program.types.kindOf(result.element) == .Struct and
           not isInfoPointer(program, source) and
           findThrough(program, from.element, result.element, path) and
           path.offsets.count > 1
}

// Returns whether a pointer to a part of a struct can only become another one by looking at the whole.
//
// With `isKnown`, the whole is not another one than the type of the pointer tells.
func isDynamicCast(program: *Program, source, target: TypeId, isKnown = false)->bool
{
    var offset = 0_u64
    let from   = deref program.types.get(source)
    let result = deref program.types.get(target)
    if from.kind == .Interface
    {
        if result.kind != .Pointer
        {
            return result.kind == .Struct or result.kind == .Interface and result.index != from.index
        }

        // What starts the object is known.
        let base = interfaceBase(program, source)
        return result.element != Native.Void and
               result.element != base and
               (base == Native.Invalid or not findBase(program, base, result.element, ref offset))
    }

    if result.kind == .Interface and
       from.kind == .Pointer and
       program.types.kindOf(from.element) == .Struct
    {
        return implementerOf(program, from.element, program.types.interfaceOf(target).type, DirectLevels).type == Native.Invalid
    }

    var path: ViewPath
    if goesThrough(program, source, target, ref path)
    {
        return true
    }

    if not isDynamicPointer(program, source) or result.kind != .Pointer
    {
        return false
    }

    completeType(program, result.element)
    return from.element != result.element and
           program.types.kindOf(result.element) == .Struct and
           not findBase(program, from.element, result.element, ref offset) and
           (not isKnown or findBase(program, result.element, from.element, ref offset))
}

// Tells whether a dynamic value has no value, or holds a null pointer of type `type`.
private func holdsNull(body: *Body, value: Operand, type: TypeId, first: IrValue)->IrValue
{
    let builder = ref body.builder
    let result  = builder.compare(.Eq, .I64, first, builder.constant(.I64, 0))
    let present = builder.addBlock()
    let found   = builder.addBlock()
    let after   = builder.addBlock()
    let place   = viewOf(body, value, body.program.types.withFlags(type, .Maybe), isNull: true)
    builder.branch(result, after, present)
    builder.begin(present)
    builder.branch(builder.compare(.Ne, .I64, place, builder.constant(.I64, 0)), found, after)
    builder.begin(found)
    builder.copyTo(result, builder.compare(.Eq, .I8, builder.compare(.Eq, .I64, builder.load(.I64, place), builder.constant(.I64, 0)), builder.constant(.I8, 1)))
    builder.jump(after)
    builder.begin(after)
    return result
}

// Fails, or stops the program under `assume`, when a dynamic cast found nothing.
func failCast(body: *Body, isFound: IrValue, node: NodeId)
{
    let program = body.program
    let builder = ref body.builder
    body.failures += 1
    if body.isAssuming
    {
        if body.has(.Assume)
        {
            builder.trapWhen(builder.compare(.Eq, .I8, isFound, builder.constant(.I8, 0)), .InvalidCast)
        }
    }
    else
    {
        let failed = builder.addBlock()
        let passed = builder.addBlock()
        let state  = outerState(body)
        builder.branch(isFound, passed, failed)
        builder.begin(failed)
        discard callLibrary(body, "keepCastError", [Operand.value(program.types.pointerTo(errorType(program)), state)], node)
        leaveFailed(body, state)
        builder.begin(passed)
    }
}
