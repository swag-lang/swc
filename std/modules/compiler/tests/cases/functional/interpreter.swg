#global private

using Core

const IntegerTypes: [4] IrType = [.I8, .I16, .I32, .I64]

// Numbers around the limits of every width.
const Samples: [18] u64 = [0, 1, 2, 3, 5, 7, 31, 63, 0x7F, 0x80, 0xFF, 0x7FFF, 0x8000,
                           0x7FFF_FFFF, 0x8000_0000, 0xFFFF_FFFF,
                           0x7FFF_FFFF_FFFF_FFFF, 0x8000_0000_0000_0000]

// Computes an integer operation as the language defines it, on operands extended to 64 bits.
func expectedInteger(op: IrOp, type: IrType, a, b: u64)->u64
{
    let bits   = sizeOf(type) * 8
    let mask   = maskOf(type)
    let signA  = signedOf(a, type)
    let signB  = signedOf(b, type)
    var result = 0_u64
    switch op
    {
    case .Add:  result = a + #wrap b
    case .Sub:  result = a - #wrap b
    case .Mul:  result = a * #wrap b
    case .And:  result = a & b
    case .Or:   result = a | b
    case .Xor:  result = a ^ b
    case .Shl:  result = a << (b % bits)
    case .ShrU: result = a >> (b % bits)
    case .ShrS: result = cast #bit (u64, signA >> (b % bits))
    case .DivU: result = a / b
    case .RemU: result = a % b
    case .DivS: result = signB == -1 ? 0_u64 - #wrap a : cast #bit (u64, signA / signB)
    case .RemS: result = signB == -1 ? 0_u64 : cast #bit (u64, signA % signB)
    case .Eq:   result = a == b ? 1 : 0
    case .Ne:   result = a != b ? 1 : 0
    case .LtS:  result = signA < signB ? 1 : 0
    case .LeS:  result = signA <= signB ? 1 : 0
    case .LtU:  result = a < b ? 1 : 0
    case .LeU:  result = a <= b ? 1 : 0
    default:    unreachable
    }

    return result & mask
}

#test
{
    // Every width, with registers, with a constant, and fused with a branch.
    const Operations: [..] const IrOp = [.Add, .Sub, .Mul, .And, .Or, .Xor, .Shl, .ShrU, .ShrS, .DivU, .RemU, .DivS, .RemS,
                                         .Eq, .Ne, .LtS, .LeS, .LtU, .LeU]
    for type in IntegerTypes
    {
        for op in Operations
        {
            for sampleA in Samples
            {
                for sampleB in Samples
                {
                    for negate in 2
                    {
                        let a      = sampleA & maskOf(type)
                        let b      = (negate != 0 ? 0_u64 - #wrap sampleB : sampleB) & maskOf(type)
                        let traits = traitsOf(op)
                        if traits & .Divides
                        {
                            let lowest = signedOf(a, type) == Swag.S64.Min >> (64 - sizeOf(type) * 8)
                            if b == 0 or lowest and signedOf(b, type) == -1
                            {
                                continue
                            }
                        }

                        let expected = expectedInteger(op, type, a, b)
                        Swag.require(evaluateBinary(op, type, a, b).value == expected)
                        Swag.require(evaluateBinary(op, type, a, b, .Constant).value == expected)
                        if traits & .Compares
                        {
                            Swag.require(evaluateBranch(op, type, a, b, .Register, false) == expected)
                            Swag.require(evaluateBranch(op, type, a, b, .Register, true) == expected)
                            Swag.require(evaluateBranch(op, type, a, b, .Constant, false) == expected)
                            Swag.require(evaluateBranch(op, type, a, b, .Constant, true) == expected)
                        }
                    }
                }
            }
        }
    }
}

#test
{
    // A division that has no result traps.
    for type in IntegerTypes
    {
        let lowest = 1_u64 << (sizeOf(type) * 8 - 1)
        for op in [IrOp.DivS, .RemS, .DivU, .RemU]
        {
            let result = evaluateBinary(op, type, 5, 0)
            Swag.require(result.status == .Trapped and result.trap == .DivideByZero)
        }

        // The one quotient that does not fit wraps.
        Swag.require(evaluateBinary(.DivS, type, lowest, maskOf(type)).value == lowest)
        Swag.require(evaluateBinary(.RemS, type, lowest, maskOf(type)).value == 0)
    }
}

#test
{
    // Unary operations and conversions.
    Swag.require(evaluateUnary(.Neg, .I8, .I8, 1).value == 0xFF)
    Swag.require(evaluateUnary(.Neg, .I16, .I16, 0x8000).value == 0x8000)
    Swag.require(evaluateUnary(.Neg, .I32, .I32, 1).value == 0xFFFF_FFFF)
    Swag.require(evaluateUnary(.Neg, .I64, .I64, 1).value == Swag.U64.Max)
    Swag.require(evaluateUnary(.Not, .I8, .I8, 0x0F).value == 0xF0)
    Swag.require(evaluateUnary(.Not, .I32, .I32, 0).value == 0xFFFF_FFFF)
    Swag.require(evaluateUnary(.Not, .I64, .I64, 0).value == Swag.U64.Max)

    Swag.require(evaluateUnary(.ExtendS, .I8, .I16, 0x80).value == 0xFF80)
    Swag.require(evaluateUnary(.ExtendS, .I8, .I32, 0x80).value == 0xFFFF_FF80)
    Swag.require(evaluateUnary(.ExtendS, .I16, .I64, 0x8000).value == 0xFFFF_FFFF_FFFF_8000)
    Swag.require(evaluateUnary(.ExtendS, .I32, .I64, 0x7FFF_FFFF).value == 0x7FFF_FFFF)
    Swag.require(evaluateUnary(.ExtendU, .I32, .I64, 0xFFFF_FFFF).value == 0xFFFF_FFFF)
    Swag.require(evaluateUnary(.Truncate, .I64, .I8, 0x1234).value == 0x34)
    Swag.require(evaluateUnary(.Truncate, .I64, .I32, 0x1_0000_0002).value == 2)

    let minusTwo = cast #bit (u64, -2.0_f64)
    Swag.require(evaluateUnary(.IntToFloatS, .I8, .F64, 0xFE).value == minusTwo)
    Swag.require(evaluateUnary(.IntToFloatS, .I32, .F64, 0xFFFF_FFFE).value == minusTwo)
    Swag.require(evaluateUnary(.IntToFloatS, .I64, .F32, cast #bit (u64, -2_s64)).value == cast #bit (u32, -2.0_f32))
    Swag.require(evaluateUnary(.IntToFloatU, .I8, .F64, 0xFE).value == cast #bit (u64, 254.0_f64))
    Swag.require(evaluateUnary(.IntToFloatU, .I64, .F64, 1_u64 << 63).value == cast #bit (u64, 9223372036854775808.0_f64))
    Swag.require(evaluateUnary(.FloatToIntS, .F64, .I32, cast #bit (u64, -2.9_f64)).value == 0xFFFF_FFFE)
    Swag.require(evaluateUnary(.FloatToIntS, .F32, .I8, cast #bit (u32, -2.9_f32)).value == 0xFE)
    Swag.require(evaluateUnary(.FloatToIntU, .F64, .I64, cast #bit (u64, 9223372036854775808.0_f64)).value == 1_u64 << 63)
    Swag.require(evaluateUnary(.FloatToFloat, .F32, .F64, cast #bit (u32, 0.5_f32)).value == cast #bit (u64, 0.5_f64))
    Swag.require(evaluateUnary(.FloatToFloat, .F64, .F32, cast #bit (u64, 0.5_f64)).value == cast #bit (u32, 0.5_f32))
    Swag.require(evaluateUnary(.BitCast, .F32, .I32, cast #bit (u32, 1.0_f32)).value == 0x3F80_0000)

    // A number out of range gives something, whatever it is.
    Swag.require(evaluateUnary(.FloatToIntS, .F64, .I32, 0x7FF8_0000_0000_0000).isFinished())
    Swag.require(evaluateUnary(.FloatToIntU, .F64, .I64, cast #bit (u64, 1.0e300_f64)).isFinished())
}

#test
{
    // Float arithmetic and comparisons, with a NaN.
    let two   = cast #bit (u64, 2.0_f64)
    let eight = cast #bit (u64, 8.0_f64)
    let nan   = 0x7FF8_0000_0000_0000_u64
    let two32 = cast(u64, cast #bit (u32, 2.0_f32))
    let nan32 = 0x7FC0_0000_u64
    Swag.require(evaluateBinary(.AddF, .F64, two, eight).value == cast #bit (u64, 10.0_f64))
    Swag.require(evaluateBinary(.SubF, .F64, two, eight).value == cast #bit (u64, -6.0_f64))
    Swag.require(evaluateBinary(.MulF, .F64, two, eight).value == cast #bit (u64, 16.0_f64))
    Swag.require(evaluateBinary(.DivF, .F64, two, eight).value == cast #bit (u64, 0.25_f64))
    Swag.require(evaluateBinary(.DivF, .F32, two32, two32).value == cast #bit (u32, 1.0_f32))
    Swag.require(evaluateUnary(.SqrtF, .F64, .F64, cast #bit (u64, 16.0_f64)).value == cast #bit (u64, 4.0_f64))
    Swag.require(evaluateUnary(.NegF, .F64, .F64, 0).value == 1_u64 << 63)
    Swag.require(evaluateUnary(.NegF, .F32, .F32, two32).value == cast #bit (u32, -2.0_f32))

    Swag.require(evaluateBinary(.LtF, .F64, two, eight).value == 1)
    Swag.require(evaluateBinary(.LeF, .F64, eight, two).value == 0)
    for op in [IrOp.EqF, .LtF, .LeF]
    {
        Swag.require(evaluateBinary(op, .F64, nan, nan).value == 0)
        Swag.require(evaluateBinary(op, .F32, nan32, two32).value == 0)
    }

    Swag.require(evaluateBinary(.NeF, .F64, nan, nan).value == 1)
    Swag.require(evaluateBinary(.NeF, .F32, nan32, two32).value == 1)
}

#test
{
    // Recursion, loops, module data and variables written several times.
    var module: IrModule
    module.data.resize(1000)
    let fib   = addFib(ref module)
    let sieve = addSieve(ref module)

    var interpreter: Interpreter
    requireLoaded(ref interpreter, ref module)
    Swag.require(interpreter.call(fib, [20]).value == 6765)
    Swag.require(interpreter.call(sieve, [1000]).value == 168)
    Swag.require(interpreter.call(sieve, [100]).value == 25)

    // The data belongs to the interpreter.
    let flags = cast([*] const u8, interpreter.dataAddress())
    Swag.require(flags[4] == 1 and flags[5] == 0)
    Swag.require(module.data[4] == 0)

    // An address elsewhere has other bits, whatever the part of them that a number keeps.
    var other: Interpreter
    for data in [1000_u64, 100_000, 3_000_000]
    {
        module.data.resize(data)
        requireLoaded(ref interpreter, ref module)
        other.standApart(ref interpreter)
        requireLoaded(ref other, ref module)
        Swag.require(other.call(sieve, [1000]).value == 168)
        let a = cast(u64, interpreter.dataAddress())
        let b = cast(u64, other.dataAddress())
        Swag.require(a % 64 == 0 and b % 64 == 0)
        for i in 6_u32 until 20
        {
            Swag.require(a >> i & 3 != b >> i & 3)
        }
    }
}

#test
{
    // Stack variables: direct accesses, accesses by address, and memory operations.
    var module: IrModule
    var b       = IrWriter.start(ref module, "slots", .I64)
    let first   = b.slot(24)
    let second  = b.slot(24)
    let address = b.op(.SlotAddress, .I64, first, imm: 8)
    b.emit({op: .MemZero, dst: NoValue, a: b.op(.SlotAddress, .I64, first), imm: 24})
    b.store(.I32, address, b.integer(.I32, 0x1122_3344), 4)
    b.emit({op: .MemCopy, dst: NoValue, a: b.op(.SlotAddress, .I64, second), b: b.op(.SlotAddress, .I64, first), imm: 24})

    let pointer = b.op(.Add, .I64, b.op(.SlotAddress, .I64, second), b.integer(.I64, 13))
    let byte    = b.op(.Load, .I8, pointer)
    let whole   = b.op(.Load, .I64, b.op(.SlotAddress, .I64, second), imm: 8)
    b.ret(b.op(.Add, .I64, whole, b.op(.ExtendU, .I64, byte)))
    Swag.require(runOnce(ref module, 0, []).value == 0x1122_3344_0000_0000 + 0x33)
}

#test
{
    // Relocations: a table of functions, and a pointer to data.
    var module: IrModule
    module.data.resize(32)
    module.data[24] = 42
    module.relocations.add(IrRelocation{0, true, 1})
    module.relocations.add(IrRelocation{8, false, 24})

    var b        = IrWriter.start(ref module, "main", .I64)
    let function = b.op(.Load, .I64, b.op(.GlobalAddress, .I64))
    let data     = b.op(.Load, .I64, b.op(.GlobalAddress, .I64, imm: 8))
    b.ret(b.call(.CallIndirect, .I64, function, [b.op(.Load, .I64, data)]))

    b = IrWriter.start(ref module, "double", .I64, [.I64])
    b.ret(b.op(.Add, .I64, 0, 0))

    let result = runOnce(ref module, 0, [])
    Swag.require(result.isFinished() and result.value == 84)
}

#[Swag.CallingConvention(.C)]
func mixedHost(a: s32, x: f32, c: u8, y: f64, d, e, f, g, h: u64, i: u16)->f64
{
    let whole = cast(f64, d + e * 10 + f * 100 + g * 1000 + h * 10_000 + cast(u64, i) * 100_000)
    return cast(f64, a) + cast(f64, x) + cast(f64, c) * 0.5 + y + whole
}

#[Swag.CallingConvention(.WindowsX64)]
func windowsHost(a: s32, x: f32, y: f64, c: u8, d: u64, e: f64)->f32
{
    return cast(f32, a) + x + cast(f32, y) * 2 + cast(f32, c) + cast(f32, d) * 100 + cast(f32, e)
}

#[Swag.CallingConvention(.C)]
func smallHost(value: s16)->s8 => cast #wrap (s8, value - 1)

#test
{
    // Native calls, by index and by address, with registers and stack words of both kinds.
    var module: IrModule
    addHost(ref module, "mixed", cast(*const void, ref mixedHost), .F64, [.I32, .F32, .I8, .F64, .I64, .I64, .I64, .I64, .I64, .I16])
    addHost(ref module, "small", cast(*const void, ref smallHost), .I8, [.I16])

    var b         = IrWriter.start(ref module, "main", .F64)
    let arguments = [b.integer(.I32, -3), b.float32(0.25), b.integer(.I8, 4), b.float(8.5),
                     b.integer(.I64, 1), b.integer(.I64, 2), b.integer(.I64, 3), b.integer(.I64, 4), b.integer(.I64, 5),
                     b.integer(.I16, 6)]
    let direct   = b.call(.CallHost, .F64, 0, arguments)
    let indirect = b.call(.CallIndirect, .F64, b.op(.HostAddress, .I64, 0), arguments)
    b.ret(b.op(.AddF, .F64, direct, indirect))

    b = IrWriter.start(ref module, "small", .I8, [.I16])
    b.ret(b.call(.CallHost, .I8, 1, [0]))

    let expected = mixedHost(-3, 0.25, 4, 8.5, 1, 2, 3, 4, 5, 6) * 2
    Swag.require(runOnce(ref module, 0, []).value == cast #bit (u64, expected))
    Swag.require(runOnce(ref module, 1, [0]).value == 0xFF)

    // The Windows convention, whatever the system.
    var result     = 0_u64
    let words      = [cast(u64, 0xFFFF_FFFF), cast #bit (u32, 0.5_f32), cast #bit (u64, 3.0_f64), 7, 9, cast #bit (u64, 1.0_f64)]
    let parameters = [IrType.I32, .F32, .F64, .I8, .I64, .F64]
    Swag.require(callWindows(cast(*const void, ref windowsHost), .F32, parameters, ref words[0], ref result))
    Swag.require(result & 0xFFFF_FFFF == cast #bit (u32, windowsHost(-1, 0.5, 3, 7, 9, 1)))
}

#test
{
    // A bound host function sees the interpreter and can call the program back.
    var module: IrModule
    addHost(ref module, "apply", null, .I64, [.I64, .I64])

    var b = IrWriter.start(ref module, "main", .I64, [.I64])
    b.ret(b.call(.CallHost, .I64, 0, [b.op(.FuncAddress, .I64, 1), 0]))
    b = IrWriter.start(ref module, "square", .I64, [.I64])
    b.ret(b.op(.Mul, .I64, 0, 0))

    var interpreter: Interpreter
    requireLoaded(ref interpreter, ref module)
    Swag.require(interpreter.call(0, [5]).status == .HostMissing)

    interpreter.bindHost(0, func||(call)
    {
        let function = call.interpreter.functionAt(call.arguments[0])
        if function == NoValue or call.arguments[1] == 0
        {
            call.stops = true
            return
        }

        call.result = call.interpreter.call(function, [call.arguments[1]]).value + 1
    })

    Swag.require(interpreter.call(0, [5]).value == 26)
    Swag.require(interpreter.call(0, [0]).status == .HostStopped)
    Swag.require(interpreter.call(0, [6]).value == 37)
}

#test
{
    // Everything a program can do wrong gives a status, and the interpreter goes on working.
    var module: IrModule
    module.data.resize(16)

    var b = IrWriter.start(ref module, "read", .I64, [.I64])
    b.ret(b.op(.Load, .I64, 0))

    b = IrWriter.start(ref module, "write", .Void, [.I64])
    b.store(.I32, 0, b.integer(.I32, 1))
    b.retVoid()

    b = IrWriter.start(ref module, "clear", .Void, [.I64])
    b.emit({op: .MemZero, dst: NoValue, a: 0, imm: 64})
    b.retVoid()

    b = IrWriter.start(ref module, "callAddress", .I64, [.I64])
    b.ret(b.call(.CallIndirect, .I64, 0))

    b = IrWriter.start(ref module, "recurse", .Void)
    discard b.slot(64)
    discard b.call(.Call, .Void, b.index)
    b.retVoid()

    b = IrWriter.start(ref module, "spin", .Void)
    b.jump(0)

    b = IrWriter.start(ref module, "trap", .Void)
    b.emit({op: .Trap, dst: NoValue, imm: cast(u8, IrTrap.Bounds), position: 77})

    b = IrWriter.start(ref module, "answer", .I64)
    b.ret(b.integer(.I64, 42))

    var interpreter: Interpreter
    requireLoaded(ref interpreter, ref module)
    let data = cast(u64, interpreter.dataAddress())

    Swag.require(interpreter.call(0, [data]).isFinished())
    for address in [1_u64 << 40, data - #wrap (1_u64 << 40), Swag.U64.Max, Swag.U64.Max - #wrap 7]
    {
        Swag.require(interpreter.call(0, [address]).status == .BadAddress)
        Swag.require(interpreter.call(1, [address]).status == .BadAddress)
        Swag.require(interpreter.call(2, [address]).status == .BadAddress)
        Swag.require(interpreter.call(3, [address]).status == .BadCall)
    }

    for function in 3
    {
        let result = interpreter.call(cast(u32, function), [8])
        Swag.require(result.status == .Trapped and result.trap == .NullAddress)
    }

    Swag.require(interpreter.call(3, [interpreter.functionAddress(7)]).value == 42)
    Swag.require(interpreter.call(3, [interpreter.functionAddress(7) + 1]).status == .BadCall)
    Swag.require(interpreter.call(3, [interpreter.functionAddress(1)]).status == .BadCall)
    Swag.require(interpreter.call(3, [0]).status == .BadCall)
    Swag.require(interpreter.call(4, []).status == .StackOverflow)

    let trapped = interpreter.call(6, [])
    Swag.require(trapped.status == .Trapped and trapped.trap == .Bounds)
    Swag.require(trapped.function == 6 and trapped.position == 77)

    interpreter.setBudget(1000)
    Swag.require(interpreter.call(5, []).status == .OutOfBudget)
    Swag.require(interpreter.budget == 0)
    Swag.require(interpreter.call(7, []).status == .OutOfBudget)
    interpreter.setBudget(1000)

    Swag.require(interpreter.call(7, [1]).status == .BadArguments)
    Swag.require(interpreter.call(100, []).status == .BadArguments)
    Swag.require(interpreter.call(7, []).value == 42)
    Swag.require(interpreter.budget < 1000)

    // The host opens some of its own memory.
    var shared  = [5_u64, 6]
    let address = cast(u64, ref shared[0])
    Swag.require(interpreter.call(0, [address]).status == .BadAddress)
    interpreter.allowMemory(ref shared[0], 16)
    Swag.require(interpreter.call(0, [address + 8]).value == 6)
    Swag.require(interpreter.call(0, [address + 9]).status == .BadAddress)
    interpreter.forbidMemory()
    Swag.require(interpreter.call(0, [address]).status == .BadAddress)

    requireLoaded(ref interpreter, ref module, {trustsAddresses: true})
    Swag.require(interpreter.call(0, [address]).value == 5)
    Swag.require(interpreter.call(0, [0]).trap == .NullAddress)
}

#test
{
    // A module that breaks an invariant is refused.
    var module: IrModule
    var b = IrWriter.start(ref module, "bad", .I64)
    b.ret(12)

    var interpreter: Interpreter
    let check = interpreter.load(ref module)
    Swag.require(not check.isValid() and check.function == 0)
    Swag.require(interpreter.call(0, []).status == .BadArguments)
}

#test
{
    // A program for Linux can call a function that follows the convention of Windows.
    let source = """

        #[Swag.CallingConvention(.WindowsX64)]
        alias Call = func(s32, f32, f64, u8, u64, f64)->f32

        #[Swag.CallingConvention(.C)]
        alias Plain = func(s32)->s32

        #[Swag.NoInline]
        func run(call: Call, a: s32, x: f32, y: f64, c: u8, d: u64, e: f64)->f64
        {
        var total = 0.0_f64
        for i in 3_u64
        {
        total += call(a, x, y, c, d + i, e) + cast(f64, x) + cast(f64, a) + y
        }

        return total + cast(f64, d) + e + cast(f64, c)
        }

        #main
        {
        #assert(#typeof(Call) != #typeof(Plain))
        let call = cast(Call, cast(*const void, ADDRESS_u64))
        Swag.print(cast(s64, run(call, -1, 0.5, 3, 7, 9, 1) * 2))
        }

        """

    var text = String.from(source)
    text.replace("ADDRESS", Format.toString("%", cast(u64, cast(*const void, ref windowsHost))))
    var expected = 0.0_f64
    for i in 3_u64
    {
        expected += windowsHost(-1, 0.5, 3, 7, 9 + i, 1) + 2.5
    }

    expectOutput(text, Format.toString("%", cast(s64, (expected + 17) * 2)), callsAddresses: true)
}
