#global private
#global #[Swag.StrictSafety]

using Core

// Writes a function that reads the first value of the data by its own address, writes it by the start of all the data, or
// the other way round, and reads it again.
func addAccesses(module: *IrModule, startsWhole: bool)
{
    var b     = IrWriter.start(module, "access", .I64, [.I64])
    let first = b.value(.I64)
    let other = b.value(.I64)
    b.emit({op: .GlobalAddress, type: .I64, dst: first, a: startsWhole ? WholeData : NoValue})
    b.emit({op: .GlobalAddress, type: .I64, dst: other, a: startsWhole ? NoValue : WholeData})
    let before = b.op(.Load, .I64, first)
    b.store(.I64, other, 0)
    let after = b.op(.Load, .I64, first)
    b.ret(b.op(.Sub, .I64, before, after))
}

// The two addresses are equal, but only one of them can move with the variable: none stands for the other. A write through
// one is still seen by the reads through the other.
#test
{
    for turn in 4_u32
    {
        // The optimizer can know the variable, which is the first one of the data.
        let startsWhole = turn & 1 != 0
        var module: IrModule
        module.data.resize(8)
        if turn & 2
        {
            module.variables.add(IrVariable{0, 8, 8, false})
        }

        addAccesses(ref module, startsWhole)
        optimizeModule(ref module, .Full)
        var whole, plain, loads: u32
        for ref inst in module.functions[0].code
        {
            if inst.op == .GlobalAddress
            {
                whole += inst.a == WholeData ? 1 : 0
                plain += inst.a == WholeData ? 0 : 1
            }

            loads += inst.op == .Load ? 1 : 0
        }

        Swag.require(whole == 1 and plain == 1)
        Swag.require(loads == 2)
    }
}

// Writes a function that adds at the end of one variable of the module what it receives, and counts in another one, twice.
//
// The array comes first. With `isSame`, its first bytes also count.
private func addAppends(module: *IrModule, isSame: bool)
{
    var b     = IrWriter.start(module, "append", .I64, [.I64])
    let items = b.op(.GlobalAddress, .I64, NoValue, NoValue, 16)
    let count = b.op(.GlobalAddress, .I64, NoValue, NoValue, isSame ? 16 : 80)
    for _ in 2
    {
        // With `isSame`, the count can become any number.
        let at = b.op(.And, .I64, b.op(.Load, .I64, count), b.integer(.I64, 63))
        b.store(.I8, b.op(.Add, .I64, items, at), b.op(.Truncate, .I8, 0))
        b.store(.I64, count, b.op(.Add, .I64, b.op(.Load, .I64, count), b.integer(.I64, 1)))
    }

    b.ret(b.op(.Load, .I64, count))
}

// What a program writes in one variable of the module, at a place that only it knows, does not change another one.
#test
{
    for isSame in [false, true]
    {
        var module: IrModule
        module.data.resize(88)
        module.variables.add(IrVariable{16, 64, 8, false})
        module.variables.add(IrVariable{80, 8, 8, false})
        addAppends(ref module, isSame)
        let source = module
        optimizeModule(ref module, .Full)
        var loads, stores: u32
        for ref inst in module.functions[0].code
        {
            loads  += inst.op == .Load ? 1 : 0
            stores += inst.op == .Store ? 1 : 0
        }

        Swag.require(isSame ? loads > 1 and stores == 4 : loads == 1 and stores == 3, Format.toString("% %", loads, stores).toString())
        let expected = expect JitProgram.compile(ref source)
        let found    = expect JitProgram.compile(ref module)

        #[Swag.CallingConvention(.C)]
        alias Append = func(u64)->u64

        var expectedAppend: Append
        var foundAppend: Append
        #[Swag.Trusted("IrWriter emits append with the Append signature and C calling convention")]
        {
            expectedAppend = cast(Append, expected.address(0))
            foundAppend    = cast(Append, found.address(0))
        }
        for value in 5_u64
        {
            Swag.require(expectedAppend(value) == foundAppend(value))
        }
    }
}

// Two members of a variable of the module have the places that their addresses tell, whichever way each one is written.
#test
{
    var module: IrModule
    module.data.resize(88)
    module.variables.add(IrVariable{16, 72, 8, false})
    var b      = IrWriter.start(ref module, "members", .I64, [.I64, .I64])
    let first  = b.op(.GlobalAddress, .I64, NoValue, NoValue, 16)
    let second = b.op(.GlobalAddress, .I64, NoValue, NoValue, 24)
    b.store(.I64, first, 0)
    b.store(.I64, second, 1)
    b.store(.I64, first, b.op(.Mul, .I64, b.op(.Load, .I64, first, imm: 8), b.integer(.I64, 3)), 16)
    let sum = b.op(.Add, .I64, b.op(.Load, .I64, first), b.op(.Load, .I64, second, imm: 8))
    b.ret(b.op(.Add, .I64, b.op(.Mul, .I64, sum, b.integer(.I64, 100)), b.op(.Load, .I64, second)))
    optimizeModule(ref module, .Full)
    for ref inst in module.functions[0].code
    {
        Swag.require(inst.op != .Load)
    }

    #[Swag.CallingConvention(.C)]
    alias Members = func(u64, u64)->u64

    let program = expect JitProgram.compile(ref module)
    var members: Members
    #[Swag.Trusted("IrWriter emits members with the Members signature and C calling convention")]
    {
        members = cast(Members, program.address(0))
    }
    Swag.require(members(5, 7) == (5 + 21) * 100 + 7)
}
