#global #[Swag.StrictSafety]
#global private

// Operations that count bits or exchange bytes.
const BitOps: [4] IrOp = [.CountOnes, .LeadingZeros, .TrailingZeros, .SwapBytes]

// Computes `op` one bit at a time.
func slowBits(op: IrOp, type: IrType, value: u64)->u64
{
    let bits   = type == .I64 ? 64_u32 : 32
    var result = 0_u64
    switch op
    {
    case .CountOnes:
        for i in bits
        {
            result += value >> i & 1
        }

    case .LeadingZeros:
        while result < bits and not (value >> (bits - 1 - cast(u32, result)) & 1)
        {
            result += 1
        }

    case .TrailingZeros:
        while result < bits and not (value >> cast(u32, result) & 1)
        {
            result += 1
        }

    default:
        for i in bits / 8
        {
            result = result << 8 | (value >> (i * 8) & 0xFF)
        }
    }

    return result
}

// Writes a function that applies `op` to its first argument, or to what is `offset` bytes after the second one.
func buildBits(op: IrOp, type: IrType, isMemory: bool)->IrModule
{
    var module: IrModule
    var b     = IrWriter.start(ref module, "f", .I64, [.I64, .I64, .I64, .I64])
    let value = isMemory ? b.op(.Load, type, 1, imm: 8) : type == .I64 ? 0_u32 : b.op(.Truncate, type, 0)
    let found = b.op(op, type, value)
    b.ret(type == .I64 ? found : b.op(.ExtendU, .I64, found))
    return module
}

// Writes a function without argument that applies `op` to a constant.
func buildConstant(op: IrOp, type: IrType, value: u64)->IrModule
{
    var module: IrModule
    var b     = IrWriter.start(ref module, "f", .I64, [])
    let found = b.op(op, type, b.op(.Const, type, imm: type == .I64 ? value : value & Swag.U32.Max))
    b.ret(type == .I64 ? found : b.op(.ExtendU, .I64, found))
    return module
}

#test
{
    const Values: [..] const u64 = [0, 1, 2, 0x80, 0x8000, 0x1_0000, 0x7FFF_FFFF, 0x8000_0000, 0xFFFF_FFFF, 0x1_0000_0000,
                                    0x8000_0000_0000_0000, 0xFFFF_FFFF_FFFF_FFFF, 0x0102_0304_0506_0708, 0xF0E1_D2C3_0000_1200]
    for op in BitOps
    {
        for type in [IrType.I32, .I64]
        {
            for isMemory in [false, true]
            {
                let module = buildBits(op, type, isMemory)
                Swag.require(verifyModule(ref module).isValid())
                var plain: Interpreter
                requireLoaded(ref plain, ref module)
                let compiled = compileVariant(ref module, 0)
                for value in Values
                {
                    let wanted = slowBits(op, type, value)
                    var memory = [~value, value]
                    let place  = cast(u64, cast(*void, ref memory[0]))
                    Swag.require(compiled.call(0, value, place, 0, 0) == wanted)
                    Swag.require(isMemory or plain.call(0, [value, 0, 0, 0]).value == wanted)
                }
            }

            // What a constant gives is computed at once.
            for value in Values
            {
                var module = buildConstant(op, type, value)
                optimizeModule(ref module, .Full)
                for ref inst in module.functions[0].code
                {
                    Swag.require(inst.op != op)
                }

                var folded: Interpreter
                requireLoaded(ref folded, ref module)
                Swag.require(folded.call(0, []).value == slowBits(op, type, value))
            }
        }
    }
}

// No instruction counts the bits of a narrow integer.
#test
{
    var module: IrModule
    var b = IrWriter.start(ref module, "f", .I64, [.I64])
    b.ret(b.op(.ExtendU, .I64, b.op(.CountOnes, .I16, b.op(.Truncate, .I16, 0))))
    Swag.require(not verifyModule(ref module).isValid())
}

// Equality can only hold if all bits forced by a mask agree with the constant.
#test
{
    for type in [IrType.I8, .I16, .I32, .I64]
    {
        let high = 1_u64 << cast(u32, widthOf(type) * 8 - 1)
        let mask = high | 5
        for op in [IrOp.Or, .And]
        {
            for test in [IrOp.Eq, .Ne]
            {
                for bits in [0_u64, 1, high, mask, mask | 8]
                {
                    var module: IrModule
                    var b      = IrWriter.start(ref module, "mask", .I64, [.I64])
                    let input  = type == .I64 ? 0_u32 : b.op(.Truncate, type, 0)
                    let fixed  = b.op(.Const, type, imm: mask)
                    let value  = test == .Eq ? b.op(op, type, input, fixed) : b.op(op, type, fixed, input)
                    let result = b.op(test, type, value, b.op(.Const, type, imm: bits))
                    b.ret(b.op(.ExtendU, .I64, result))
                    optimizeSafely(ref module)
                    if (bits & mask) != (op == .Or ? mask : bits)
                    {
                        for ref inst in module.functions[0].code
                        {
                            Swag.require(inst.op != test and inst.op != op)
                        }
                    }

                    var folded: Interpreter
                    requireLoaded(ref folded, ref module)
                    for x in [0_u64, 1, 5, high, bits, Swag.U64.Max]
                    {
                        let masked   = op == .Or ? (x | mask) & maskOf(type) : x & mask
                        let expected = (masked == bits) == (test == .Eq)
                        Swag.require(folded.call(0, [x]).value == (expected ? 1_u64 : 0))
                    }
                }
            }
        }
    }
}

// The high bits of an extended byte and the bits fixed by its mask
// must agree with the same constant. Try every byte, including negatives.
#test
{
    for op in [IrOp.Or, .And]
    {
        for extension in [IrOp.ExtendU, .ExtendS]
        {
            for test in [IrOp.Eq, .Ne]
            {
                for bits in [0_u64, 5, 0x80, 0x85, 0xFFFF_FF85, 0x105]
                {
                    var module: IrModule
                    var b      = IrWriter.start(ref module, "wideMask", .I64, [.I64])
                    let input  = b.op(.Truncate, .I8, 0)
                    let byte   = b.op(op, .I8, input, b.integer(.I8, 0x85))
                    let value  = b.op(extension, .I32, byte)
                    let result = b.op(test, .I32, value, b.op(.Const, .I32, imm: bits))
                    b.ret(b.op(.ExtendU, .I64, result))
                    optimizeSafely(ref module)
                    var folded: Interpreter
                    requireLoaded(ref folded, ref module)
                    var possible = false
                    for x in 256_u64
                    {
                        let masked   = op == .Or ? x | 0x85 : x & 0x85
                        let expected = extension == .ExtendS and masked >= 128 ? masked | 0xFFFF_FF00 : masked
                        possible = possible or expected == bits
                        let matches = (expected == bits) == (test == .Eq)
                        Swag.require(folded.call(0, [x]).value == (matches ? 1_u64 : 0))
                    }

                    if not possible
                    {
                        for ref inst in module.functions[0].code
                        {
                            Swag.require(inst.op != test)
                        }
                    }
                }
            }
        }
    }
}

// The high flags do not affect a low flag, even through two choices. An overlapping
// flag must still change the sum. Include additions that wrap to zero.
#test
{
    const Types: [2] IrType = [.I32, .I64]
    for type in Types
    {
        let mask: u64 = type == .I32 ? 0xFFFF_FFFF : 0xFFFF_FFFF_FFFF_FFFF
        let values    = [0_u64, 1, 2, mask]
        for overlaps in [false, true]
        {
            for isLeft in [false, true]
            {
                var module: IrModule
                var b       = IrWriter.start(ref module, "flags", type, [type, type, type])
                let zero    = b.integer(type, 0)
                let first   = b.op(.Ne, type, 0, zero)
                let second  = b.op(.Ne, type, 1, zero)
                let set     = b.op(.Or, type, 2, b.integer(type, overlaps ? 3 : 2))
                let partial = b.op(.Select, type, set, 2, imm: first)
                let more    = b.op(.Or, type, partial, b.integer(type, 4))
                let flags   = b.op(.Select, type, more, partial, imm: second)
                let low     = b.op(.And, type, flags, b.integer(type, 1))
                let base    = b.op(.ShrU, type, 0, b.integer(type, 1))
                let sum     = b.op(.Add, type, isLeft ? base : 1, isLeft ? 1 : base)
                b.ret(b.op(.Select, type, sum, base, imm: b.op(.Ne, type, low, zero)))
                optimizeModule(ref module, .Full)
                Swag.require(verifyModule(ref module).isValid())
                if not overlaps
                {
                    var selected      = NoValue
                    var addsSelection = false
                    for ref inst in module.functions[0].code
                    {
                        Swag.require(inst.op != .Or)
                        if inst.op == .Select
                        {
                            selected = inst.dst
                        }

                        if inst.op == .Add and (inst.a == selected or inst.b == selected)
                        {
                            addsSelection = true
                        }
                    }

                    Swag.require(addsSelection)
                }

                var folded: Interpreter
                requireLoaded(ref folded, ref module)
                let compiled = compileVariant(ref module, 0)
                for x in values
                {
                    for y in values
                    {
                        for code in values
                        {
                            let half   = x >> 1
                            let use    = (code & 1) != 0 or (overlaps and x != 0)
                            let raw    = use ? half + #wrap y : half
                            let wanted = raw & mask
                            Swag.require(folded.call(0, [x, y, code]).value == wanted)
                            Swag.require(compiled.call(0, x, y, code, 0) == wanted)
                        }
                    }
                }
            }
        }
    }
}
