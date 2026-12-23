#global internal
#global namespace Semantic

using Core

// Instructions that one evaluation at compile time can run.
private const StepLimit = 500_000_000_s64

// Instructions that it runs before the optimizer works on its code.
private const ShortSteps = 2_000_000_s64

// Bytes for the variables of an evaluation that needs more than the usual.
private const LongStack = 64_u64 * 1024 * 1024

// Instructions that all of those of a program can run.
const TotalSteps = 4_000_000_000_s64

// Bytes that the result of an evaluation can add to the module data.
private const ResultLimit = 64_u64 * 1024 * 1024

// Addresses that lead to the data given first to an evaluation that needs little of it.
private const ShortDepth = 2_u32

// Holds the part of the program that one evaluation runs.
private struct Image
{
    module:   IrModule                 // Functions it needs, and the addresses in the data that they reach
    sources:  Array!{u32}              // Function of the program each one comes from
    versions: Array!{u64}              // Version of each one when it was copied
    places:   HashTable!{u32, u32}     // Place of each function of the program
    reached:  ReachedData              // Data that the functions reach
    place:    u64                      // Where the first function writes the result
    size:     u64                      // Bytes of its data, with the result
    dataSize: u64                      // Bytes of the module data that belong to the program
    isPlain:  bool                     // The result holds no address of a function
    isShort:  bool                     // It calls nothing by its address, and no host
    stopped:  Array!{bool}             // Tells the functions only the data refers to, which need one that is being written
}

private impl Image
{
    // Notes that a function cannot run yet.
    mtd stop(place: u64)
    {
        while .stopped.count <= place
        {
            .stopped.add(false)
        }

        .stopped[place] = true
    }

    mtd const isStopped(place: u32)->bool => place < .stopped.count and .stopped[place]
}

// Reads the result of an evaluation from the memory of the interpreter.
private struct ResultReader
{
    program: *Program              // Receives the constants
    run:     *Interpreter          // Ran the evaluation
    image:   *const Image          // What it ran
    start:   u64                   // Address of the module data
    room:    u64 = ResultLimit     // Bytes that can still be added
}

// ------------------------------------------------------------------------------------------------
// Constant expressions

// Returns the constant that `value` stands for, running the code written so far when it needs it.
//
// The body, which only evaluates constants, starts again without instructions.
func requireKnown(body: *Body, value: Operand, node: NodeId)->Operand
{
    if value.isError() or value.isKnown()
    {
        if body.isConstant
        {
            body.builder.start("", .Void)
        }

        return value
    }

    if not value.isValue()
    {
        return rejectNonValue(body, value, node)
    }

    if not body.isConstant
    {
        return body.reject(.SemaErrExprNotConst, node)
    }

    return runExpression(body, value, node)
}

// Prepares the evaluation of a constant inside the code of `outer`, whose names it sees.
//
// A variable has no value there: `usesVariable` tells afterwards whether one was needed.
func openConstant(outer: *Body)->Body
{
    var body = Body.forConstants(outer.program, outer.unit, outer.parent)
    body.receiver     = outer.receiver
    body.returnType   = outer.returnType
    body.owner        = outer.owner
    body.checks       = outer.checks
    body.warnings     = outer.warnings
    body.subjects     = outer.subjects
    body.openNode     = outer.openNode
    body.before       = outer.before
    body.views        = outer.views
    body.view         = outer.view
    body.expansions   = outer.expansions
    body.expansion    = outer.expansion
    body.codes        = outer.codes
    body.sites        = outer.sites
    body.readsGlobals = outer.readsGlobals
    for ref known in outer.locals
    {
        var copy = deref known
        copy.isUsed = false
        if known.known.isKnown()
        {
            copy.value = known.known
        }
        else if known.value.isValue() and not known.value.isKnown()
        {
            let flags = known.value.flags
            copy.value = known.value.kind == .Place
                         ? body.addStorage(known.value.type)
                         : newRegister(ref body, known.value.type)
            copy.value.flags = flags
        }

        body.locals.add(copy)
    }

    body.openEnums  = outer.openEnums
    body.outerCount = body.locals.count
    body.scopeStart = body.outerCount
    return body
}

// Tells `outer` which of its names the evaluation used.
func closeConstant(outer, body: *Body)
{
    for i in outer.locals.count where body.locals[i].isUsed
    {
        outer.locals[i].isUsed = true
    }
}

// Evaluates an expression of a function that must be known at compile time.
func evaluateConstant(outer: *Body, node: NodeId, type: TypeId, name: NameId)->Operand
{
    var body  = openConstant(outer)
    let value = evaluateInitial(ref body, node, type, name)

    // A name gives a literal the type that a variable would have.
    let result = requireKnown(ref body, name != 0 ? settle(ref body, value, node) : value, node)
    closeConstant(outer, ref body)
    return result
}

// Evaluates `#run value` or `#run { ... }`.
func evaluateRun(outer: *Body, node: NodeId, expected: TypeId)->Operand
{
    let program = outer.program
    let inner   = outer.tree().slot(node, 0)
    var body    = openConstant(outer)
    body.readsGlobals = true
    if outer.tree().kindOf(node) == .CompilerRunExpr
    {
        let value  = settle(ref body, evaluateValue(ref body, inner, expected), inner)
        let result = requireKnown(ref body, value, inner)
        closeConstant(outer, ref body)
        return result
    }

    let index = addFunction(program, {
        kind: .Compute,
        signatureState: .Done,
        isInferred: true,
        container: outer.function == NoValue ? outer.parent : blockSymbol(outer),
        unit: outer.unit,
        node: node,
        before: node,
        attributes: {checks: outer.checks, warnings: outer.warnings}})
    let hadErrors = program.errors
    let type      = returnTypeOf(ref body, index, node)
    if program.errors != hadErrors or type == Native.Invalid
    {
        return Operand.error()
    }

    let value = emitCall(ref body, .Call, targetOf(program, index), [], type, {}, node)
    if type == Native.Void
    {
        return body.reject(.SemaErrNotValueExpr, node)
    }

    // The program itself never runs the block.
    let result  = requireKnown(ref body, value, node)
    let builder = ref body.builder
    builder.start("#run", .Void)
    builder.trap(.Unreachable)
    builder.finish()
    program.module.functions[program.function(index).target] = #move builder.target
    return result
}

// ------------------------------------------------------------------------------------------------
// Running

// Runs the instructions of a body, which compute `value`, and returns the result as a constant.
private func runExpression(body: *Body, value: Operand, node: NodeId)->Operand
{
    let program = body.program
    for i in body.outerCount
    {
        let known = ref body.locals[i]
        if known.isUsed and known.value.isValue() and not known.value.isKnown()
        {
            body.builder.start("", .Void)
            return body.reject(.SemaErrExprNotConst, node)
        }
    }

    // The result is written after the module data.
    var image: Image
    let record = deref body.typeOf(value.type)
    let place  = Memory.align(program.module.data.count, 16)
    if record.size > ResultLimit
    {
        body.builder.start("", .Void)
        return body.unsupported(node, "a compile-time value this large")
    }

    if body.builder.isDead
    {
        body.builder.start("", .Void)
        return body.reject(.SemaErrExprNotConst, node)
    }

    let address = body.builder.compute(.GlobalAddress, .I64, imm: place)
    body.store(Operand.place(value.type, address), value)
    body.builder.leave()
    body.builder.finish()
    image.dataSize = program.module.data.count
    image.place    = place
    image.sources.add(NoValue)
    image.versions.add(0)
    image.module.functions.add(#move body.builder.target)
    body.builder.start("", .Void)
    let kind = program.types.storageKind(value.type)
    image.isPlain = TypeTable.isNumeric(kind) or
                    kind == .Bool or
                    kind == .Rune or
                    kind == .String or
                    kind == .Enum or
                    isInfoPointer(program, value.type)
    if not gather(body, ref image, node)
    {
        return Operand.error()
    }

    // Lowering what the expression calls can have added constants.
    let moved = Memory.align(program.module.data.count, 16)
    for ref inst in image.module.functions[0].code where inst.op == .GlobalAddress and inst.imm >= place
    {
        inst.imm = moved + (inst.imm - place)
    }

    image.place = moved
    image.size  = moved + record.size
    takeModuleData(program, ref image, image.isShort ? ShortDepth : Swag.U32.Max)
    var interpreter: Interpreter
    var data  = InterpreterData{program.module.data.toSlice(), image.size, image.reached.parts.toSlice()}
    let check = interpreter.loadParts(ref image.module, data)
    if not check.isValid()
    {
        // The code that uses a declaration already reported is not complete.
        return program.errors != 0 ? Operand.error() : body.unsupported(node, "this compile-time evaluation")
    }

    // Nothing can access what is left out.
    for ref address in image.reached.far
    {
        deref cast(*u64, interpreter.dataAddress(address.offset)) = cast(u64, interpreter.dataAddress()) + address.target + FarAway
    }

    var memory: CompilerMemory
    defer memory.release()
    bindHosts(program, ref interpreter)
    bindContext(program, ref interpreter, ref memory)
    let limit = Math.min(StepLimit, program.steps)
    interpreter.budget = Math.min(limit, ShortSteps)
    var result = interpreter.call(0, [])
    var used   = Math.min(limit, ShortSteps) - interpreter.budget
    if image.isShort and (not result.isFinished() or kind == .String and isFar(ref interpreter, ref image))
    {
        // It can need what was left out.
        takeModuleData(program, ref image, Swag.U32.Max)
        data.parts = image.reached.parts.toSlice()
        discard interpreter.loadParts(ref image.module, data)
        memory.release()
        interpreter.forbidMemory()
        bindHosts(program, ref interpreter)
        bindContext(program, ref interpreter, ref memory)
        interpreter.budget = Math.min(limit, ShortSteps)
        result = interpreter.call(0, [])
        used   = Math.min(limit, ShortSteps) - interpreter.budget
    }

    if result.status == .StackOverflow
    {
        // A variable can be larger than what most evaluations need.
        discard interpreter.loadParts(ref image.module, data, {stackSize: LongStack})
        memory.release()
        interpreter.forbidMemory()
        bindHosts(program, ref interpreter)
        bindContext(program, ref interpreter, ref memory)
        interpreter.budget = Math.min(limit, ShortSteps)
        result = interpreter.call(0, [])
        used   += Math.min(limit, ShortSteps) - interpreter.budget
    }

    if result.status == .OutOfBudget and limit > ShortSteps
    {
        // What is long to run is worth optimizing. Nothing outside of the image has changed, so it starts again.
        optimizeModule(ref image.module, .Full)
        discard interpreter.loadParts(ref image.module, data)
        memory.release()
        interpreter.forbidMemory()
        bindHosts(program, ref interpreter)
        bindContext(program, ref interpreter, ref memory)
        interpreter.budget = limit
        let start = result.position
        result = interpreter.call(0, [])
        used   += limit - interpreter.budget
        if result.status == .OutOfBudget
        {
            // The optimizer can lose the place of what never ends.
            result.position = start
        }
    }

    program.steps -= used
    for ref warning in memory.warnings
    {
        reportMessage(body, warning, node)
    }

    if not result.isFinished()
    {
        return result.status == .HostStopped and memory.hasPanic ? reportPanic(body, ref memory, node) : reportStop(body, result, node)
    }

    var reader = ResultReader{program, ref interpreter, ref image, cast(u64, interpreter.dataAddress())}
    let offset = program.addData(record.size, record.align)
    if not reader.read(value.type, reader.start + moved, offset)
    {
        return body.reject(.SemaErrConstantStorageNotStatic, node)
    }

    return body.loadData(value.type, offset)
}

// Returns whether the address that starts the result is the one of something left out.
private func isFar(interpreter: *Interpreter, image: *const Image)->bool
{
    return deref cast(*const u64, interpreter.dataAddress(image.place)) >= FarAway
}

// Gives the interpreter the functions of the host that compute at compile time.
private func bindHosts(program: *const Program, interpreter: *Interpreter)
{
    for i in program.module.hosts.count
    {
        let call = runtimeCallOf(program, cast(u32, i))
        if call >= cast(u8, RuntimeCall.Floor) and call != Swag.U8.Max
        {
            interpreter.bindHost(cast(u32, i), func|call|(request) => runMath(request, call))
        }
    }
}

// Adds to an image the functions that those it has can call. Returns false after an error.
private func gather(body: *Body, image: *Image, node: NodeId)->bool
{
    let program = body.program
    var i       = 0_u64
    var needed  = Swag.U64.Max
    var isPlain = image.isPlain
    var isShort = true
    var named: Array!{{function: u64, position: u64}}
    var known   = 0_u64
    while i < image.module.functions.count
    {
        for j in image.module.functions[i].code.count
        {
            let inst = image.module.functions[i].code[j]
            isPlain = isPlain and inst.op != .CallIndirect
            isShort = isShort and inst.op != .CallHost
            if i >= needed and inst.op == .GlobalAddress and usesTableInProgress(program, inst.imm)
            {
                disable(ref image.module.functions[i])
                image.stop(i)
                break
            }

            if inst.op == .FuncAddress and i < needed
            {
                // Taking an address does not run the function.
                named.add({i, j})
                continue
            }

            if inst.op == .Call or inst.op == .FuncAddress
            {
                // What only the data refers to is not expected to run.
                if i >= needed and not isIncludable(program, inst.a)
                {
                    disable(ref image.module.functions[i])
                    image.stop(i)
                    break
                }

                let place = include(body, image, inst.a, node)
                if place == NoValue
                {
                    return false
                }

                image.module.functions[i].code[j].a = place
            }
        }

        i += 1
        if i == image.module.functions.count and not named.isEmpty()
        {
            needed = Math.min(needed, i)
            for item in named
            {
                let place = include(body, image, image.module.functions[item.function].code[item.position].a, node)
                if place == NoValue
                {
                    return false
                }

                image.module.functions[item.function].code[item.position].a = place
            }

            named.clear()
        }

        if i == image.module.functions.count and not isPlain
        {
            if not updateLate(body, image, node)
            {
                return false
            }

            // The data that it reaches can hold the address of a function. Writing one can add to this data.
            needed = Math.min(needed, i)
            while image.module.functions.count == i and known != program.module.data.count + program.module.relocations.count
            {
                known = program.module.data.count + program.module.relocations.count
                reachData(program, ref image.reached, image.module.functions.toSlice(), image.sources.toSlice(), image.place)
                for ref relocation in image.reached.addresses where relocation.isFunction
                {
                    if isIncludable(program, cast(u32, relocation.target)) and
                       include(body, image, cast(u32, relocation.target), node) == NoValue
                    {
                        return false
                    }
                }
            }

            // The new functions can reach more.
            known = image.module.functions.count == i ? known : 0
        }
    }

    image.isShort = isShort and isPlain
    stopCallers(image)
    return true
}

// Returns whether the data at an address is the table of an interface with a method that is being written.
private func usesTableInProgress(program: *Program, offset: u64)->bool
{
    var place = offset + 8
    while true
    {
        let relocation = program.relocationAt(place)
        if relocation == null or not relocation.isFunction
        {
            return false
        }

        if program.function(program.owners[cast(u32, relocation.target)]).bodyState == .Running
        {
            return true
        }

        place += 8
    }

    return false
}

// Stops the functions that call one that is stopped, unless the evaluation itself needs them.
private func stopCallers(image: *Image)
{
    if image.stopped.isEmpty()
    {
        return
    }

    // A function comes after the first one that calls it, so most of them are found in one round.
    var isChanged = true
    while isChanged
    {
        isChanged = false
        for i in reversed(image.module.functions.count) where i != 0 and not image.isStopped(cast(u32, i))
        {
            let function = ref image.module.functions[i]
            for ref inst in function.code where inst.op == .Call and image.isStopped(inst.a)
            {
                disable(function)
                image.stop(i)
                isChanged = true
                break
            }
        }
    }

    // Their address is not known yet either.
    for ref function in image.module.functions
    {
        for ref inst in function.code where inst.op == .FuncAddress and image.isStopped(inst.a)
        {
            deref inst = {op: .Const, type: inst.type, dst: inst.dst, a: NoValue, b: NoValue, position: inst.position}
        }
    }
}

// Writes again what looks for a type in others, which depends on all those that were met.
private func updateLate(body: *Body, image: *Image, node: NodeId)->bool
{
    let program = body.program
    let count   = image.sources.count
    for i in count
    {
        let target = image.sources[i]
        if target == NoValue
        {
            continue
        }

        let index = program.owners[target]
        if not looksForTypes(program, index)
        {
            continue
        }

        writeFunction(program, index)
        if image.versions[i] == program.function(index).version
        {
            continue
        }

        image.versions[i]         = program.function(index).version
        image.module.functions[i] = #copy program.module.functions[target]
        for j in image.module.functions[i].code.count
        {
            let inst = image.module.functions[i].code[j]
            if inst.op == .Call or inst.op == .FuncAddress
            {
                let place = include(body, image, inst.a, node)
                if place == NoValue
                {
                    return false
                }

                image.module.functions[i].code[j].a = place
            }
        }
    }

    return true
}

// Replaces the code of a function that cannot be called by a trap.
private func disable(function: *IrFunction)
{
    let first = function.code[0]
    function.code.clear()
    function.blocks.clear()
    function.arguments.clear()
    let block = function.addBlock()
    function.beginBlock(block)
    function.emit(block, {
        op: .Trap,
        dst: NoValue,
        a: NoValue,
        b: NoValue,
        position: first.position,
        imm: trapNumber(.Unreachable)})
}

// Returns whether a function whose address is in the data can be called: it needs no value being
// computed, and has no error.
private func isIncludable(program: *Program, target: u32)->bool
{
    let index = program.owners[target]
    if program.function(index).bodyState == .Running
    {
        return false
    }

    writeFunction(program, index)
    return program.function(index).bodyState != .Failed
}

// Returns the place of a function of the program in an image, or `NoValue` after an error.
private func include(body: *Body, image: *Image, target: u32, node: NodeId)->u32
{
    let program = body.program
    let known   = image.places.tryFind(target)
    if known != null
    {
        return known.value
    }

    let index = program.owners[target]
    writeFunction(program, index)
    let info = deref program.function(index)
    if info.bodyState == .Running
    {
        body.report(.SemaErrCyclicDependency, node, {"sym", program.names.get(program.symbols[info.symbol].name)})
        return NoValue
    }

    // Its own errors tell why.
    if info.bodyState == .Failed
    {
        return NoValue
    }

    let place = cast(u32, image.module.functions.count)
    image.places.add(target, place)
    image.sources.add(target)
    image.versions.add(info.version)
    image.module.functions.add(#copy program.module.functions[target])
    return place
}

// Gives an image the data that its functions reach, with the addresses that it holds.
//
// It leaves out what is behind more than `depth` addresses.
private func takeModuleData(program: *Program, image: *Image, depth: u32)
{
    image.module.relocations.clear()
    image.module.hosts       = program.module.hosts
    image.module.interpreted = program.module.interpreted
    image.dataSize           = program.module.data.count
    reachData(program, ref image.reached, image.module.functions.toSlice(), image.sources.toSlice(), image.place, depth)
    image.reached.parts.add(IrVariable{image.place, image.size - image.place})
    for ref relocation in image.reached.addresses
    {
        var copy = deref relocation
        if copy.isFunction
        {
            // One that is being written cannot be called yet: its address is not a function.
            let place = image.places.tryFind(cast(u32, copy.target))
            if place == null or image.isStopped(place.value)
            {
                continue
            }

            copy.target = place.value
        }

        image.module.relocations.add(copy)
    }
}

// Returns the number of the compiler function a host stands for, or `U8.Max`.
private func runtimeCallOf(program: *const Program, host: u32)->u8
{
    for call in RuntimeCall where program.runtimeHosts[call] == host + 1
    {
        return cast(u8, call)
    }

    return Swag.U8.Max
}

private func runMath(request: *InterpreterHostCall, call: u8)
{
    const Kinds: [?] IntrinsicKind = [.Floor, .Ceil, .Round, .Trunc]
    var values: Array!{Operand}
    for bits in request.arguments
    {
        values.add(Operand.constant(Native.F64, bits))
    }

    let kind = Kinds[call - cast(u8, RuntimeCall.Floor)]
    request.result = cast #bit (u64, foldMath(kind, values.toSlice(), false))
}

// Reports why an evaluation did not end by itself.
private func reportStop(body: *Body, result: InterpreterResult, node: NodeId)->Operand
{
    var reason: String
    switch result.status
    {
    case .Trapped:       return reportTrap(body, result.trap, result.position, node)
    case .OutOfBudget:   reason = Format.toString("it does not end after % million instructions", StepLimit / 1_000_000)
    case .StackOverflow: reason = "its calls nest too deeply"
    case .BadAddress:    reason = "it uses the address of memory it does not own"
    case .HostMissing:   reason = "it calls a function that only the running program has"
    case .BadCall:       reason = "it calls an address that is not a function"
    default:             reason = "it was stopped"
    }

    body.report(.SemaErrCompilerError, node, {"because", reason})
    let place = stopPlace(body.program, result.position)
    if place.token != NoToken
    {
        body.program.reportToken(place.unit, .SemaNoteNotConstant, place.token)
    }

    return Operand.error()
}

private struct StopPlace
{
    unit:  u32
    token: TokenId = NoToken
}

// Finds the token where an evaluation stopped, unless it is in a library of the compiler.
private func stopPlace(program: *Program, position: u32)->StopPlace
{
    for ref unit, i in program.units where not unit.isOwn and position >= unit.base and position - unit.base < unit.source.count()
    {
        for ref token, j in unit.syntax.tokens.items where token.start == position - unit.base
        {
            return {cast(u32, i), cast(u32, j)}
        }
    }

    return {}
}

// Returns what a trap means, in the words of the runtime.
func trapText(trap: IrTrap)->string
{
    switch trap
    {
    case .Unreachable:  return "code marked as unreachable was reached"
    case .Assert:       return "assertion does not hold"
    case .Bounds:       return "index is outside the collection"
    case .DivideByZero: return "division by zero"
    case .Overflow:     return "integer overflow"
    case .NullAddress:  return "value is null"
    case .InvalidCast:  return "dynamic cast does not match the concrete type"
    case .Domain:       return "argument is outside the accepted domain"
    case .WrongCase:    return "cannot access the payload because a different tagged-union case is active"
    case .Uncaught:     return "uncaught runtime error"
    case .Breakpoint:   return "a breakpoint was reached without a debugger"
    }
}

// Returns the message that reports a trap.
func trapMessage(trap: IrTrap)->DiagnosticId
{
    switch trap
    {
    case .Assert:   return .SemaErrAssertFailed
    case .Uncaught: return .SemaErrCompilerPanic
    default:        return .SafetyErrRuntime
    }
}

// Reports a trap at the token where the evaluation stopped, or at the expression that asked for it.
private func reportTrap(body: *Body, trap: IrTrap, position: u32, node: NodeId)->Operand
{
    let id    = trapMessage(trap)
    let place = stopPlace(body.program, position)
    if place.token != NoToken
    {
        body.program.reportToken(place.unit, id, place.token, {"because", trapText(trap)})
    }
    else
    {
        body.report(id, node, {"because", trapText(trap)})
    }

    return Operand.error()
}

// ------------------------------------------------------------------------------------------------
// Results

impl ResultReader
{
    // Copies a value of type `type` at the address `source` to zeroed module data. Returns false when
    // it refers to memory that does not outlive the evaluation.
    mtd read(type: TypeId, source, target: u64)->bool
    {
        let types  = ref .program.types
        let record = deref types.get(type)
        switch types.storageKind(type)
        {
        case .Array:
            let size = types.sizeOf(record.element)
            for i in record.count
            {
                if not .read(record.element, source + i * size, target + i * size)
                {
                    return false
                }
            }

            return true

        case .Struct, .Record:
            let layout = deref types.structOf(type)
            for i in layout.fieldCount
            {
                let field = deref ref types.fields[layout.firstField + i]
                if not .read(field.type, source + field.offset, target + field.offset)
                {
                    return false
                }
            }

            return true

        case .String:
            return .readView(Native.U8, source, target, true)

        case .Slice:
            return .readView(record.element, source, target, false)

        case .Any:
            return .readDynamic(source, target)

        case .Interface:
            return .readAddress(.word(source), target) and .readAddress(.word(source + 8), target + 8)

        case .Closure:

            // The captured addresses have no meaning that something states.
            for i in ClosureCaptureSize / 8
            {
                if .word(source + 8 + i * 8) != 0
                {
                    return false
                }
            }

            return .readAddress(.word(source), target)

        case .Function, .Pointer, .BlockPointer, .CString:
            return .readAddress(.word(source), target)

        default:
            if not TypeTable.isAggregate(record.kind) and types.sizeOf(type) <= 8
            {
                var bits = 0_u64
                Swag.memcpy(ref bits, cast(*const u8, source), types.sizeOf(type))
                .program.writeData(target, types.sizeOf(type), bits)
                return true
            }

            return false
        }
    }

    private
    {
        mtd const word(address: u64)->u64 => deref cast(*const u64, address)

        // Copies a dynamic value with the value it refers to.
        mtd readDynamic(source, target: u64)->bool
        {
            let address = .word(source)
            let known   = .program.infos.types.tryFind(.word(source + 8) - #wrap .start)
            if address == 0 or known == null
            {
                return address == 0
            }

            let types = ref .program.types
            let type  = cast #wrap (u32, known.value)
            let info  = known.key
            let size  = types.sizeOf(type)
            if size > .room
            {
                return false
            }

            .room -= size
            let place = .program.addData(Math.max(size, 1), Math.max(cast(u64, types.get(type).align), 1))
            if not .read(type, address, place)
            {
                return false
            }

            .program.relocate(target, place)
            .program.relocate(target + 8, info)
            return true
        }

        // Copies an address, which keeps its meaning only in the data of the program.
        mtd readAddress(address, target: u64)->bool
        {
            let function = .run.functionAt(address)
            if function != NoValue
            {
                if .image.sources[function] == NoValue
                {
                    return false
                }

                .program.relocate(target, .image.sources[function], true)
                return true
            }

            let distance = address - #wrap .start
            let offset   = distance & (FarAway - 1)
            if offset < .image.dataSize and (distance == offset or .image.isShort and distance == offset + FarAway)
            {
                .program.relocate(target, offset)
                return true
            }

            // What is not an address of the interpreter is a plain number.
            if address < 4096
            {
                .program.writeData(target, 8, address)
                return true
            }

            return false
        }

        // Copies a string or a slice with its elements.
        mtd readView(element: TypeId, source, target: u64, isText: bool)->bool
        {
            let address = .word(source)
            let count   = .word(source + 8)
            if address == 0
            {
                .program.writeData(target + 8, 8, count)
                return count == 0
            }

            let size   = .program.types.sizeOf(element)
            let offset = address - #wrap .start
            var place  = 0_u64
            if count != 0
            {
                if size == 0 or count > .room / size
                {
                    return false
                }

                // The memory that the evaluation allocated goes away with it: what it holds is copied too.
                let limit = .image.size
                let isOwn = offset <= limit and count * size <= limit - offset
                if not isOwn and not .run.isAllowed(address, count * size)
                {
                    return false
                }

                .room -= count * size
                if isText
                {
                    place = .program.addText(Swag.makeString(cast([*] const u8, address), count))
                }
                else
                {
                    place = .program.addData(count * size, .program.types.get(element).align)
                    for i in count
                    {
                        if not .read(element, address + i * size, place + i * size)
                        {
                            return false
                        }
                    }
                }
            }

            .program.relocate(target, place)
            .program.writeData(target + 8, 8, count)
            return true
        }
    }
}
