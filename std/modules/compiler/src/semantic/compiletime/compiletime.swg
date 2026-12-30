#global internal
#global namespace Semantic

using Core

// Instructions that one evaluation at compile time can run.
private const StepLimit = 700_000_000_s64

// Instructions that it runs before the optimizer works on its code.
private const ShortSteps = 400_000_s64

// Bytes for the variables of an evaluation that needs more than the usual.
private const LongStack = 64_u64 * 1024 * 1024

// Instructions that all of those of a program can run.
const TotalSteps = 4_000_000_000_s64

// Bytes that the result of an evaluation can add to the module data.
private const ResultLimit = 64_u64 * 1024 * 1024

// Holds the part of the program that one evaluation runs.
private struct Image
{
    module:   IrModule                 // Host functions, and the functions once they are optimized
    code:     *IrFunction              // Computes the result
    sources:  Array!{u32}              // Functions it needs, by their index in the program. The first one is `code`
    versions: Array!{u64}              // Version of each one when it was added
    copies:   Array!{IrFunction}       // Code of those that are not the ones of the program
    copied:   HashTable!{u32, u32}     // Place of each one in `copies`
    places:   HashTable!{u32, u32}     // Place of each function of the program
    place:    u64                      // Where the first function writes the result
    size:     u64                      // Bytes of its data, with the result
    dataSize: u64                      // Bytes of the module data that belong to the program
    isPlain:  bool                     // The result holds no address of a function
    hasHosts: bool                     // The functions use those of the host
    isPart:   bool                     // It can lack functions that only the data refers to
    isAbsent: bool                     // The code can have read the address of one that it does not hold
    stopped:  Array!{bool}             // Tells the functions only the data refers to, which need one that is being written
    starts:   Array!{u32}              // Functions of the program that the code runs first, to start the modules
    unset:    u32 = NoValue            // First of the hosts that stand for the variables without a value, after those of the program
}

// Tells which functions an evaluation has besides those that its code names.
//
// The data of a program with interfaces leads to most of its functions, and an evaluation calls few of them. It starts without
// any, and each one that it calls is added for the next try, with those of the same tables.
private struct ImageExtent
{
    asked:   Array!{u32}       // Functions that only the data refers to, by their index in the module
    turns:   u64               // Number of times that it started again
    isWide:  bool              // It has those that the values named by its code hold: methods of a table, operations of a type
    isWhole: bool              // It has all of them
    isShort: bool              // The last try did not end well, perhaps because one was missing
    isLong:  bool              // The last try was long
    missing: u32 = NoValue     // The one that it called, when this is why
}

private impl ImageExtent
{
    // Prepares the next try, after one that was short of a function.
    mtd grow(program: *const Program)
    {
        const MaxTurns = 16_u64
        .turns += 1
        if .missing == NoValue or .turns > MaxTurns or .asked.contains(.missing) or .isLong and .isWide
        {
            .isWhole = true
            return
        }

        // The next turns must be few when each one is long.
        .isWide = .isLong

        // What calls a method of an object soon calls the others: what allocates also frees.
        for ref item in program.module.relocations where item.isFunction and item.target == .missing
        {
            const WordSize = 8_u64
            var place = item.offset
            while place >= WordSize and leadsToFunction(program, place - WordSize)
            {
                place -= WordSize
            }

            while leadsToFunction(program, place)
            {
                .asked.addOnce(cast(u32, (unwrap program.relocationAt(place)).target))
                place += WordSize
            }
        }
    }

    // Returns whether the data holds the address of a function at `offset`.
    func leadsToFunction(program: *const Program, offset: u64)->bool
    {
        let known = program.relocationAt(offset)
        return known != null and known.isFunction
    }
}

// Keeps the functions that long evaluations optimized, for the next ones.
struct OptimizedFunctions
{
    functions: Array!{IrFunction}       // Their code, which names the functions that it calls by their index in the program
    versions:  Array!{u64}              // Version of each one
    places:    HashTable!{u32, u32}     // Place of each function of the program
}

impl OptimizedFunctions
{
    // Forgets every function.
    mtd clear()
        where ends .functions
    {
        .functions.clear()
        .versions.clear()
        .places.clear()
    }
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

    // Returns the same for a function that the code names.
    mtd const stops(target: u32)->bool => .isStopped(.places.find(target).value)

    // Returns the code of a function, which names the others by their index in the program.
    mtd const functionAt(program: *const Program, place: u32)->*const IrFunction
    {
        if .copied.count != 0
        {
            if let known = .copied.tryFind(place)
            {
                return ref .copies[known.value]
            }
        }

        return place == 0 ? .code : ref program.module.functions[.sources[place]]
    }

    // Returns a copy of the code of a function, which replaces it.
    mtd copyOf(program: *const Program, place: u32)->*IrFunction
    {
        if not .copied.contains(place)
        {
            var copy = #copy deref .functionAt(program, place)
            .copied.add(place, cast(u32, .copies.count))
            .copies.add(#move copy)
        }

        return ref .copies[.copied.find(place).value]
    }

    // Lists the code of every function, until one is written in the program.
    mtd const listFunctions(program: *const Program, functions: *Array!{*const IrFunction})
    {
        functions.clear()
        for i in cast(u32, .sources.count)
        {
            functions.add(.functionAt(program, i))
        }
    }
}

// Stands for the address of a function that an image does not hold, with its index in the program. Nothing is
// there, so that a program can compare it and copy it, but not call it.
private const AbsentFunction  = 0x7FF0_0000_0000_0000_u64
private const AbsentTokenSize = 16_u64

// Stands for the variables around a constant expression, whose code never runs once it uses one of them.
private struct StandIn
{
    address:   IrValue = NoValue     // Address of a slot as large as the largest of those in memory
    registers: [7] IrValue           // Register of each machine type plus one, or zero
}

private impl StandIn
{
    // Returns what a variable whose value is `value` is replaced by.
    mtd valueFor(body: *Body, value: Operand)->Operand
    {
        let builder = ref body.builder
        if value.kind == .Place
        {
            let size = cast(u32, Math.max(body.sizeOf(value.type), 1))
            if .address == NoValue
            {
                .address = builder.addSlot(size, 16)
            }

            let slot = ref builder.target.slots[0]
            slot.size = Math.max(slot.size, size)
            return Operand.place(value.type, .address)
        }

        let isPair = body.isPair(value.type)
        let type   = isPair ? IrType.I64 : body.irType(value.type)
        let known  = ref .registers[cast(u8, type)]
        if deref known == 0
        {
            deref known = builder.newValue(type) + 1
        }

        let register = deref known - 1
        return Operand.value(value.type, register, isPair ? register : NoValue)
    }
}

// Reads the result of an evaluation from the memory of the interpreter.
struct ResultReader
{
    program: *Program                 // Receives the constants
    run:     *Interpreter             // Ran the evaluation, without `native`
    native:  maybe *NativeRun         // Ran it as machine code
    image:   *const Image             // What it ran
    start:   u64                      // Address of the module data
    keeps:   bool                     // The variables of what ran still hold their values
    isWhole: bool                     // Reads the variables of the program, whose addresses stay the same
    room:    u64 = ResultLimit        // Bytes that can still be added
    copies:  Array!{PointedValue}     // Values that the pointers of the result lead to
    copyOf:  HashTable!{u64, u64}     // The last of them for each address
    memory:  maybe *const CompilerMemory = null     // What the evaluation allocated
    inUnion: bool                     // Another field can show the same bytes as an address
    refusal: ReadRefusal
    doubts:  Array!{u64}     // Places in the evaluation of the numbers that are also addresses of its memory
}

// Tells why the result of an evaluation cannot be a constant.
enum ReadRefusal: u8
{
    NotStatic     // It leads to memory that goes away
    Address       // It has a number made from an address
    Absent        // It has a number that can stand for a function which the image does not hold
}

// Tells where the data has the copy of a value that an evaluation allocated.
struct PointedValue
{
    address:  u64        // Address in the evaluation
    type:     TypeId     // Type of the value
    count:    u64        // Number of values side by side
    place:    u64        // Place of its copy
    previous: u64        // The one before at the same address, or `U64.Max`
}

// ------------------------------------------------------------------------------------------------
// Constant expressions

// Reports a field that a constant takes from another one, when what it leads to is only known by the running program.
private func checkField(body: *Body, value: Operand, node: NodeId)->bool
{
    let program = body.program
    let name    = body.tree().child(node, Slot.MemberAccessExpr.Name)
    if value.kind == .Function
    {
        body.report(.SemaErrExprNotConst, node)
        body.report(.SemaNoteNotConstant, name, {"sym", program.names.get(body.nameOf(name))}, {"a-sym-fam", "a variable"})
        return false
    }

    let isAddress = value.kind == .Data and
                    TypeTable.isAddress(body.kindOf(value.type)) and
                    value.bits < program.module.data.count
    if isAddress and not program.module.variables[program.dataMap.indexOf(value.bits)].isConstant
    {
        body.report(.SemaErrCstStructMemberType, name, {"type", program.typeName(value.type)})
        return false
    }

    return true
}

// Returns the constant that `value` stands for, running the code written so far when it needs it.
//
// The body, which only evaluates constants, starts again without instructions.
func requireKnown(body: *Body, value: Operand, node: NodeId)->Operand
{
    if body.isConstant and
       (value.kind == .Data or value.kind == .Function) and
       body.tree().kindOf(node) == .MemberAccessExpr and
       not checkField(body, value, node)
    {
        return Operand.error()
    }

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
        return rejectNotConst(body, node)
    }

    return runExpression(body, value, node)
}

// Prepares the evaluation of a constant inside the code of `outer`, whose names it sees.
//
// A variable has no value there: `usedVariable` tells afterwards whether one was needed.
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
    body.locals.reserve(outer.locals.count + 4)
    body.locals.add(outer.locals.toSlice())
    var stand: StandIn
    for ref local in body.locals
    {
        local.isUsed = false
        if local.known.isKnown()
        {
            local.value = local.known
        }
        else if local.value.isValue() and not local.value.isKnown()
        {
            let flags = local.value.flags
            local.value       = stand.valueFor(ref body, local.value)
            local.value.flags = flags
        }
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
    if type == Native.Invalid and isLiteral(outer.tree().kindOf(node))
    {
        // It needs neither code nor names. A name gives it the type that a variable would have.
        let value = evaluate(outer, node)
        return name != 0 ? settle(outer, value, node) : value
    }

    var body  = openConstant(outer)
    let value = evaluateInitial(ref body, node, type, name)

    // A name gives a literal the type that a variable would have.
    let result = requireKnown(ref body, name != 0 ? settle(ref body, value, node) : value, node)
    closeConstant(outer, ref body)
    return result
}

// Returns whether a node is a value written as it is, without a suffix.
func isLiteral(kind: AstKind)->bool
{
    switch kind
    {
    case .BoolLiteral, .IntegerLiteral, .HexaLiteral, .BinaryLiteral,
         .FloatLiteral, .CharacterLiteral, .StringLiteral:
        return true

    default: return false
    }
}

// Returns whether a call has a value at compile time: its arguments are constants, and what it runs neither reads the
// variables of the program nor needs the host.
func isPureCall(outer: *Body, node: NodeId)->bool
{
    let kind = outer.tree().kindOf(insideParens(outer.tree(), node))
    if kind != .CallExpr
    {
        return false
    }

    let tried = beginAttempt(outer.program)
    var body  = openConstant(outer)
    body.isPure = true
    let value = requireKnown(ref body, evaluate(ref body, node), node)
    endAttempt(outer.program, tried)
    return value.isKnown()
}

// Evaluates `#run value` or `#run { ... }`.
func evaluateRun(outer: *Body, node: NodeId, expected: TypeId)->Operand
{
    // One that changed variables does it once, however many times its value is asked for.
    let program = outer.program
    let place   = RunPlace{outer.unit, node, outer.function, outer.parent, outer.expansion}
    for ref known in program.changingRuns where known.place == place
    {
        return known.value
    }

    let count  = program.changeCount
    let result = evaluateRunOnce(outer, node, expected)
    if program.changeCount != count and result.isKnown()
    {
        program.changingRuns.add({place, result})
    }

    return result
}

private func evaluateRunOnce(outer: *Body, node: NodeId, expected: TypeId)->Operand
{
    let program = outer.program
    let inner   = outer.tree().slot(node, 0)
    var body    = openConstant(outer)
    body.readsGlobals = true
    body.keepsWrites  = true
    if outer.tree().kindOf(node) == .CompilerRunExpr
    {
        var given = evaluate(ref body, inner, expected)
        if given.kind == .Nothing
        {
            closeConstant(outer, ref body)
            return outer.reject(.SemaErrRunExprVoid, inner)
        }

        if not given.isValue() and not given.isError()
        {
            given = rejectNonValue(ref body, given, inner)
        }

        let value  = settle(ref body, given, inner)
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
        before: firstNode(outer.tree(), node) - 1,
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
        return body.reject(.SemaErrRunExprVoid, node)
    }

    // The program itself never runs the block.
    body.runsBlock = true
    let result  = requireKnown(ref body, value, node)
    let builder = ref body.builder
    builder.start("#run", .Void)
    builder.trap(.Unreachable)
    builder.finish()
    deref ref program.module.functions[program.function(index).target] = #move builder.target
    return result
}

// ------------------------------------------------------------------------------------------------
// Running

// Runs the instructions of a body, which compute `value`, and returns the result as a constant.
func runExpression(body: *Body, value: Operand, node: NodeId)->Operand
{
    let program = body.program
    for i in body.outerCount
    {
        let known = ref body.locals[i]
        if known.isUsed and known.value.isValue() and not known.value.isKnown()
        {
            body.builder.start("", .Void)
            return rejectNotConst(body, node)
        }
    }

    // The result is written after the module data.
    let record = deref body.typeOf(value.type)
    var place  = Memory.align(program.module.data.count, 16)
    if record.size > ResultLimit
    {
        body.builder.start("", .Void)
        return body.unsupported(node, "a compile-time value this large")
    }

    if body.builder.isDead
    {
        body.builder.start("", .Void)
        return rejectNotConst(body, node)
    }

    let address = body.builder.compute(.GlobalAddress, .I64, imm: place)
    body.store(Operand.place(value.type, address), value)
    body.builder.leave()
    body.builder.finish()
    var code = #move body.builder.target
    body.builder.start("", .Void)

    var extent: ImageExtent
    for
    {
        let result = runImage(body, value, node, ref code, ref place, ref extent)
        if not extent.isShort
        {
            return result
        }

        extent.grow(program)
    }
}

// Runs `code`, which writes `value` at the offset `place` after the module data, and returns the result.
// The place moves when the module data grows.
//
// Unless `extent` asks for the whole image, the functions that only the data refers to can be missing. It then receives
// whether the evaluation did not end well, perhaps for that reason.
private func runImage(body: *Body, value: Operand, node: NodeId, code: *IrFunction, place: *u64, extent: *ImageExtent)->Operand
{
    let program = body.program
    let record  = deref body.typeOf(value.type)
    var started: IrFunction
    var image   = Image{code: code}
    extent.isShort = false
    extent.isLong  = false
    extent.missing = NoValue
    image.dataSize = program.module.data.count
    image.place    = deref place
    image.sources.add(NoValue)
    image.versions.add(0)
    let kind = program.types.storageKind(value.type)
    image.isPlain = TypeTable.isNumeric(kind) or
                    kind == .Bool or
                    kind == .Rune or
                    kind == .String or
                    kind == .Enum or
                    isInfoPointer(program, value.type)
    if not gather(body, ref image, extent, node)
    {
        return Operand.error()
    }

    if not body.readsGlobals
    {
        let isHosted = body.isPure and image.hasHosts
        let used     = isHosted ? 0_u32 : usedVariable(program, ref image)
        if isHosted or used != 0
        {
            return rejectNotConst(body, node, used)
        }
    }

    // A function that always fails is not run: its mistake is reported where it is.
    var analyzer: ValueAnalyzer
    for source in image.sources where source != NoValue
    {
        if reportFunctionValues(program, program.owners[source], ref analyzer)
        {
            return Operand.error()
        }
    }

    // The modules start first, when what the expression uses depends on it.
    if program.runs.isEmpty()
    {
        var starts = startsOf(body, ref image)
        if not starts.isEmpty()
        {
            started = #copy deref code
            callStarts(program, ref started, starts.toSlice(), endOfResult(image.place, record.size))
            image = Image{code: ref started, place: image.place, dataSize: image.dataSize, isPlain: image.isPlain, starts: #move starts}
            image.sources.add(NoValue)
            image.versions.add(0)
            if not gather(body, ref image, extent, node)
            {
                return Operand.error()
            }
        }
    }

    // Lowering what the expression calls can have added constants.
    let moved = Memory.align(program.module.data.count, 16)
    moveResult(code, image.place, moved)
    if not image.starts.isEmpty()
    {
        moveResult(image.code, image.place, moved)
    }

    deref place              = moved
    image.place              = moved
    image.size               = image.starts.isEmpty() ? moved + record.size : endOfResult(moved, record.size) + 4
    image.dataSize           = program.module.data.count
    image.module.interpreted = program.module.interpreted
    image.module.dataAlign   = program.module.dataAlign
    if image.hasHosts
    {
        image.module.hosts = program.module.hosts
    }

    // Most evaluations read a few bytes of all that their data refers to.
    let source = ref image
    let fill:        InterpreterFill = func|program, source|(running, target, offset, size) { fillData(program, source, running, target, offset, size) }
    var interpreter: Interpreter
    var functions:   Array!{*const IrFunction}
    image.listFunctions(program, ref functions)
    let known   = ref image.places
    let isValid = isValidImage(program, ref image, functions.toSlice())
    if isValid and not program.unset.isEmpty()
    {
        guardUnset(program, ref image, program.runs.isEmpty() ? program.units[body.unit].module : NoValue)
        image.listFunctions(program, ref functions)
    }

    let list = functions.toSlice()
    if not isValid or
       not interpreter.loadWith(ref image.module, image.size, fill, {runsLong: false}, list, known).isValid()
    {
        if image.isPart
        {
            extent.isShort = true
            return Operand.error()
        }

        // The code that uses a declaration already reported is not complete.
        return program.errors != 0 ? Operand.error() : body.unsupported(node, "this compile-time evaluation")
    }

    var memory: CompilerMemory
    memory.canPrint = canPrint(body, code)
    defer memory.release()
    bindHosts(program, ref image, ref interpreter, ref memory)
    var limit = Math.min(StepLimit, program.steps)
    interpreter.budget = Math.min(limit, ShortSteps)
    var result = interpreter.call(0, [])
    var used   = Math.min(limit, ShortSteps) - interpreter.budget
    var options: InterpreterOptions
    if result.status == .StackOverflow
    {
        // A variable can be larger than what most evaluations need.
        options.stackSize = LongStack
        discard interpreter.loadWith(ref image.module, image.size, fill, {stackSize: LongStack, runsLong: false}, list, known)
        startAgain(program, ref image, ref interpreter, ref memory)
        interpreter.budget = Math.min(limit, ShortSteps)
        result = interpreter.call(0, [])
        used   += Math.min(limit, ShortSteps) - interpreter.budget
    }

    var isPartial: bool
    while result.status == .OutOfBudget and (isPartial or limit > ShortSteps and image.module.functions.isEmpty())
    {
        if program.system != #os and (not program.runs.isEmpty() or callsForeign(program, ref image))
        {
            // No machine code can take over in a program for another system.
            limit = program.steps
        }

        // What is long to run is worth optimizing. Nothing outside of the image has changed, so it starts again. A
        // program that never ends gets every function optimized before that is said.
        var isWanted: Array!{bool}
        isPartial = not isPartial and findWanted(program, ref image, ref interpreter, ref isWanted)
        image.module.functions.clear()
        optimizeImage(program, ref image, isWanted.toSlice(), ref options)
        discard interpreter.loadWith(ref image.module, image.size, fill, options)
        startAgain(program, ref image, ref interpreter, ref memory)
        interpreter.budget = limit
        let start = result.position
        result = interpreter.call(0, [])
        if result.status == .StackOverflow and options.stackSize != LongStack
        {
            // The short evaluation did not get as far as the variable that is large.
            options.stackSize = LongStack
            discard interpreter.loadWith(ref image.module, image.size, fill, options)
            startAgain(program, ref image, ref interpreter, ref memory)
            interpreter.budget = limit
            result = interpreter.call(0, [])
        }

        used += isPartial and result.status == .OutOfBudget ? 0 : limit - interpreter.budget
        if result.status == .OutOfBudget
        {
            // The optimizer can lose the place of what never ends.
            result.position = start
        }
    }

    program.steps -= used
    extent.isLong = used > ShortSteps

    // What the program runs when it is compiled can be long, unlike a constant. A device has the interpreter only: a
    // program compiles its shaders on several threads while it runs, and machine code would need its signals and one turn
    // for all of them.
    let isStart = isStarting(ref image, ref interpreter, record.size)
    let isLong  = result.status == .OutOfBudget and (isStart or not program.runs.isEmpty())
    if (isLong or result.status == .HostMissing) and
       program.system == #os and
       not program.machine.isDevice and
       (isLong or callsForeign(program, ref image))
    {
        if not body.readsGlobals and callsRuntimeOnly(program, code)
        {
            return rejectNotConst(body, node)
        }

        memory.release()
        return runNative(body, value, node, ref image, ref interpreter, ref memory, extent)
    }

    if not result.isFinished() and image.isPart and image.isAbsent
    {
        let absent = interpreter.refused - #wrap AbsentFunction
        if result.status == .BadCall and
           absent % AbsentTokenSize == 0 and
           absent / AbsentTokenSize < program.module.functions.count
        {
            extent.missing = cast(u32, absent / AbsentTokenSize)
        }

        extent.isShort = true
        return Operand.error()
    }

    if program.observed != null
    {
        if result.isFinished()
        {
            var reader = ResultReader{program, ref interpreter, null, ref image, cast(u64, interpreter.dataAddress()), false, true, memory: ref memory}
            keepVariables(body, ref reader)
        }
        else if result.status == .HostMissing
        {
            interpreter.touch(moved, record.size)
            discard leaveStart(program, interpreter.dataAddress(moved))
        }

        return Operand.nothing()
    }

    interpreter.touch(moved, record.size)
    if result.status == .HostMissing and leaveStart(program, interpreter.dataAddress(moved))
    {
        return Operand.nothing()
    }

    // It cannot start here: the expression runs without it, and stops where it needs what this one computes.
    if result.status == .HostMissing and isStart and program.system != #os
    {
        let marker = deref cast(*const u32, interpreter.dataAddress(endOfResult(moved, record.size)))
        if leaveStart(program, image.starts[marker])
        {
            return runImage(body, value, node, code, place, extent)
        }
    }

    let at = placeOfRun(body, interpreter.dataAddress(moved), node)
    if not tellPrinted(body, ref memory, at)
    {
        return Operand.error()
    }

    for ref message in memory.messages
    {
        reportMessage(body, message, at)
    }

    if not result.isFinished()
    {
        return result.status == .HostStopped and memory.hasPanic ? reportPanic(body, ref memory, at) : reportStop(body, result, at, nameOfMissing(ref image, ref interpreter), limit, interpreter.missing >= image.unset)
    }

    var reader = ResultReader{program, ref interpreter, null, ref image, cast(u64, interpreter.dataAddress()), body.runsBlock, not program.runs.isEmpty(), memory: ref memory}
    if not program.runs.isEmpty()
    {
        keepVariables(body, ref reader)
        return Operand.nothing()
    }

    let offset = program.addData(record.size, record.align)
    if not reader.readResult(value.type, reader.start + moved, offset)
    {
        if reader.refusal == .Absent
        {
            extent.isShort = true
            return Operand.error()
        }

        return rejectResult(body, ref reader, node)
    }

    if not reader.doubts.isEmpty() or used <= ShortSteps and readsDigits(program, ref image) and not callsForeign(program, ref image)
    {
        // An address is not a number that the program can keep: the result must be the same with the memory elsewhere.
        // What a library gives, such as the time, can change between the two evaluations.
        var second: Interpreter
        var other:  CompilerMemory
        defer other.release()
        other.canPrint = memory.canPrint
        second.standApart(ref interpreter)
        discard second.loadWith(ref image.module, image.size, fill, {stackSize: options.stackSize, runsLong: used > ShortSteps}, list, known)
        bindHosts(program, ref image, ref second, ref other)
        second.budget = Math.max(used, ShortSteps)
        let again = second.call(0, [])
        second.touch(moved, record.size)
        var comparer = ResultComparer{program: program, first: ref interpreter, second: ref second, memory: ref memory, other: ref other}
        if not again.isFinished() or
           not comparer.haveSameNumbers(reader.doubts.toSlice(), image.size) or
           not comparer.isSame(value.type, cast(u64, interpreter.dataAddress(moved)), cast(u64, second.dataAddress(moved)))
        {
            reader.refusal = .Address
            return rejectResult(body, ref reader, node)
        }
    }

    keepWrites(body, ref reader)
    return body.loadData(value.type, offset)
}

// Changes where the code writes its result.
private func moveResult(function: *IrFunction, place, moved: u64)
{
    for ref inst in function.code where inst.op == .GlobalAddress and inst.imm >= place
    {
        inst.imm = moved + (inst.imm - place)
    }
}

// Returns where an evaluation notes which start it runs, after its result.
private func endOfResult(place, size: u64)->u64 => Memory.align(place + size, 4)

// Returns whether an evaluation stopped before the end of the functions that start the modules.
private func isStarting(image: *const Image, interpreter: *Interpreter, size: u64)->bool
{
    if image.starts.isEmpty()
    {
        return false
    }

    let marker = endOfResult(image.place, size)
    interpreter.touch(marker, 4)
    return deref cast(*const u32, interpreter.dataAddress(marker)) < image.starts.count
}

// Lists the functions that must run before the code of an image, for the variables of other modules that it uses.
private func startsOf(body: *Body, image: *Image)->Array!{u32}
{
    let program = body.program
    let module  = program.units[body.unit].module
    var used:    HashSet!{u64}
    var waiting: Array!{u32}
    var isSeen:  Array!{bool}
    isSeen.resize(image.sources.count)
    waiting.add(0)
    isSeen[0] = true
    while not waiting.isEmpty()
    {
        for ref inst in image.functionAt(program, waiting.popBack()).code
        {
            if inst.op == .GlobalAddress and inst.imm < image.dataSize
            {
                let start = program.dataMap.starts[program.dataMap.indexOf(inst.imm)]
                let known = program.variables.tryFind(start)
                if known != null
                {
                    let unit = ref program.units[program.symbols[known.value].unit]
                    if unit.isLazy and not unit.isOwn and unit.module != module
                    {
                        used.add(start)
                    }
                }
            }
            else if inst.op == .Call or inst.op == .FuncAddress
            {
                let place = image.places.tryFind(inst.a)
                if place != null and not isSeen[place.value]
                {
                    isSeen[place.value] = true
                    waiting.add(place.value)
                }
            }
        }
    }

    return used.isEmpty() ? {} : chooseStarts(program, module, ref used, not program.ranImports)
}

// Calls functions before the code of `function`, and notes which one runs at `marker`.
private func callStarts(program: *Program, function: *IrFunction, starts: [..] const u32, marker: u64)
{
    let position = function.code[0].position
    let address  = function.addValue(.I64)
    var code: Array!{IrInst}
    code.add({op: .GlobalAddress, type: .I64, dst: address, a: NoValue, b: NoValue, position: position, imm: marker})
    for i in starts.count + 1
    {
        let number = function.addValue(.I32)
        code.add({op: .Const, type: .I32, dst: number, a: NoValue, b: NoValue, position: position, imm: i})
        code.add({op: .Store, type: .I32, dst: NoValue, a: address, b: number, position: position})
        if i != starts.count
        {
            code.add({op: .Call, type: .Void, dst: NoValue, a: targetOf(program, starts[i]), b: cast(u32, function.arguments.count), position: position})
        }
    }

    let count = cast(u32, code.count)
    code.add(function.code.toSlice())
    function.code = #move code
    function.blocks[0].count += count
    for i in 1 until function.blocks.count
    {
        function.blocks[i].first += count
    }
}

// Keeps what an evaluation printed, for whoever compiles the program. Only `#run` and a function with `Swag.ConstExpr`
// can print: this reports the others and returns false.
private func tellPrinted(body: *Body, memory: *CompilerMemory, node: NodeId)->bool
{
    if memory.printed.isEmpty()
    {
        return true
    }

    if not memory.canPrint
    {
        discard rejectNotConst(body, node)
        return false
    }

    let program = body.program
    program.printed.append(memory.printed.toString())
    if not program.runs.isEmpty() and not program.units[program.functions[program.runs.back()].unit].isLazy
    {
        program.printedRuns.append(memory.printed.toString())
    }

    memory.printed.clear()
    return true
}

// Returns whether an evaluation can print: it is a `#run`, or it calls itself a function with `Swag.ConstExpr`.
private func canPrint(body: *const Body, code: *const IrFunction)->bool
{
    let program = body.program
    for ref inst in code.code where inst.op == .Call
    {
        if program.functions[program.owners[inst.a]].attributes.flags & .ConstExpr
        {
            return true
        }
    }

    return body.readsGlobals
}

// Returns whether the code of an image calls a function of a shared library.
private func callsForeign(program: *const Program, image: *const Image)->bool
{
    for i in cast(u32, image.sources.count)
    {
        for ref inst in image.functionAt(program, i).code where inst.op == .CallHost
        {
            if inst.a < program.module.hosts.count and program.module.hosts[inst.a].library.length != 0
            {
                return true
            }
        }
    }

    return false
}

// Returns whether an expression outside of `#run` calls itself a foreign function without `Swag.ConstExpr`.
private func callsRuntimeOnly(program: *const Program, code: *const IrFunction)->bool
{
    for ref inst in code.code where inst.op == .CallHost
    {
        for ref known in program.foreignHosts where known.host == inst.a and not (program.functions[known.function].attributes.flags & .ConstExpr)
        {
            return true
        }
    }

    return false
}

// Runs an image as machine code, and returns the result. Nothing outside of the image has changed yet.
// Gives to machine code the values of the program that its functions lead to: the whole data takes much longer to copy than
// most of what runs here. `absent` stands for the functions that it does not hold.
private func giveData(program: *Program, image: *Image, native: *NativeRun, absent: u32)
{
    var functions: Array!{*const IrFunction}
    var reached:   Array!{IrRelocation}
    for ref function in image.module.functions
    {
        functions.add(function)
    }

    // The last one is `absent`, which only stops.
    image.sources.add(NoValue)
    reachData(program, ref reached, functions.toSlice(), image.sources.toSlice(), image.place, withTypes: true)
    discard image.sources.popBack()
    let map  = ref program.dataMap
    let data = program.module.data.toSlice()
    for mark, i in map.marks where mark == map.search
    {
        let start = map.starts[i]
        let end   = i + 1 < map.starts.count ? map.starts[i + 1] : data.count
        native.give(start, data[start until end])
    }

    for ref item in reached
    {
        var address = cast(u64, native.dataAddress(item.isFunction ? 0 : item.target))
        if item.isFunction
        {
            let target = cast(u32, item.target)
            let known  = image.places.tryFind(target)
            if program.function(program.owners[target]).bodyState == .Running
            {
                continue
            }

            if known == null and image.isPart and isAvailable(program, target)
            {
                // Calling it stops the evaluation.
                image.isAbsent = true
                address        = AbsentFunction + target * AbsentTokenSize
            }
            else
            {
                address = native.functionAddress(known != null and not image.isStopped(known.value) ? known.value : absent)
            }
        }

        native.link(item.offset, address, item.parts)
    }

    for place in [contextPlace(program, "__isCompiler"), image.module.interpreted - #wrap 1] where place != Swag.U64.Max
    {
        deref cast(*u8, native.dataAddress(place)) = 1
    }
}

private func runNative(body: *Body, value: Operand, node: NodeId, image: *Image, interpreter: *Interpreter, memory: *CompilerMemory, extent: *ImageExtent)->Operand
{
    let program = body.program
    let record  = deref body.typeOf(value.type)
    let module  = ref image.module
    if module.functions.isEmpty()
    {
        for i in cast(u32, image.sources.count)
        {
            module.functions.add(renamed(image, image.functionAt(program, i)))
        }
    }

    // Stands for the functions that cannot run yet, whose address the data can hold.
    let absent = cast(u32, module.functions.count)
    module.functions.add(#copy module.functions[0])
    disable(ref module.functions[absent])
    module.data.resizeUninitialized(image.size)
    var native = NativeRun{memory: memory, dataSize: image.size, workers: program.workers}
    var trap: JitTrap
    native.begin()
    defer native.end()
    if native.compile(module)
    {
        giveData(program, image, ref native, absent)
        trap = native.run()
    }

    if image.isAbsent and (trap.reason != .None or native.why.length != 0)
    {
        extent.isShort = true
        return Operand.error()
    }

    program.asksSystem = program.asksSystem or native.askedSystem()
    if program.observed != null
    {
        if native.why.length == 0 and trap.reason == .None
        {
            var reader = ResultReader{program, interpreter, ref native, image, cast(u64, native.dataAddress(0)), false, true, memory: memory}
            keepVariables(body, ref reader)
        }

        return Operand.nothing()
    }

    if native.why.length
    {
        return body.reject(.SemaErrCompilerError, node, {"because", native.why})
    }

    let at = placeOfRun(body, native.dataAddress(image.place), node)
    if not tellPrinted(body, memory, at)
    {
        return Operand.error()
    }

    for ref message in memory.messages
    {
        reportMessage(body, message, at)
    }

    switch trap.reason
    {
    case .None: break
    case .Trap: return reportTrap(body, trap.code, trap.position, at)
    case .Host where memory.hasPanic: return reportPanic(body, memory, at)
    case .Host: return reportStop(body, {status: .HostMissing, position: NoValue}, at)
    case .StackOverflow: return reportStop(body, {status: .StackOverflow, position: trap.position}, at)
    }

    var reader = ResultReader{program, interpreter, ref native, image, cast(u64, native.dataAddress(0)), body.runsBlock, not program.runs.isEmpty(), memory: memory}
    if not program.runs.isEmpty()
    {
        keepVariables(body, ref reader)
        return Operand.nothing()
    }

    let offset = program.addData(record.size, record.align)
    if not reader.readResult(value.type, reader.start + image.place, offset)
    {
        if image.isAbsent
        {
            extent.isShort = true
            return Operand.error()
        }

        return rejectResult(body, ref reader, node)
    }

    keepWrites(body, ref reader)
    return body.loadData(value.type, offset)
}

// Returns whether a function of an image can take an address for a number.
private func readsDigits(program: *const Program, image: *const Image)->bool
{
    for i in cast(u32, image.sources.count) where image.functionAt(program, i).readsDigits
    {
        return true
    }

    return false
}

// Reports the result of an evaluation that cannot be a constant.
private func rejectResult(body: *Body, reader: *const ResultReader, node: NodeId)->Operand
{
    return reader.refusal == .Address
           ? body.reject(.SemaErrExprNotConst, node, {"because", "its result is a number made from an address, which is only known when the program runs"})
           : body.reject(.SemaErrConstantStorageNotStatic, node)
}

// Returns a copy of the code of a function that names the others by their place in the image.
private func renamed(image: *const Image, source: *const IrFunction)->IrFunction
{
    var function = #copy deref source
    for ref inst in function.code where inst.op == .Call or inst.op == .FuncAddress
    {
        inst.a = image.places.find(inst.a).value
    }

    return function
}

// Checks the functions of an image that no evaluation has checked yet.
private func isValidImage(program: *Program, image: *const Image, functions: [..] *const IrFunction)->bool
{
    for source, i in image.sources
    {
        if source == NoValue
        {
            if not verifyCode(ref program.module, functions[i], cast(u32, i), image.size).isValid()
            {
                return false
            }

            continue
        }

        let info = program.function(program.owners[source])
        if info.verified == image.versions[i] + 1
        {
            continue
        }

        if not verifyCode(ref program.module, functions[i], cast(u32, i), image.size).isValid()
        {
            return false
        }

        if not image.isStopped(cast(u32, i))
        {
            info.verified = image.versions[i] + 1
        }
    }

    return verifyModule(ref image.module).isValid()
}

// Finds the functions that the start of an evaluation called, and those that their code names. Returns whether
// there are others: the data of a program with interfaces leads to most of its functions, and few of them run.
private func findWanted(program: *Program, image: *const Image, interpreter: *const Interpreter, isWanted: *Array!{bool})->bool
{
    var waiting: Array!{u32}
    isWanted.resize(image.sources.count)
    for i in cast(u32, image.sources.count) where interpreter.hasRun(i)
    {
        isWanted[i] = true
        waiting.add(i)
    }

    var count = 0_u64
    while not waiting.isEmpty()
    {
        count += 1
        for ref inst in image.functionAt(program, waiting.popBack()).code where inst.op == .Call or inst.op == .FuncAddress
        {
            let place = image.places.find(inst.a).value
            if not isWanted[place]
            {
                isWanted[place] = true
                waiting.add(place)
            }
        }
    }

    return count != image.sources.count
}

// Writes the functions of an image in its module, then optimizes those of `isWanted`, or all without it, except the ones
// that another evaluation optimized. It fills the options that depend on the functions.
private func optimizeImage(program: *Program, image: *Image, isWanted: [..] const bool, options: *InterpreterOptions)
{
    // What was done to a function that cannot run yet is not the code of the program.
    let isShared = image.stopped.isEmpty() and image.unset == NoValue
    let known    = ref program.optimized
    var isDone: Array!{bool}
    if isShared
    {
        findOptimized(program, known, image, ref isDone)
    }

    for source, i in image.sources
    {
        let place    = cast(u32, i)
        var function = renamed(image, isShared and isDone[i] ? ref known.functions[known.places.find(source).value] : image.functionAt(program, place))
        if function.name == "Swag.multiplyWide"
        {
            function.isKept      = true
            options.wideMultiply = place
        }

        image.module.functions.add(#move function)
    }

    if not isShared
    {
        optimizeModule(ref image.module, .Full)
        return
    }

    for i in isDone.count
    {
        isDone[i] = isDone[i] or isWanted.count != 0 and not isWanted[i]
    }

    optimizeModule(ref image.module, .Full, isDone: isDone.toSlice())
    for source, i in image.sources where source != NoValue and not isDone[i]
    {
        var function = #copy image.module.functions[i]
        for ref inst in function.code where inst.op == .Call or inst.op == .FuncAddress
        {
            inst.a = image.sources[inst.a]
        }

        if let place = known.places.tryFind(source)
        {
            deref ref known.functions[place.value] = #move function
            known.versions[place.value] = image.versions[i]
            continue
        }

        known.places.add(source, cast(u32, known.functions.count))
        known.functions.add(#move function)
        known.versions.add(image.versions[i])
    }
}

// Tells which functions of an image are already optimized, with all those that they can call: their code can
// hold a part of these.
private func findOptimized(program: *const Program, known: *const OptimizedFunctions, image: *const Image, isDone: *Array!{bool})
{
    for source, i in image.sources
    {
        let place = source == NoValue ? null : known.places.tryFind(source)
        isDone.add(place != null and known.versions[place.value] == image.versions[i])
    }

    // A function comes after the first one that calls it, so most of them are found in one round.
    var isChanged = true
    while isChanged
    {
        isChanged = false
        for i in reversed(image.sources.count) where isDone[i]
        {
            for ref inst in image.functionAt(program, cast(u32, i)).code where (inst.op == .Call or inst.op == .FuncAddress) and not isDone[image.places.find(inst.a).value]
            {
                isDone[i] = false
                isChanged = true
                break
            }
        }
    }
}

// Forgets what an evaluation left, so that the image just loaded starts as the first time.
private func startAgain(program: *Program, image: *const Image, interpreter: *Interpreter, memory: *CompilerMemory)
{
    memory.release()
    interpreter.forbidMemory()
    bindHosts(program, image, interpreter, memory)
}

// Gives the interpreter the functions of the host that compute at compile time.
private func bindHosts(program: *Program, image: *const Image, interpreter: *Interpreter, memory: *CompilerMemory)
{
    markInterpreter(program, interpreter)
    if not image.hasHosts
    {
        return
    }

    bindContext(program, interpreter, memory)
    bindWindows(program, interpreter, memory)
    for i in program.module.hosts.count where memory.canPrint
    {
        let call = runtimeCallOf(program, cast(u32, i))
        if call == Swag.U8.Max or call == cast(u8, RuntimeCall.Context)
        {
            continue
        }

        if call == cast(u8, RuntimeCall.PrintText)
        {
            interpreter.bindHost(cast(u32, i), func|memory|(request) { memory.printed.append(readText(request, 1).toString()) })
        }
        else
        {
            const Kinds: [?] RuntimeCall = [.PrintText, .PrintSigned, .PrintUnsigned, .PrintFloat, .PrintBool, .PrintAddress]
            let kind = Kinds[call]
            interpreter.bindHost(cast(u32, i), func|memory, kind|(request) { appendPrinted(ref memory.printed, kind, request.arguments[1]) })
        }
    }
}

// Tells whether a function of an image uses a variable without a value, which most evaluations ask for the same ones.
private func usesUnset(program: *Program, image: *const Image, place: u32)->bool
{
    let source = image.sources[place]
    if source == NoValue or image.copied.contains(place)
    {
        return readsUnset(program, image.functionAt(program, place))
    }

    if program.unsetUses.count <= source
    {
        program.unsetUses.resize(program.module.functions.count)
    }

    let known = ref program.unsetUses[source]
    let count = cast(u32, program.unset.count)
    if known.count != count or known.version != image.versions[place]
    {
        deref known = {image.versions[place], count, readsUnset(program, ref program.module.functions[source])}
    }

    return known.isUser
}

private func readsUnset(program: *const Program, function: *const IrFunction)->bool
{
    for ref inst in function.code where inst.op == .GlobalAddress
    {
        let start = variableAt(program, inst.imm)
        if start != Swag.U64.Max and program.unset.contains(start)
        {
            return true
        }
    }

    return false
}

// Makes an evaluation stop where it reaches a variable that should have a value, which nothing could compute here.
//
// The expressions of `module` see its own variables as they are at first.
private func guardUnset(program: *Program, image: *Image, module: u32)
{
    var users: Array!{u32}
    for place in cast(u32, image.sources.count) where usesUnset(program, image, place)
    {
        users.add(place)
    }

    if users.isEmpty()
    {
        return
    }

    if not image.hasHosts
    {
        image.module.hosts = program.module.hosts
    }

    let hosts = ref image.module.hosts
    image.unset = cast(u32, hosts.count)
    for place in users
    {
        for i in image.functionAt(program, place).code.count
        {
            let inst = image.functionAt(program, place).code[i]
            if inst.op != .GlobalAddress or inst.imm >= program.module.data.count
            {
                continue
            }

            let start = program.dataMap.starts[program.dataMap.indexOf(inst.imm)]
            if not program.unset.contains(start) or
               program.units[program.symbols[program.variables.find(start).value].unit].module == module
            {
                continue
            }

            // The name of the host is that of the variable, for the message.
            let name = program.names.get(program.symbols[program.variables.find(start).value].name)
            var host = image.unset
            while host < hosts.count and hosts[host].name != name
            {
                host += 1
            }

            if host == hosts.count
            {
                hosts.add(IrHostFunction{name: String.from(name), returnType: .I64})
            }

            image.copyOf(program, place).code[i] = {op: .CallHost, type: .I64, dst: inst.dst, a: host, b: 0, position: inst.position}
        }
    }
}

// Adds to an image the functions that those it has can call. Returns false after an error.
private func gather(body: *Body, image: *Image, extent: *const ImageExtent, node: NodeId)->bool
{
    let program = body.program
    var i       = 0_u64
    var widened = 0_u64
    var needed  = Swag.U64.Max
    var isPlain = image.isPlain
    var named:     Array!{u32}
    var known   = 0_u64
    var reached:   Array!{IrRelocation}
    var functions: Array!{*const IrFunction}
    while i < image.sources.count
    {
        let index = cast(u32, i)
        for j in image.functionAt(program, index).code.count
        {
            let inst = image.functionAt(program, index).code[j]
            isPlain        = isPlain and inst.op != .CallIndirect
            image.hasHosts = image.hasHosts or inst.op == .CallHost or inst.op == .HostAddress
            if i >= needed and inst.op == .GlobalAddress and usesTableInProgress(program, inst.imm)
            {
                disable(image.copyOf(program, index))
                image.stop(i)
                break
            }

            if inst.op == .FuncAddress and i < needed
            {
                // Taking an address does not run the function.
                named.add(inst.a)
                continue
            }

            if inst.op == .Call or inst.op == .FuncAddress
            {
                // What only the data refers to is not expected to run.
                if i >= needed and not isIncludable(program, inst.a)
                {
                    disable(image.copyOf(program, index))
                    image.stop(i)
                    break
                }

                if include(body, image, inst.a, node) == NoValue
                {
                    return false
                }
            }
        }

        i += 1
        if i == image.sources.count and not named.isEmpty()
        {
            needed = Math.min(needed, i)
            for target in named
            {
                if hideFunction(program, image, target)
                {
                    continue
                }

                if include(body, image, target, node) == NoValue
                {
                    return false
                }
            }

            named.clear()
        }

        if i == image.sources.count and not isPlain
        {
            // What looks for a type must know those of every function that is here.
            if not updateLate(body, image, node)
            {
                return false
            }

            if not extent.isWhole
            {
                needed = Math.min(needed, i)
                for target in extent.asked
                {
                    if isIncludable(program, target) and include(body, image, target, node) == NoValue
                    {
                        return false
                    }
                }

                if extent.isWide and not includeHeld(body, image, widened, node)
                {
                    return false
                }

                widened = i
                if image.sources.count != i
                {
                    continue
                }

                image.isPart = true
                break
            }

            // The data that it reaches can hold the address of a function. Writing one can add to this data.
            needed = Math.min(needed, i)
            while image.sources.count == i and known != program.module.data.count + program.module.relocations.count
            {
                known = program.module.data.count + program.module.relocations.count
                image.listFunctions(program, ref functions)
                reachData(program, ref reached, functions.toSlice(), image.sources.toSlice(), image.place)
                for ref relocation in reached where relocation.isFunction
                {
                    if isIncludable(program, cast(u32, relocation.target)) and
                       include(body, image, cast(u32, relocation.target), node) == NoValue
                    {
                        return false
                    }
                }
            }

            // The new functions can reach more.
            known = image.sources.count == i ? known : 0
        }
    }

    stopCallers(program, image)
    return true
}

// Adds the functions whose address is in a value that the code of an image names, from its function `first` on.
private func includeHeld(body: *Body, image: *Image, first: u64, node: NodeId)->bool
{
    let program = body.program
    for i in first until image.sources.count
    {
        // What looks for a type names many of them, and uses none.
        let index = cast(u32, i)
        if image.sources[i] != NoValue and looksForTypes(program, program.owners[image.sources[i]])
        {
            continue
        }

        for j in image.functionAt(program, index).code.count
        {
            let inst = image.functionAt(program, index).code[j]
            if inst.op != .GlobalAddress or inst.imm >= program.module.data.count
            {
                continue
            }

            let map   = ref program.dataMap
            let value = map.indexOf(inst.imm)
            let end   = value + 1 < map.starts.count ? map.starts[value + 1] : program.module.data.count
            var place = program.nextAddress(map.starts[value], end)
            while place < end
            {
                let known = deref unwrap program.relocationAt(place)
                if known.isFunction and
                   isIncludable(program, cast(u32, known.target)) and
                   include(body, image, cast(u32, known.target), node) == NoValue
                {
                    return false
                }

                place = program.nextAddress(place + 1, end)
            }
        }
    }

    return true
}

// Returns whether the data at an address is the table of an interface with a method that is being written.
private func usesTableInProgress(program: *Program, offset: u64)->bool
{
    var place = offset + 8
    for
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
private func stopCallers(program: *const Program, image: *Image)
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
        for i in reversed(image.sources.count) where i != 0 and not image.isStopped(cast(u32, i))
        {
            let place = cast(u32, i)
            for ref inst in image.functionAt(program, place).code where inst.op == .Call and image.stops(inst.a)
            {
                disable(image.copyOf(program, place))
                image.stop(i)
                isChanged = true
                break
            }
        }
    }

    // Their address is not known yet either.
    for i in cast(u32, image.sources.count)
    {
        var isKnown = true
        for ref inst in image.functionAt(program, i).code where inst.op == .FuncAddress
        {
            isKnown = isKnown and not image.stops(inst.a)
        }

        if isKnown
        {
            continue
        }

        for ref inst in image.copyOf(program, i).code where inst.op == .FuncAddress and image.stops(inst.a)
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

        let place = cast(u32, i)
        image.versions[i] = program.function(index).version
        deref image.copyOf(program, place) = #copy program.module.functions[target]
        for j in image.functionAt(program, place).code.count
        {
            let inst = image.functionAt(program, place).code[j]
            if (inst.op == .Call or inst.op == .FuncAddress) and include(body, image, inst.a, node) == NoValue
            {
                return false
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
// Tells whether a function uses one of its values: a name can be written for its type alone.
private func readsValue(function: *const IrFunction, value: IrValue)->bool
{
    for ref inst in function.code
    {
        switch inst.op
        {
        case .Jump, .Call, .CallHost, .FuncAddress, .HostAddress:
            break

        case .Branch:
            if inst.dst == value
            {
                return true
            }

        default:
            if inst.a == value or inst.b == value
            {
                return true
            }
        }
    }

    return function.arguments.contains(value)
}

// Returns a variable of the program that the functions of a constant read or change, or zero.
//
// Only `#run` can ask for the value that a variable has at first. A function marked `Swag.ConstExpr` can too.
private func usedVariable(program: *Program, image: *Image)->SymbolId
{
    var waiting: Array!{u32}
    var isSeen:  Array!{bool}
    isSeen.resize(image.sources.count)
    waiting.add(0)
    isSeen[0] = true
    while not waiting.isEmpty()
    {
        let function = image.functionAt(program, waiting.popBack())
        for ref inst in function.code
        {
            if inst.op == .GlobalAddress and inst.imm < image.dataSize
            {
                let start = program.dataMap.starts[program.dataMap.indexOf(inst.imm)]
                let known = program.variables.tryFind(start)
                if known != null and
                   not program.units[program.symbols[known.value].unit].isOwn and
                   readsValue(function, inst.dst)
                {
                    return known.value
                }
            }

            if inst.op == .Call
            {
                let place  = image.places.tryFind(inst.a)
                let isFree = program.function(program.owners[inst.a]).attributes.flags & .ConstExpr
                if place != null and not isFree and not isSeen[place.value]
                {
                    isSeen[place.value] = true
                    waiting.add(place.value)
                }
            }
        }
    }

    return 0
}

// Gives null for the address of a function being written, which the description of its type has in the functions that an
// expression calls. Returns whether nothing else needs it: the expression itself cannot name this function.
private func hideFunction(program: *Program, image: *Image, target: u32)->bool
{
    if program.function(program.owners[target]).bodyState != .Running
    {
        return false
    }

    var isNamed = false
    for i in cast(u32, image.sources.count)
    {
        for j in image.functionAt(program, i).code.count
        {
            let inst = image.functionAt(program, i).code[j]
            if inst.op != .FuncAddress or inst.a != target
            {
                continue
            }

            if i == 0
            {
                isNamed = true
                continue
            }

            image.copyOf(program, i).code[j] = {op: .Const, type: .I64, dst: inst.dst, a: NoValue, b: NoValue, position: inst.position}
        }
    }

    return not isNamed
}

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
        if not reportNeeds(program, info.symbol)
        {
            body.report(.SemaErrCyclicDependency, node, {"sym", program.names.get(program.symbols[info.symbol].name)})
        }

        return NoValue
    }

    // Its own errors tell why.
    if info.bodyState == .Failed
    {
        return NoValue
    }

    let place = cast(u32, image.sources.count)
    image.places.add(target, place)
    image.sources.add(target)
    if program.evaluated.count <= target
    {
        program.evaluated.resize(target + 1)
    }

    program.evaluated[target] = true
    image.versions.add(info.version)

    // This one can be written again while the others are.
    if looksForTypes(program, index)
    {
        discard image.copyOf(program, place)
    }

    return place
}

// Returns whether the function has no error so far, and is not being written.
private func isAvailable(program: *Program, target: u32)->bool
{
    let state = program.function(program.owners[target]).bodyState
    return state != .Running and state != .Failed
}

// Copies a part of the module data at `target`, with the addresses that it holds for `running`.
private func fillData(program: *Program, image: *Image, running: *Interpreter, target: [*] u8, offset, size: u64)
{
    let count = offset < image.dataSize ? Math.min(size, image.dataSize - offset) : 0_u64
    Memory.copy(target, program.module.data.storage() + offset, count)
    Memory.clear(target + count, size - count)

    // An address can start before the part, and end after it.
    let end   = offset + count
    var place = program.nextAddress(offset - Math.min(offset, 7), end)
    while place < end
    {
        let relocation = unwrap program.relocationAt(place)
        var address    = 0_u64
        if not relocation.isFunction
        {
            address = cast(u64, running.dataAddress(relocation.target))
        }
        else if let known = image.places.tryFind(cast(u32, relocation.target)) where not image.isStopped(known.value)
        {
            address = running.functionAddress(known.value)
        }
        else if image.isPart and
                not image.places.contains(cast(u32, relocation.target)) and
                isAvailable(program, cast(u32, relocation.target))
        {
            address        = AbsentFunction + relocation.target * AbsentTokenSize
            image.isAbsent = true
        }

        // The address of a function that is being written is not one yet: it cannot be called.
        for i in 8_u64 where address != 0 and relocation.parts >> i & 1 != 0 and place + i >= offset and place + i < end
        {
            target[place + i - offset] = cast(u8, (address >> cast(u32, i * 8)) & 0xFF)
        }

        place = program.nextAddress(place + 1, end)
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

// Returns the name of the function without a body that an evaluation called, or nothing.
private func nameOfMissing(image: *const Image, interpreter: *const Interpreter)->string
{
    let index = interpreter.missing
    return index < image.module.hosts.count ? image.module.hosts[index].name.toString() : ""
}

// Reports why an evaluation did not end by itself, when it could run `limit` instructions.
private func reportStop(body: *Body, result: InterpreterResult, node: NodeId, missing = "", limit = StepLimit, isUnset = false)->Operand
{
    var reason: String
    switch result.status
    {
    case .Trapped:
        return reportTrap(body, result.trap, result.position, node)

    case .OutOfBudget:
        reason = Format.toString("it does not end after % million instructions", limit / 1_000_000)

    case .StackOverflow:
        reason = "its calls nest too deeply"

    case .BadAddress:
        reason = "it uses the address of memory it does not own"

    case .HostMissing where isUnset:
        reason = Format.toString("it uses '%', whose value only the running program computes", missing)

    case .HostMissing:
        reason = missing.count ? Format.toString("it calls '%', which only the running program has", missing) : "it calls a function that only the running program has"

    case .BadCall where body.program.errors != 0:

        // The function was refused, which is told already.
        return Operand.error()

    case .BadCall:
        reason = "it calls an address that is not a function"

    default:
        reason = "it was stopped"
    }

    if result.status == .HostMissing and not body.readsGlobals
    {
        discard rejectNotConst(body, node)
    }
    else
    {
        body.report(.SemaErrCompilerError, node, {"because", reason})
    }

    let place = stopPlace(body.program, result.position)
    if place.token != NoToken
    {
        body.program.reportToken(place.unit, .SemaNoteNotConstant, place.token)
    }

    return Operand.error()
}

struct StopPlace
{
    unit:  u32
    token: TokenId = NoToken
}

// Returns the eight bytes at `address`.
func wordAt(address: u64)->u64 => deref cast(*const u64, address)

// Finds the token where an evaluation stopped, unless it is in a library of the compiler.
func stopPlace(program: *Program, position: u32)->StopPlace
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
    case .BadAddress:   return "memory access violation"
    case .BadCount:     return "loop count is negative"
    case .BadShift:     return "shift amount is negative or not below the bit width of the shifted value"
    case .Breakpoint:   return "a breakpoint was reached without a debugger"
    }
}

// Returns the condition of the assertion whose name is `token`, as the source writes it, or nothing.
func conditionOf(source: *const SourceFile, tokens: *const TokenList, token: TokenId)->string
    where result from source
{
    let items = ref tokens.items
    var first = cast(u64, token) + 2
    if first >= items.count or items[first - 1].kind != .SymLeftParen
    {
        return ""
    }

    var depth = 0_u32
    for i in first until items.count
    {
        switch items[i].kind
        {
        case .SymLeftParen, .SymLeftBracket, .SymLeftCurly, .SymAttrStart:
            depth += 1

        case .SymComma, .SymRightParen where depth == 0:

            // Another argument can come before the condition, by its name.
            let isNamed = first + 1 < i and
                          items[first].kind == .Identifier and
                          items[first + 1].kind == .SymColon
            if isNamed and source.slice(items[first].start, tokens.lengthOf(cast(u32, first))) != "value"
            {
                first = i + 1
                continue
            }

            let start = items[isNamed ? first + 2 : first].start
            let last  = cast(u32, i) - 1
            return i == first ? "" : source.slice(start, items[last].start + tokens.lengthOf(last) - start)

        case .SymRightParen, .SymRightBracket, .SymRightCurly:
            depth -= depth ? 1 : 0

        default:
            break
        }
    }

    return ""
}

// Returns a text as the end of a message, or nothing.
func textAfterColon(text: string)->String => text.count ? String.join(": ", text) : {}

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
        let unit = ref body.program.units[place.unit]
        let text = trap == .Assert ? textAfterColon(conditionOf(unit.source, ref unit.syntax.tokens, place.token)) : String.from(trapText(trap))
        body.program.reportToken(place.unit, id, place.token, {"because", text})
    }
    else
    {
        body.report(id, node, {"because", trap == .Assert ? "" : trapText(trap)})
    }

    return Operand.error()
}

// ------------------------------------------------------------------------------------------------
// Results

impl ResultReader
{
    // Copies a value as [[read]] does, then the values that its pointers lead to, once each.
    mtd readResult(type: TypeId, source, target: u64)->bool
        where ends .doubts
    {
        if not .read(type, source, target)
        {
            return false
        }

        var index = 0_u64
        while index < .copies.count
        {
            let copy = .copies[index]
            let size = .program.types.sizeOf(copy.type)
            for i in copy.count
            {
                if not .read(copy.type, copy.address + i * size, copy.place + i * size)
                {
                    return false
                }
            }

            index += 1
        }

        return true
    }

    // Copies a value of type `type` at the address `source` to zeroed module data. Returns false when
    // it refers to memory that does not outlive the evaluation.
    mtd read(type: TypeId, source, target: u64)->bool
        where ends .doubts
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
            let layout  = deref types.structOf(type)
            let isInner = .inUnion
            defer .inUnion = isInner
            .inUnion = isInner or record.flags & .Union != .Zero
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
            return .readAddress(wordAt(source), target) and .readAddress(wordAt(source + 8), target + 8)

        case .Closure:

            // The captured addresses have no meaning that something states.
            for i in ClosureCaptureSize / 8
            {
                if wordAt(source + 8 + i * 8) != 0
                {
                    return false
                }
            }

            return .readAddress(wordAt(source), target)

        case .Pointer:
            return .readAddress(wordAt(source), target) or .readPointed(record.element, wordAt(source), target)

        case .BlockPointer:
            return .readAddress(wordAt(source), target) or .readBlock(record.element, wordAt(source), target)

        case .Function, .CString:
            return .readAddress(wordAt(source), target)

        default:
            if not TypeTable.isAggregate(record.kind) and types.sizeOf(type) <= 8
            {
                var bits = 0_u64
                Swag.memcpy(ref bits, cast(*const u8, source), types.sizeOf(type))
                if types.sizeOf(type) == 8 and
                   TypeTable.isInteger(types.storageKind(type)) and
                   not .isNumber(bits, source)
                {
                    return false
                }

                .program.writeData(target, types.sizeOf(type), bits)
                return true
            }

            return false
        }
    }

    // Tells whether an evaluation changed a part of the data.
    mtd isChanged(offset, size: u64)->bool
    {
        if .native != null and not .native.holds(.program.dataMap.starts[.program.dataMap.indexOf(offset)])
        {
            return false
        }

        .touch(offset, size)
        let end   = offset + size
        var place = offset
        while place < end
        {
            let next = .program.nextAddress(place, end)
            if Memory.compare(.program.module.data.storage() + place, cast([*] const u8, .start + place), next - place) != 0
            {
                return true
            }

            if next >= end
            {
                break
            }

            if not .leadsTo(wordAt(.start + next), unwrap .program.relocationAt(next))
            {
                return true
            }

            place = next + 8
        }

        return false
    }

    private
    {
        // Returns whether an address is still the one that the data had.
        mtd const leadsTo(address: u64, item: *const IrRelocation)->bool
        {
            if not item.isFunction
            {
                return address == item.wordOf(.start + item.target, .program.readData(item.offset, 8))
            }

            let known = .image.places.tryFind(cast(u32, item.target))
            if known != null and not .image.isStopped(known.value)
            {
                return .functionAt(address) == known.value
            }

            // One that the evaluation could not call.
            return address == 0 or
                   address == AbsentFunction + item.target * AbsentTokenSize or
                   .native != null and
                   .functionAt(address) != NoValue and
                   .functionAt(address) >= .image.sources.count
        }

        mtd const functionAt(address: u64)->u32 => .native ? .native.functionAt(address) : .run.functionAt(address)
        mtd const owns(address: u64)->bool      => .native ? .native.owns(address) : .run.readable(address, 0) != null

        mtd const isAllowed(address, size: u64)->bool
        {
            return .native ? .native.isAllowed(address, size) : .run.isAllowed(address, size)
        }

        // Loads a part of the data. Machine code has all of it from the start.
        mtd touch(offset, size: u64)
        {
            if not .native
            {
                .run.touch(offset, size)
            }
        }

        // Returns whether the integer at `source` is not an address of the evaluation, which means nothing in the program.
        //
        // A number can also be one by chance: the interpreter only notes it, for a second evaluation to tell.
        // A `#run` keeps the variables that it changed, whatever they hold.
        mtd isNumber(bits, source: u64)->bool
        {
            if .inUnion or not .program.runs.isEmpty()
            {
                return true
            }

            if .owns(bits) or .functionAt(bits) != NoValue
            {
                if not .native
                {
                    .doubts.add(source)
                    return true
                }

                .refusal = .Address
                return false
            }

            let absent = bits - #wrap AbsentFunction
            if .image.isPart and
               absent % AbsentTokenSize == 0 and
               absent / AbsentTokenSize < .program.module.functions.count
            {
                .refusal = .Absent
                return false
            }

            return true
        }

        // Copies a dynamic value with the value it refers to.
        mtd readDynamic(source, target: u64)->bool
        {
            let address = wordAt(source)
            let known   = .program.infos.types.tryFind(wordAt(source + 8) - #wrap .start)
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
            .touch(address - #wrap .start, size)
            let place = .program.addData(Math.max(size, 1), Math.max(cast(u64, types.get(type).align), 1), isVariable: true)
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
            let function = .functionAt(address)
            if function != NoValue
            {
                if function >= .image.sources.count or .image.sources[function] == NoValue
                {
                    return false
                }

                .program.relocate(target, .image.sources[function], true)
                return true
            }

            if .image.isPart and
               address >= AbsentFunction and
               (address - AbsentFunction) / AbsentTokenSize < .program.module.functions.count
            {
                .program.relocate(target, (address - AbsentFunction) / AbsentTokenSize, true)
                return true
            }

            let offset = address - #wrap .start
            if offset < .image.dataSize
            {
                .program.relocate(target, offset)
                return true
            }

            // What is not an address of the evaluation is a plain number.
            if .owns(address)
            {
                return false
            }

            .program.writeData(target, 8, address)
            return true
        }

        // Copies the whole allocation that a block pointer leads to, whose size only the allocator knows.
        mtd readBlock(type: TypeId, address, target: u64)->bool
        {
            let size  = .program.types.sizeOf(type)
            let block = allocationOf(.memory, address)
            let start = cast(u64, block.buffer)
            if size == 0 or address - #wrap start >= block.count
            {
                return false
            }

            // What is before the address can be read too.
            let before = (address - start) / size
            let count  = before + (start + block.count - address) / size
            return count > before and .readPointed(type, address - before * size, target, count, before * size)
        }

        // Gives a place in the data to the copy of `count` values that the evaluation allocated, and writes at `target`
        // the address of the byte `part` of them.
        mtd readPointed(type: TypeId, address, target: u64, count = 1_u64, part = 0_u64)->bool
        {
            // A struct and its first field are at the same address.
            let known = .copyOf.tryFind(address)
            var index = known ? known.value : Swag.U64.Max
            while index != Swag.U64.Max
            {
                let copy = .copies[index]
                if copy.type == type and copy.count == count
                {
                    .program.relocate(target, copy.place + part)
                    return true
                }

                index = copy.previous
            }

            let record = deref .program.types.get(type)
            let item   = .program.types.sizeOf(type)
            let size   = count <= ResultLimit ? item * count : 0
            if size == 0 or size > .room or .isWhole or not .canRead(address, size)
            {
                return false
            }

            .room -= size
            let place = .program.addData(size, Math.max(cast(u64, record.align), 1), isVariable: true)
            .copies.add({address, type, count, place, known ? known.value : Swag.U64.Max})
            discard .copyOf.add(address, .copies.count - 1)
            .program.relocate(target, place + part)
            return true
        }

        // Tells whether what the evaluation reached can be copied. The memory of a function that returned cannot.
        mtd canRead(address, size: u64)->bool
        {
            if .native != null
            {
                return .isAllowed(address, size) or .keeps and .native.isInStack(address, size)
            }

            return .keeps ? .run.readable(address, size) != null : .run.isAllowed(address, size)
        }

        // Copies a string or a slice with its elements.
        mtd readView(element: TypeId, source, target: u64, isText: bool)->bool
        {
            let address = wordAt(source)
            let count   = wordAt(source + 8)
            if address == 0
            {
                .program.writeData(target + 8, 8, count)
                return count == 0
            }

            let size   = .program.types.sizeOf(element)
            let offset = address - #wrap .start
            var place  = 0_u64
            if .isWhole and offset < .image.dataSize
            {
                // A part of another variable stays one.
                .program.relocate(target, offset)
                .program.writeData(target + 8, 8, count)
                return true
            }

            if count != 0
            {
                if size == 0 or count > .room / size
                {
                    return false
                }

                // The memory that the evaluation allocated goes away with it: what it holds is copied too.
                let limit = .image.size
                let isOwn = offset <= limit and count * size <= limit - offset
                if not isOwn and not .canRead(address, count * size)
                {
                    return false
                }

                .room -= count * size
                .touch(offset, count * size)
                if isText
                {
                    place = .program.addText(Swag.makeString(cast([*] const u8, address), count))
                }
                else
                {
                    place = .program.addData(count * size, .program.types.get(element).align, isVariable: true)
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
