#global private
#global #[Swag.StrictSafety]

using Core

// Loads a module the way that runs fast, and the way that loads fast.
struct TwoForms
{
    fused: Interpreter
    plain: Interpreter
}

impl TwoForms
{
    mtd load(module: *const IrModule, wideMultiply: u32 = NoValue)
    {
        requireLoaded(ref .fused, module, {wideMultiply: wideMultiply})
        requireLoaded(ref .plain, module, {runsLong: false})
    }

    // Runs both forms, which must end the same way, and returns the value.
    mtd call(function: u32, arguments: [..] const u64)->u64
    {
        let result   = .fused.call(function, arguments)
        let expected = .plain.call(function, arguments)
        Swag.require(result.status == expected.status and result.value == expected.value)
        Swag.require(result.trap == expected.trap and result.function == expected.function)
        return result.value
    }
}

// Adds a function that goes through the first elements of a table of `type`, as many as its parameter tells:
// it adds them up, counts the carries, and writes something else in their place.
//
// `keepsOld` reads after an addition what one of its operands was before.
func addSums(module: *IrModule, type: IrType, keepsOld: bool)->u32
{
    var b      = IrWriter.start(module, "sums", .I64, [.I32])
    let loop   = b.addBlock()
    let end    = b.addBlock()
    let table  = b.op(.GlobalAddress, .I64)
    let shift  = b.integer(.I64, cast(s64, Math.trailingZeros(sizeOf(type))))
    let zero   = b.integer(.I64, 0)
    let one    = b.integer(.I32, 1)
    let number = b.op(.Copy, .I32, b.integer(.I32, 0))
    let sum    = b.op(.Copy, .I64, zero)
    let carry  = b.op(.Copy, .I64, zero)
    b.jump(loop)

    b.begin(loop)
    let place   = b.op(.Add, .I64, table, b.op(.Shl, .I64, b.op(.ExtendU, .I64, number), shift))
    let element = b.op(.Load, type, place, imm: sizeOf(type))
    let value   = type == .I64 ? element : b.op(.ExtendU, .I64, element)
    let before  = b.op(.Copy, .I64, sum)
    b.copy(sum, b.op(.Add, .I64, sum, value))
    let isLess = b.op(.ExtendU, .I64, b.op(.LtU, .I64, sum, keepsOld ? before : value))
    b.copy(carry, b.op(.Add, .I64, isLess, carry))
    let kept = b.op(.Add, .I64, b.op(.Add, .I64, sum, before), b.op(.Or, .I64, carry, isLess))
    b.store(type, place, type == .I64 ? kept : b.op(.Truncate, type, kept), sizeOf(type))
    b.copy(number, b.op(.Add, .I32, number, one))
    b.branch(b.op(.LtU, .I32, number, 0), loop, end)

    b.begin(end)
    b.ret(b.op(.Sub, .I64, b.op(.Xor, .I64, sum, b.op(.Shl, .I64, carry, shift)), carry))
    return b.index
}

#test
{
    // Indexed accesses, carries and loops, with every size and with what the fused code must not mix up.
    for type in [IrType.I8, .I16, .I32, .I64]
    {
        for keepsOld in 2
        {
            var module: IrModule
            for i in 512_u64
            {
                module.data.add(cast #wrap (u8, i * i * 37 + 200))
            }

            let sums = addSums(ref module, type, keepsOld != 0)
            var forms: TwoForms
            forms.load(ref module)
            for count in 1_u64 until 60
            {
                discard forms.call(sums, [count])
                var sameData: bool
                #[Swag.Trusted("Each interpreter holds module.data.count bytes from the same verified module")]
                {
                    sameData = Swag.memcmp(forms.fused.dataAddress(), forms.plain.dataAddress(), module.data.count) == 0
                }
                Swag.require(sameData)
            }

            // The table ends, and what follows it is not all for the program.
            Swag.require(forms.fused.call(sums, [0x4000_0000]).status == .BadAddress)
        }
    }
}

#test
{
    // Random programs, as they are and once optimized.
    for seed in 300_u64
    {
        var fuzzer = IrFuzzer{size: 60}
        fuzzer.build(seed)
        let module = ref fuzzer.builder.module
        let main   = cast(u32, module.functions.count - 1)
        for optimizes in 2
        {
            if optimizes != 0
            {
                optimizeModule(module, .Full)
            }

            var forms: TwoForms
            forms.load(module)
            for i in FuzzInputs.count
            {
                forms.fused.setBudget(1_000_000)
                forms.plain.setBudget(1_000_000)
                discard forms.call(main, inputsOf(i))
            }
        }
    }
}

#test
{
    // A loop that never ends uses all of its budget, whatever ends it at once.
    var module: IrModule
    var b    = IrWriter.start(ref module, "endless", .I64, [.I64])
    let loop = b.addBlock()
    let end  = b.addBlock()
    let zero = b.op(.Copy, .I64, b.integer(.I64, 0))
    b.jump(loop)
    b.begin(loop)
    b.copy(zero, b.op(.Add, .I64, zero, b.integer(.I64, 2)))
    b.branch(b.op(.LtU, .I64, zero, 0), loop, end)
    b.begin(end)
    b.ret(zero)

    var forms: TwoForms
    forms.load(ref module)
    Swag.require(forms.call(0, [9]) == 10)
    forms.fused.setBudget(1000)
    Swag.require(forms.fused.call(0, [Swag.U64.Max]).status == .OutOfBudget)
}

#test
{
    // The wide multiplication takes the place of a function, here one that only traps.
    var module: IrModule
    module.data.resize(8)
    var b = IrWriter.start(ref module, "multiply", .I64, [.I64, .I64, .I64, .I64, .I64])
    b.trap(.Unreachable)
    b = IrWriter.start(ref module, "main", .I64, [.I64, .I64, .I64, .I64, .I64])
    b.ret(b.call(.Call, .I64, 0, [0, 1, 2, 3, 4]))

    var interpreter: Interpreter
    requireLoaded(ref interpreter, ref module, {wideMultiply: 0})
    let place = interpreter.dataAddress()
    for a in [0_u64, 1, 0xFFFF_FFFF, Swag.U64.Max]
    {
        for c in [0_u64, 7, Swag.U64.Max]
        {
            var high: u64
            let low    = Swag.mulWide(a, 0xFFFF_FFFF_0000_0003, c, a, ref high)
            let result = interpreter.call(1, [a, 0xFFFF_FFFF_0000_0003, c, a, cast(u64, place)])
            Swag.require(result.isFinished() and result.value == low)
            var actualHigh: u64
            #[Swag.Trusted("The module reserves 8 bytes at data offset 0 for the high word")]
            {
                actualHigh = deref cast(*const u64, place)
            }
            Swag.require(actualHigh == high)
        }
    }

    Swag.require(interpreter.call(1, [1, 2, 3, 4, 0]).trap == .NullAddress)
    Swag.require(interpreter.call(1, [1, 2, 3, 4, 0x10_0000]).status == .BadAddress)
}
