#global internal
#global namespace Semantic

using Core

// Number of variables that a function has room for at first.
private const FirstLocals = 8_u64

// Checks every source and writes the module, or as much of it as the errors allow.
func lowerProgram(program: *Program, first = 0_u32)
{
    for i in first until cast(u32, program.units.count)
    {
        if program.hasRuntime and i != 0
        {
            program.units[i].place = runtimeScope(program)
        }

        collectUnit(program, cast(u32, i), program.units[i].place)
    }

    if program.hasRuntime
    {
        flushPostponed(program)
        bindRuntime(program)
    }

    resolveAll(program)
    discard checkAttributes(program)
    if program.guardsTests
    {
        program.testGuard = addTestGuard(program)
    }

    if program.describesLinks
    {
        // The programs of the process share its state.
        meetOthers(program)
    }

    lowerNeeded(program)
    checkEntryPoints(program)
    if program.later.items.isEmpty()
    {
        program.forgetTokenNames()
    }

    checkSharedRuns(program)
    runAtBuild(program)
}

// Checks what the sources of the imported modules need whatever the program does with them.
func lowerImports(program: *Program)
    where ends program.names
{
    for i in program.units.count
    {
        collectUnit(program, cast(u32, i), program.units[i].place)
    }

    resolveAll(program)
    discard checkAttributes(program)
    lowerNeeded(program)
}

// Writes the functions that the code written so far needs, except those that can wait.
//
// It can be called again when something new is needed.
func lowerNeeded(program: *Program)
{
    // A body can declare other functions, which are added at the end, and use other variables.
    while program.lowered < program.functions.count or
          program.loweredNeeded < program.needed.count or
          completeWaiting(program) or
          checkAttributes(program) or
          judgeTests(program)
    {
        if program.canStop and Swag.isCancelled()
        {
            return
        }

        if program.lowered < program.functions.count
        {
            let index = cast(u32, program.lowered)
            program.lowered += 1
            if program.function(index).target != NoValue
            {
                lowerUnlessLater(program, index)
            }
        }

        if program.lowered < program.functions.count
        {
            continue
        }

        // Those before it can have been called since.
        while program.loweredNeeded < program.needed.count
        {
            program.loweredNeeded += 1
            lowerUnlessLater(program, program.needed[program.loweredNeeded - 1])
        }
    }

    // What looks for a type in others needs all of them.
    for j in program.functions.count
    {
        if program.functions[j].kind == .View
        {
            lowerView(program, cast(u32, j))
        }
    }

    if program.texts != 0
    {
        lowerTexts(program, program.texts - 1)
    }
}

private func lowerUnlessLater(program: *Program, index: u32)
{
    if program.function(index).kind != .View and not leaveForLater(program, index)
    {
        lowerFunction(program, index)
    }
}

private func checkEntryPoints(program: *Program)
{
    var known = NoValue
    for ref info, i in program.functions where info.kind == .Main
    {
        if known != NoValue
        {
            program.report(info.unit, .SemaErrAlreadyDefined, info.node, {"tok", "#main"})
            program.report(program.function(known).unit, .SemaNoteOtherDefinition, program.function(known).node, {"tok", "#main"})
        }

        known = cast(u32, i)
    }
}

// Writes the code of a function that something needs before the others.
func writeFunction(program: *Program, index: u32)
{
    let isView = program.function(index).kind == .View
    if not isView
    {
        lowerFunction(program, index)
    }

    if not isView and program.texts != index + 1 or program.function(index).written == versionOf(program)
    {
        return
    }

    let target = program.function(index).target
    let known  = #copy program.module.functions[target]
    if isView
    {
        lowerView(program, index)
    }
    else
    {
        lowerTexts(program, index)
    }

    // Few of the types that are met change it, and the code that calls it can stay as an evaluation optimized it.
    let info = program.function(index)
    info.written = versionOf(program)
    if info.version == 0 or not isSameCode(ref known, ref program.module.functions[target])
    {
        info.version = info.written
    }
}

// Returns whether two versions of a function without stack variables run the same instructions.
private func isSameCode(a, b: *const IrFunction)->bool
{
    if a.code.count != b.code.count or
       a.blocks.count != b.blocks.count or
       a.values.count != b.values.count or
       a.arguments.count != b.arguments.count or
       a.slots.count + b.slots.count != 0
    {
        return false
    }

    for ref inst, i in a.code
    {
        let other = ref b.code[i]
        if inst.op != other.op or
           inst.type != other.type or
           inst.dst != other.dst or
           inst.a != other.a or
           inst.b != other.b or
           inst.position != other.position or
           inst.detail != other.detail or
           inst.imm != other.imm
        {
            return false
        }
    }

    for ref block, i in a.blocks where block.first != b.blocks[i].first or block.count != b.blocks[i].count
    {
        return false
    }

    for type, i in a.values where type != b.values[i]
    {
        return false
    }

    for value, i in a.arguments where value != b.arguments[i]
    {
        return false
    }

    return true
}

// Returns a number that changes when a type is described or when a name is declared, and is never zero.
private func versionOf(program: *const Program)->u64 => (program.infos.order.count << 32) | program.symbols.count

// Returns whether a function looks for a type in all those that are described. It only compares their addresses.
func looksForTypes(program: *Program, index: u32)->bool => program.function(index).kind == .View or program.texts == index + 1

// Checks the body of a function and writes its code, once.
func lowerFunction(program: *Program, index: u32)
{
    resolveSignature(program, index)
    let info = deref program.function(index)
    if info.bodyState != .Waiting or
       info.kind == .Host or
       info.kind == .Foreign or
       info.kind == .Device or
       info.kind == .Prototype or
       info.kind == .Attribute or
       info.kind == .Group
    {
        return
    }

    if info.shared != 0
    {
        lowerFunction(program, info.shared - 1)
        let known = program.function(info.shared - 1)
        program.function(index).bodyState  = known.bodyState
        program.function(index).returnType = info.isInferred ? known.returnType : info.returnType
        return
    }

    if info.unit == 0 and program.names.get(program.symbols[info.symbol].name) == "textsOf"
    {
        program.texts = index + 1
        if program.isLoaded
        {
            meetOthers(program)
        }

        return
    }

    if info.kind == .Hook
    {
        lowerHook(program, index)
        return
    }

    if info.kind == .Equal
    {
        lowerEquality(program, index)
        return
    }

    if info.kind == .Fields
    {
        lowerFields(program, index)
        return
    }

    if info.kind == .Preset
    {
        lowerPreset(program, index)
        return
    }

    if info.kind == .Entry
    {
        lowerEntry(program, index)
        return
    }

    if program.rareOf(ref info.attributes).foreign != 0
    {
        lowerImported(program, index)
        return
    }

    program.depth += DeclarationWeight
    defer program.depth -= DeclarationWeight
    if program.depth > DepthLimit
    {
        program.function(index).bodyState = .Failed
        program.reportTooLong(info.unit, program.symbols[info.symbol].token)
        return
    }

    program.function(index).bodyState = .Running
    openNeed(program, info.symbol)
    defer closeNeed(program)
    let outer = enterDeclaration(program, info.container)
    defer leaveDeclaration(program, outer)
    let tree    = program.treeOf(info.unit)
    let isEntry = info.kind != .Normal
    let isWhere = tree.kindOf(info.node) == .ConstraintBlock
    let node    = isWhere
                  ? info.node
                  : isEntry ? tree.slot(info.node, 0) : bodyOf(program, info)
    let isShort = info.isLambda
                  ? tree.kindOf(node) != .EmbeddedBlock
                  : not isEntry and tree.node(info.node).flags & NodeFlag.FuncShort != 0
    let hadErrors = program.errors
    var body      = Body{
        program: program,
        unit: info.unit,
        function: index,
        parent: info.container,
        receiver: info.receiver,
        returnType: info.returnType,
        checks: checksOfBody(program, ref info),
        isNative: cast(bool, info.attributes.flags & .Native),
        isWindows: cast(bool, info.attributes.flags & .Windows),
        warnings: info.attributes.warnings,
        isStrictFloat: info.attributes.flags & .StrictFloat != .Zero,
        isTrusted: info.isInTrusted or info.attributes.flags & .Trusted != .Zero,
        before: info.before,
        startErrors: hadErrors}
    let expansion = program.expansion
    defer program.expansion = expansion
    program.expansion = 0
    checkDefaults(program, info)
    openCapture(ref body, info)

    // Without a declared type, a choice between float literals is the widest one.
    body.looseFloat = info.isInferred ? Native.F64 : Native.Invalid

    body.propagates = info.attributes.flags & .Propagate != .Zero
    if body.propagates and not info.isFallible
    {
        let symbol = deref ref program.symbols[info.symbol]
        program.reportToken(info.unit, .SemaErrPropagateNeedsFail, symbol.token, {"sym", program.names.get(symbol.name)})
    }

    findAddressed(ref body, info.before, node)
    if info.isInferred and info.returnType == Native.Invalid
    {
        // The result decides the parameters of the machine code, so it is looked at first.
        let known = body.checked
        openFunction(ref body, info, 0)

        // What this look proves must be forgotten: the code comes again.
        var first = body
        if isEntry
        {
            first.isInferring = true
            lowerStatement(ref first, node)
            body.returnType = first.returnType == Native.Invalid and program.errors == hadErrors ? Native.Void : first.returnType
        }
        else
        {
            var value = settle(ref first, evaluate(ref first, node), node)
            value = valueOfType(ref first, value)

            body.returnType = value.isValue() or value.kind == .Nothing ? value.type : Native.Invalid
            if not value.isError() and not value.isValue() and value.kind != .Nothing
            {
                discard rejectNonValue(ref first, value, node)
            }
        }

        program.function(index).returnType = body.returnType
        checkLifetimeFunction(program, index)
        checkSpecialFunction(program, index)
        body.locals.resize(body.captured)
        body.defers.clear()
        body.checked = known
    }

    if isNeverCalled(program, info)
    {
        // The form that moves reports what the code does not use.
        openFunction(ref body, info, node)
        body.locals.clear()
        body.builder.trap(.Unreachable)
        body.builder.finish()
        deref ref program.module.functions[targetOf(program, index)] = #move body.builder.target
        program.keepMarks(targetOf(program, index), ref body.builder.marks)
        program.function(index).bodyState = .Done
        return
    }

    body.isFunction = true
    body.hadErrors  = hadErrors
    let start = body
    lowerCode(ref body, info, node, isShort, program.errors != hadErrors)
    var failures = 0_u64
    var isAgain: bool
    while program.errors == hadErrors
    {
        let isLent = body.lendsLets or
                     not body.boxed.isEmpty() or
                     not body.taken.isEmpty() or
                     not body.written.isEmpty()
        if body.failed.count == failures and (isAgain or not isLent)
        {
            break
        }

        // An `any` refers to variables that were in registers, or something can write in an array
        // that was taken for a constant, or a turn of a loop does not prove what its start needs.
        isAgain  = true
        failures = body.failed.count
        let addressed = body.addressed
        let failed    = body.failed
        let names     = body.boxed
        let taken     = body.taken
        let written   = body.written
        let lendsLets = body.lendsLets
        body.locals.clear()
        body           = start
        body.lendsLets = lendsLets
        body.written   = written
        body.taken     = taken
        body.failed    = failed
        body.addressed = addressed
        for name in names
        {
            body.addressed.add(name)
            body.framed.add(name)
        }

        lowerCode(ref body, info, node, isShort, false)
    }

    closeFunction(ref body, info)
    body.dropLocals(body.captured)
    let isClean = program.errors == hadErrors and program.quiet == 0
    body.reportUnused()
    reportContracts(ref body, info)
    let errors = program.errors
    body.builder.finish()
    guardWrites(ref body)
    let target = targetOf(program, index)
    body.builder.marks.returnsAddress = returnsPointer(program, info.returnType)
    body.builder.marks.keepsViews     = info.kind == .Run or info.kind == .Compute
    body.builder.target.isKept        = info.attributes.flags & .NoInline != .Zero or not body.builder.target.shown.isEmpty()
    body.builder.target.isOpening     = body.builder.target.name == "Swag.__openContext" or body.builder.target.name == "Swag.__findContext"
    body.builder.target.findsContext  = body.builder.target.name == "Swag.__contextOf"
    body.builder.target.isInlined     = info.attributes.flags & .Inline != .Zero
    if info.attributes.flags & .StrictFloat
    {
        body.builder.target.isStrictFloat = true
        if program.machine.isDevice
        {
            roundFloats(body.builder.target.code.toSlice())
        }
    }

    if body.builder.target.name == "Swag.__threadWord"
    {
        writeThreadWord(ref body.builder.target)
    }

    // What runs at compile time takes its code from there too, and gives the same numbers.
    if program.contractsFloats
    {
        var places: Array!{u32}
        contractFloats(ref body.builder.target, ref places, program.machine.isDevice)
        if not places.isEmpty()
        {
            body.builder.marks.moveTo(places.toSlice())
        }
    }

    body.builder.target.fit()
    deref ref program.module.functions[target] = #move body.builder.target
    program.keepMarks(target, ref body.builder.marks)

    if isClean and
       program.errors == errors and
       errors != hadErrors and
       isComplete(ref program.module.functions[target])
    {
        program.spare.add(target, ref body.unused)
    }

    // One that only uses what was refused elsewhere has no error of its own, and lacks some of its code.
    let isWhole = program.errors == hadErrors and isComplete(ref program.module.functions[target])
    program.function(index).bodyState = isWhole ? .Done : .Failed
}

// Writes the code of a function, which can be done again with other variables in memory.
private func lowerCode(body: *Body, info: FunctionInfo, node: NodeId, isShort, isWrong: bool)
{
    let program = body.program
    let before  = program.around
    program.around = body
    defer program.around = before
    openFunction(body, info, node)
    if info.hasConstraints and body.function != NoValue and hasConditions(program, body.function)
    {
        takeConditions(body, info)
    }

    if isWrong and info.isInferred
    {
        body.locals.resize(body.captured)
        body.builder.trap(.Unreachable)
        body.builder.isDead = true
    }
    else if isShort
    {
        lowerReturn(body, node, node)
    }
    else
    {
        lowerStatement(body, node)
    }
}

// Starts a function with what its callers have shown. Only the checkers of a strict source look at this code.
private func takeConditions(body: *Body, info: FunctionInfo)
{
    let program = body.program
    let builder = ref body.builder
    let symbol  = deref ref program.symbols[info.symbol]
    if info.receiver != Native.Invalid and isLifetimeName(program.names.get(symbol.name))
    {
        program.reportToken(info.unit, .SemaErrFunctionConditionUse, symbol.token, {"sym", program.names.get(symbol.name)}, {"what", "the end or the copy of a value"})
        return
    }

    let tree = body.tree()
    for child in tree.childList(info.node, Slot.FunctionDecl.Constraints) where tree.kindOf(child) == .ConstraintExpr
    {
        let condition = tree.child(child, Slot.ConstraintExpr.Condition)
        let mark      = builder.mark()
        let first     = builder.target.code.count
        let passed    = builder.addBlock()
        let failed    = builder.addBlock()
        discard lowerCondition(body, condition, passed, failed)
        lowerRefusal(body, condition, passed, failed, first, ConditionMark{function: body.function, node: condition, unit: body.unit, isGiven: true})
        if not builder.isStrict
        {
            builder.rewind(mark)
        }

        applyFacts(body, condition, true)
    }
}

// Returns whether a function is the form of another one that copies what cannot be copied, which
// every call refuses.
private func isNeverCalled(program: *Program, info: FunctionInfo)->bool
{
    for i in info.paramCount
    {
        let param = deref ref program.params[info.firstParam + i]
        if param.isForward and not param.isMove and lifetimeOf(program, param.type) & .Unique
        {
            return true
        }
    }

    return false
}

// Starts the machine function and declares its parameters, which `content` uses.
func openFunction(body: *Body, info: FunctionInfo, content: NodeId)
{
    let program  = body.program
    let result   = body.returnType
    let inMemory = returnsInMemory(program, result)
    let name     = info.symbol != 0 ? program.fullName(info.symbol) : entryName(program, info)
    let type     = inMemory or result == Native.Void or result == Native.Invalid
                   ? IrType.Void
                   : body.irType(result)
    let builder = ref body.builder
    builder.start(name.toString(), type)
    builder.isStrict   = program.units[info.unit].isStrict
    builder.isAsked    = program.isStrict
    body.shown         = {}
    body.resultAddress = inMemory ? builder.newValue(.I64) : NoValue
    builder.target.hasNewResult = inMemory

    // Parameters are the first values: all of them are made before any other instruction.
    let first = body.locals.count
    body.locals.grow(first + info.paramCount + FirstLocals)
    for i in info.paramCount
    {
        let param = deref ref program.params[info.firstParam + i]
        var value: Operand
        if param.type == Native.Invalid
        {
            value = Operand.error()
        }
        else if body.isPair(param.type)
        {
            let address = builder.newValue(.I64)
            value = Operand.value(param.type, address, builder.newValue(.I64))
            if not TypeTable.isDynamic(program.types.storageKind(param.type))
            {
                discard builder.markCount(value.second)
            }
        }
        else if body.isAggregate(param.type)
        {
            value = Operand.place(param.type, builder.newValue(.I64))
        }
        else
        {
            value = Operand.value(param.type, builder.newValue(body.irType(param.type)))
            if isNumber(program, param.type)
            {
                discard builder.markCount(value.first)
            }
        }

        value.flags = param.isMove and value.kind == .Place ? .Mutable : .Parameter
        let local = body.declareLocal(param.name, param.token, value)
        local.isParam = true
        local.isTaken = param.isMove and not param.isForward
        local.isUsed  = param.name == 0 or param.isMe or param.type == Native.Invalid
    }

    // It comes last, so that a function that cannot fail can be called as one that can.
    body.errorAddress        = info.isFallible or info.isClosure ? builder.newValue(.I64) : NoValue
    builder.marks.errorValue = body.errorAddress
    let captures = info.isClosure ? builder.newValue(.I64) : NoValue
    if not info.isFallible
    {
        body.errorAddress = NoValue
    }

    builder.target.paramCount = cast(u32, builder.target.values.count)
    for i in first until body.locals.count
    {
        let local = ref body.locals[i]
        if local.name != 0 and local.value.kind == .Value and body.addressed.contains(local.name)
        {
            // Its address is taken: it moves to the stack.
            var place = body.addStorage(local.value.type)
            body.store(place, local.value)
            place.flags = .Parameter
            place.local = local.value.local
            local.value = place
            nameParam(body, local, true)
        }
        else
        {
            nameParam(body, local, false)
        }

        let isLent = local.value.kind == .Place and local.value.flags & .Parameter
        if isLent and body.written.contains(local.name)
        {
            // The caller keeps the value that it gave. Writing it meanwhile stays a mistake.
            if guardsBorrows(body) and body.function != NoValue
            {
                program.keptParams.add((cast(u64, targetOf(program, body.function)) << 32) | local.value.first)
            }

            var place = body.addStorage(local.value.type)
            body.store(place, local.value)
            place.flags = .Parameter
            place.local = local.value.local
            local.value = place
            nameParam(body, local, true)
        }
        else if isLent and
                content != 0 and
                info.attributes.flags & .Inline and
                (body.kindOf(local.value.type) == .Array or not guardsBorrows(body)) and
                local.name != 0 and
                not isLentStruct(program, local.value.type) and
                lifetimeOf(program, local.value.type) == .Zero and
                actsBetween(body, firstNode(body.tree(), content) - 1, content)
        {
            // An inline function holds the value itself, whatever it or the caller then writes.
            var place = body.addStorage(local.value.type)
            body.store(place, local.value)
            place.flags = .Parameter
            place.local = local.value.local
            local.value = place
            nameParam(body, local, true)
        }
    }

    openShown(body, info, content, first)
    openCaptures(body, info, captures)
}

// Declares what a closure captured, which is at `address`.
private func openCaptures(body: *Body, info: FunctionInfo, address: IrValue)
{
    body.reductions.clear()
    body.gridPoint   = NoValue
    body.gridCounter = NoValue
    body.gridWidth   = NoValue
    body.gridHeight  = NoValue
    body.gridVolume  = false
    for i in info.captureCount
    {
        let item = body.program.closureCaptures[info.firstCapture + i]
        if item.token == NoToken
        {
            let extent = body.builder.compute(.ExtendU, .I64, body.builder.load(.I32, address, item.offset))
            if body.gridWidth == NoValue
            {
                body.gridWidth = extent
            }
            else
            {
                body.gridHeight = extent
                body.gridVolume = item.isVolume
            }

            continue
        }

        var value = item.isAddress
                    ? Operand.place(item.type, body.builder.load(.I64, address, item.offset))
                    : Operand.place(item.type, address, item.offset)
        value.flags = item.flags
        if item.reduction != .Invalid
        {
            // Nothing changes when it is joined to what a part does not have.
            let address = value.first
            value = body.addStorage(item.type)
            body.store(value, Operand.constant(item.type, (item.reduction == .BitAnd or item.reduction == .Min) ? Swag.U64.Max >> (64 - 8 * body.program.types.sizeOf(item.type)) : 0))
            value.flags = .Mutable
            body.reductions.add({operator: item.reduction, address: address, part: value})
        }

        let local = body.declareLocal(item.name, item.token, value)
        local.reduction = item.reduction
        local.isCapture = true
        local.isFixed   = item.isFixed
        local.isUsed    = item.name == 0
    }
}

// Joins the part of a partition to the variable around the loop, while other ones do the same.
private func join(body: *Body, item: *const Reduction, node: NodeId)
{
    let builder = ref body.builder
    let type    = item.part.type
    let width   = body.irType(type)
    let part    = Operand.value(type, body.scalar(item.part))
    if item.operator == .Min or item.operator == .Max
    {
        // A partition publishes at most once. Retry only when a competing partition
        // changed the word between the load and the compare-exchange.
        let candidate = body.scalar(part)
        let check     = builder.addBlock()
        let update    = builder.addBlock()
        let done      = builder.addBlock()
        builder.begin(check)
        let previous = builder.compute(.AtomicLoad, width, item.address)
        let better   = item.operator == .Min ? builder.compare(.LtU, width, candidate, previous)
                       : builder.compare(.LtU, width, previous, candidate)
        builder.branch(better, update, done)
        builder.begin(update)
        let observed = builder.compute(.AtomicCompare, width, item.address, candidate, previous)
        builder.branch(builder.compare(.Eq, width, observed, previous), done, check)
        builder.begin(done)
        return
    }

    let op     = item.operator == .Add ? IrOp.AtomicAdd : item.operator == .BitAnd ? .AtomicAnd : item.operator == .BitOr ? .AtomicOr : .AtomicXor
    let before = Operand.value(type, builder.compute(op, width, item.address, body.scalar(part)))
    if item.operator == .Add
    {
        // The sum has the checks of the operator.
        discard applyBinary(body, .SymPlus, 0, before, part, node, node, node)
    }
}

private func entryName(program: *Program, info: FunctionInfo)->String
{
    let tree = program.treeOf(info.unit)
    return Format.toString("%:%", program.tokenText(info.unit, tree.node(info.node).token), info.node)
}

// Leaves the function at its end, or reports that a value is missing there.
private func closeFunction(body: *Body, info: FunctionInfo)
{
    if body.builder.isDead
    {
        return
    }

    for ref item in body.reductions
    {
        join(body, item, info.node)
    }

    if info.attributes.flags & .NoReturn
    {
        let symbol = deref ref body.program.symbols[info.symbol]
        body.program.reportToken(info.unit, .SemaErrNoreturnReachesEnd, symbol.token, {"sym", body.program.names.get(symbol.name)})
        noteFallthrough(body, bodyOf(body.program, info))
        body.builder.trap(.Unreachable)
        return
    }

    if body.returnType != Native.Void and body.returnType != Native.Invalid
    {
        let program = body.program
        if body.isRefused or body.isAssumed or program.errors != body.startErrors
        {
            // What was refused may have been what leaves the function.
            body.builder.trap(.Unreachable)
            return
        }

        let type   = resultNodeOf(program, info)
        let result = Argument{"requested-type", program.typeName(body.returnType)}
        if info.isLambda
        {
            body.report(.SemaErrMissingReturn, type != 0 ? type : bodyOf(program, info), result)
        }
        else
        {
            let name = program.names.get(program.symbols[info.symbol].name)
            body.report(.SemaErrMissingReturn, type != 0 ? type : info.node, {"sym", name}, result)
        }

        noteFallthrough(body, bodyOf(program, info))
        body.builder.trap(.Unreachable)
        return
    }

    body.builder.leave()
}

// Finds the names whose address the function takes, so that they are given one.
//
// The nodes of a function are all between the one that precedes it and its body.
func findAddressed(body: *Body, before, last: NodeId)
    where ends body.addressed
{
    var seen: Array!{u32}
    addAddressed(body, before, last, ref seen)
}

// `seen` holds the mixins already looked in, which can call each other.
private func addAddressed(body: *Body, before, last: NodeId, seen: *Array!{u32})
{
    func add(body: *Body, node: NodeId)
    {
        let tree = body.tree()
        var root = node
        while tree.kindOf(root) == .MemberAccessExpr or
              tree.kindOf(root) == .IndexExpr or
              tree.kindOf(root) == .ParenExpr
        {
            root = tree.slot(root, 0)
        }

        if tree.kindOf(root) == .Identifier
        {
            let name = body.nameOf(root)
            if not body.addressed.contains(name)
            {
                body.addressed.add(name)
            }
        }
    }

    let tree = body.tree()
    for i in before + 1 until last
    {
        let node = tree.node(i)
        switch node.kind
        {
        case .CallExpr, .ClosureArgument, .UnaryExpr: break
        default: continue
        }

        var next = node.kind == .CallExpr ? nextMixin(body, i, 0) : Swag.U64.Max
        while next != Swag.U64.Max
        {
            // A mixin takes the address of the variables of its caller.
            let unit     = body.unit
            let function = body.program.mixins[next].function
            let info     = deref body.program.function(function)
            if info.attributes.flags & .Mixin and not seen.contains(function)
            {
                seen.add(function)
                body.unit = info.unit
                addAddressed(body, info.before, info.node, seen)
                body.unit = unit
            }

            next = nextMixin(body, i, next + 1)
        }

        if node.kind == .ClosureArgument and node.flags & (NodeFlag.CaptureAddress | NodeFlag.CaptureConst) != 0
        {
            add(body, tree.child(i, Slot.ClosureArgument.Value))
        }

        if node.kind == .UnaryExpr and body.program.tokenKind(body.unit, node.token) == .KwdRef
        {
            add(body, tree.slot(i, 0))
        }
    }
}

// Tells whether every block that the code goes to was written.
private func returnsPointer(program: *const Program, type: TypeId)->bool
{
    let kind = program.types.storageKind(type)
    return kind == .Pointer or kind == .BlockPointer
}

private func isComplete(function: *const IrFunction)->bool
{
    for ref block in function.blocks where block.count != 0
    {
        let next = successorsOf(ref function.code[block.first + block.count - 1])
        if next.count > 0 and function.blocks[next.first].count == 0 or next.count > 1 and function.blocks[next.second].count == 0
        {
            return false
        }
    }

    return not function.code.isEmpty()
}
