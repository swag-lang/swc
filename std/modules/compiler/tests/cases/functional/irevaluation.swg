#global private
#global #[Swag.StrictSafety]

enum PureShape: u8
{
    Recursion          // Calls itself twice
    Slots              // Fills a stack variable that another function reads
    LowestDivision     // Divides the lowest number by -1, which wraps
    Rounded            // Multiplies and adds floats, rounded after each operation
    Trap               // Divides by zero
    NotNumber          // Divides zero by zero, in floats
    Host               // Calls the host
    Global             // Reads the data of the module
    Outside            // Reads after the end of a stack variable
    Address            // Returns the address of a stack variable
    Endless            // Always calls itself with the same argument
    Long               // Runs too many instructions
    Kept               // Asks not to be copied
}

const FirstKeptShape = PureShape.Trap

private func globalData()->IrModule
{
    var module: IrModule
    module.data.resize(16)
    return module
}

func addPureShape(module: *IrModule, shape: PureShape)
{
    if shape == .Recursion
    {
        discard addFib(module)
        return
    }

    let isFloat = shape == .Rounded or shape == .NotNumber
    var b       = IrWriter.start(module, "pure", isFloat ? IrType.F64 : .I64, [.I64])
    let zero    = b.integer(.I64, 0)
    switch shape
    {
    case .Slots, .Outside, .Address:
        let slot   = b.op(.SlotAddress, .I64, b.slot(64))
        let second = b.op(.SlotAddress, .I64, b.slot(64))
        b.emit({op: .MemZero, dst: NoValue, a: slot, imm: 64})
        b.store(.I64, b.op(.Add, .I64, slot, b.op(.Mul, .I64, 0, b.integer(.I64, 8))), 0)
        b.emit({op: .MemCopy, dst: NoValue, a: second, b: slot, imm: 64})
        let index = b.op(.Mul, .I64, 0, b.integer(.I64, shape == .Outside ? 800 : 8))
        let sum   = b.call(.Call, .I64, 1, [second, index])
        b.ret(shape == .Address ? slot : sum)
        var read = IrWriter.start(module, "read", .I64, [.I64, .I64])
        read.ret(read.op(.Load, .I64, read.op(.Add, .I64, 0, 1)))

    case .LowestDivision:
        b.ret(b.op(.DivS, .I64, b.integer(.I64, Swag.S64.Min), b.op(.Sub, .I64, 0, b.integer(.I64, 7))))

    case .Rounded:
        let x = b.op(.IntToFloatS, .F64, 0)
        b.ret(b.op(.AddF, .F64, b.op(.MulF, .F64, x, b.float(0.1)), b.float(0.7)))

    case .Trap:
        b.ret(b.op(.DivS, .I64, 0, zero))

    case .NotNumber:
        let x = b.op(.IntToFloatS, .F64, b.op(.Sub, .I64, 0, 0))
        b.ret(b.op(.DivF, .F64, x, x))

    case .Host:
        addHost(module, "observe", null, .I64, [.I64])
        b.ret(b.call(.CallHost, .I64, 0, [0]))

    case .Global:
        b.ret(b.op(.Load, .I64, b.op(.GlobalAddress, .I64)))

    case .Endless:
        b.ret(b.op(.Add, .I64, b.call(.Call, .I64, 0, [0]), 0))

    case .Long:
        let turn = b.value(.I64)
        let loop = b.addBlock()
        let end  = b.addBlock()
        b.copy(turn, zero)
        b.jump(loop)
        b.begin(loop)
        b.copy(turn, b.op(.Add, .I64, turn, 0))
        b.branch(b.op(.LtS, .I64, turn, b.integer(.I64, 1 << 40)), loop, end)
        b.begin(end)
        b.ret(turn)

    default:
        b.ret(b.op(.Mul, .I64, 0, 0))
        b.function().isKept = true
    }
}

#test
{
    // A call is replaced by its result only when the function just computes.
    for shape in PureShape
    {
        var module: IrModule
        if shape == .Global
        {
            module = globalData()
        }

        addPureShape(ref module, shape)
        let result = module.functions[0].returnType
        var caller = IrWriter.start(ref module, "caller", result, [.I64])
        caller.ret(caller.call(.Call, result, 0, [caller.integer(.I64, 6)]))
        let known = caller.index
        var other = IrWriter.start(ref module, "other", result, [.I64])
        other.ret(other.call(.Call, result, 0, [0]))

        var kept: KeptFunctions
        kept.start(ref module)
        var links: CallOrder
        var names: ModuleNames
        names.read(ref module)
        links.build(ref module, ref names)
        var evaluator: CallEvaluator
        evaluator.start(ref kept, ref links)
        Swag.require(evaluator.run(ref module, caller.function()) == (shape < FirstKeptShape))
        Swag.require(not evaluator.run(ref module, other.function()))
        Swag.require(verifyModule(ref module).isValid())
        if shape < FirstKeptShape
        {
            Swag.require(countOf(ref module, known, .Call) == 0)
            Swag.require(runOnce(ref module, known, [6]).value == runOnce(ref module, other.index, [6]).value)
        }
    }
}

#test
{
    // A deep recursion takes the time of its different calls, and wraps as the program does.
    var module: IrModule
    let fib    = addFib(ref module)
    var caller = IrWriter.start(ref module, "caller", .I64)
    caller.ret(caller.call(.Call, .I64, fib, [caller.integer(.I64, 90)]))
    optimizeModule(ref module)
    Swag.require(countOf(ref module, 1, .Call) == 0)
    Swag.require(runOnce(ref module, 1, []).value == 2_880_067_194_370_816_120)
}

#test
{
    // Random programs give what the reference interpreter finds, or nothing.
    var knownCount = 0
    for seed in 300_u64
    {
        var fuzzer = IrFuzzer{size: 40}
        fuzzer.build(seed)
        let module = ref fuzzer.builder.module
        let main   = cast(u32, module.functions.count - 1)
        for ref function in module.functions
        {
            function.isStrictFloat = true
        }

        var kept: KeptFunctions
        kept.start(module)
        var links: CallOrder
        var names: ModuleNames
        names.read(module)
        links.build(module, ref names)
        var evaluator: CallEvaluator
        evaluator.start(ref kept, ref links)
        for i in FuzzInputs.count
        {
            let args  = inputsOf(i)
            let found = evaluator.evaluate(module, main, args)
            if not found.isKnown
            {
                continue
            }

            var reference = IrInterpreter{module: module}
            Swag.require(reference.run(main, args) == found.bits)
            Swag.require(reference.trap == NoValue)
            knownCount += 1
        }
    }

    Swag.require(knownCount > 100)
}
