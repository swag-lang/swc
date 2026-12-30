#global private

using Core

private const Samples: [..] const u64 = [0, 1, 2, 3, 7, 0x7F, 0x80, 0xFF, 0x7FFF, 0x8000, 0xFFFF, 0x7FFF_FFFF, 0x8000_0000,
                                         0xFFFF_FFFF, 0x1234_5678_9ABC_DEF0, 0x7FFF_FFFF_FFFF_FFFF, 0x8000_0000_0000_0000,
                                         0xFFFF_FFFF_FFFF_FFFF]

private const Doubles: [..] const f64 = [0.0, -0.0, 0.5, 1.0, -1.5, 2.0, 1.0e10, -3.0e18, 1.7e19, 127.9, 255.5, 1.0e300]

// Runs `op` on the parameters, and checks that folding gives the same result when it gives one.
private func requireSame(op: IrOp, type: IrType, a, b: u64)
{
    let folded = foldBinary(op, type, a, b)
    let run    = evaluateBinary(op, type, a, b)
    if folded.isKnown and (not run.isFinished() or run.value != folded.bits)
    {
        Console.println(Format.toString("%.% %, %: % instead of %", nameOf(op), nameOf(type), a, b, folded.bits, run.value))
        Swag.require(false)
    }

    if traitsOf(op) & .Divides
    {
        Swag.require(folded.isKnown == run.isFinished())
    }
}

private func requireSameUnary(op: IrOp, from, target: IrType, a: u64, mustFold: bool)
{
    let folded = foldUnary(op, target, from, a)
    Swag.require(folded.isKnown or not mustFold)
    if folded.isKnown
    {
        let run = evaluateUnary(op, from, target, a)
        if run.value != folded.bits
        {
            Console.println(Format.toString("%.% %: % instead of %", nameOf(op), nameOf(target), a, folded.bits, run.value))
            Swag.require(false)
        }
    }
}

private const Integers: [..] const IrType = [.I8, .I16, .I32, .I64]

#test
{
    // Integer operations fold to what the program computes, and never when it traps.
    const Operations: [..] const IrOp = [.Add, .Sub, .Mul, .And, .Or, .Xor, .DivU, .RemU, .DivS, .RemS, .Eq, .Ne, .LtS, .LeS,
                                         .LtU, .LeU]
    const Shifts: [..] const IrOp = [.Shl, .ShrS, .ShrU]
    for type in Integers
    {
        for a in Samples
        {
            for b in Samples
            {
                for op in Operations
                {
                    requireSame(op, type, a & maskOf(type), b & maskOf(type))
                }
            }

            for op in Shifts
            {
                let bits = sizeOf(type) * 8
                requireSame(op, type, a & maskOf(type), 0)
                requireSame(op, type, a & maskOf(type), 3)
                requireSame(op, type, a & maskOf(type), bits - 1)
                Swag.require(not foldBinary(op, type, a & maskOf(type), bits).isKnown)
            }
        }
    }
}

#test
{
    // Float operations fold to what the program computes, except when that is not a number.
    const Operations: [..] const IrOp = [.AddF, .SubF, .MulF, .DivF, .EqF, .NeF, .LtF, .LeF]
    for op in Operations
    {
        for a in Doubles
        {
            for b in Doubles
            {
                requireSame(op, .F64, cast #bit (u64, a), cast #bit (u64, b))
                requireSame(op, .F32, cast #bit (u32, cast(f32, Swag.min(a, 1.0e30))), cast #bit (u32, cast(f32, Swag.min(b, 1.0e30))))
            }
        }
    }

    Swag.require(not foldBinary(.DivF, .F64, 0, 0).isKnown)
    Swag.require(not foldBinary(.SubF, .F64, cast #bit (u64, Swag.F64.Inf), cast #bit (u64, Swag.F64.Inf)).isKnown)
}

#test
{
    // Unary operations and conversions.
    for from in Integers
    {
        for sample in Samples
        {
            let a = sample & maskOf(from)
            requireSameUnary(.Neg, from, from, a, true)
            requireSameUnary(.Not, from, from, a, true)
            requireSameUnary(.IntToFloatS, from, .F64, a, true)
            requireSameUnary(.IntToFloatU, from, .F64, a, true)
            requireSameUnary(.IntToFloatS, from, .F32, a, true)
            requireSameUnary(.IntToFloatU, from, .F32, a, true)
            for target in Integers
            {
                if sizeOf(target) > sizeOf(from)
                {
                    requireSameUnary(.ExtendS, from, target, a, true)
                    requireSameUnary(.ExtendU, from, target, a, true)
                }
                else if sizeOf(target) < sizeOf(from)
                {
                    requireSameUnary(.Truncate, from, target, a, true)
                }
            }
        }
    }

    for value in Doubles
    {
        let bits = cast #bit (u64, value)
        requireSameUnary(.NegF, .F64, .F64, bits, true)
        requireSameUnary(.SqrtF, .F64, .F64, bits, false)
        for op in [IrOp.FloorF, .CeilF, .TruncF, .RoundF]
        {
            requireSameUnary(op, .F64, .F64, bits, true)
            requireSameUnary(op, .F32, .F32, cast #bit (u32, cast(f32, value)), true)
        }

        for target in Integers
        {
            requireSameUnary(.FloatToIntS, .F64, target, bits, false)
            requireSameUnary(.FloatToIntU, .F64, target, bits, false)
        }

        if value < 1.0e30
        {
            requireSameUnary(.FloatToFloat, .F64, .F32, bits, true)
            requireSameUnary(.FloatToFloat, .F32, .F64, cast #bit (u32, cast(f32, value)), true)
        }
    }

    // A result that the integer type cannot hold is left to the program.
    Swag.require(not foldUnary(.FloatToIntS, .I8, .F64, cast #bit (u64, 128.0_f64)).isKnown)
    Swag.require(not foldUnary(.FloatToIntU, .I8, .F64, cast #bit (u64, -1.0_f64)).isKnown)
    Swag.require(foldUnary(.FloatToIntS, .I8, .F64, cast #bit (u64, -128.0_f64)).bits == 0x80)
}

#test
{
    // A fused operation folds to what the program computes, with a single rounding.
    for type in [IrType.F32, IrType.F64]
    {
        var module: IrModule
        var builder = IrWriter.start(ref module, "fused", type, [type, type, type])
        builder.ret(builder.op(.MulAddF, type, 0, 1, 2))
        var interpreter: Interpreter
        requireLoaded(ref interpreter, ref module)
        for a in Doubles
        {
            for b in Doubles
            {
                for c in Doubles
                {
                    var bits: [3] u64 = [cast #bit (u64, a), cast #bit (u64, b), cast #bit (u64, c)]
                    if type == .F32
                    {
                        bits = [cast #bit (u32, cast(f32, Swag.min(a, 1.0e30))),
                                cast #bit (u32, cast(f32, Swag.min(b, 1.0e30))),
                                cast #bit (u32, cast(f32, Swag.min(c, 1.0e30)))]
                    }

                    let folded = foldMulAdd(type, bits[0], bits[1], bits[2])
                    let run    = interpreter.call(0, bits)
                    Swag.require(run.isFinished())
                    Swag.require(not folded.isKnown or run.value == folded.bits)
                }
            }
        }
    }

    // The part of the product that a rounding would lose is all that is left.
    let x = cast #bit (u32, 1.0_f32 + 1.0 / 4096.0)
    let y = cast #bit (u32, -1.0_f32 - 1.0 / 2048.0)
    Swag.require(foldMulAdd(.F32, x, x, y).bits == cast #bit (u32, 1.0_f32 / 16777216.0))
    let u = cast #bit (u64, 1.0_f64 + 1.0 / 134217728.0)
    let v = cast #bit (u64, -1.0_f64 - 1.0 / 67108864.0)
    Swag.require(foldMulAdd(.F64, u, u, v).bits == cast #bit (u64, 1.0_f64 / 18014398509481984.0))

    let infinite = cast #bit (u64, Swag.F64.Inf)
    Swag.require(not foldMulAdd(.F64, 0, infinite, 0).isKnown)
}

// Converting a number known to be positive rounds as if nothing was known, next to the middle of two floats too.
#test
{
    const Middles = [0x4000_0040_0000_0000_u64, 0x4000_00C0_0000_0000, 0x8000_0080_0000_0000, 0x0100_0001, 0x0100_0003, 0x20_0000_0000_0001]

    var b: IrBuilder
    for type in [IrType.F32, .F64]
    {
        let integer = type == .F32 ? IrType.I32 : .I64
        for k in 3
        {
            discard b.begin("convert", .I64, [IrType.I64, IrType.I64, IrType.I64, IrType.I64])
            let value = k == 0 ? b.binary(.ShrU, .I64, 0, b.constant(.I64, 1))
                        : k == 1 ? b.binary(.And, .I64, 0, b.constant(.I64, 0x7FFF_FFFF_FFFF_FFFF))
                        : b.emit(.ExtendU, .I64, .I64, b.emit(.Truncate, .I32, .I32, 0))
            let bits = b.emit(.BitCast, integer, integer, b.emit(.IntToFloatU, type, type, value))
            b.ret(.I64, type == .F32 ? b.emit(.ExtendU, .I64, .I64, bits) : bits)
        }
    }

    var fast = b.module
    optimizeModule(ref fast, .Full)
    for v in VariantCount
    {
        let plain   = compileVariant(ref b.module, v)
        let variant = compileVariant(ref fast, v)
        for i in cast(u32, b.module.functions.count)
        {
            for middle in Middles
            {
                for offset in 5_u64
                {
                    let input = middle + offset - 2
                    Swag.require(variant.call(i, input, 0, 0, 0) == plain.call(i, input, 0, 0, 0))
                }
            }
        }
    }
}

// Optimizes `x op constant`, and tells whether the operation is another one now. The result must not change.
private func isRewritten(op: IrOp, type: IrType, constant: u64, isFirst = false)->bool
{
    var module: IrModule
    var b     = IrWriter.start(ref module, "rewritten", .I64, [.I64, .I64, .I64, .I64])
    let small = b.op(.Truncate, .I32, 0)
    let x     = type == .F64 ? b.op(.BitCast, .F64, 0) : b.op(.BitCast, .F32, small)
    let c     = b.op(.Const, type, imm: constant)
    let y     = b.op(op, type, isFirst ? c : x, isFirst ? x : c)

    // The bits of a number that is not one depend on the machine.
    let isNumber = b.op(.EqF, type, y, y)
    let bits     = type == .F64 ? b.op(.BitCast, .I64, y) : b.op(.ExtendU, .I64, b.op(.BitCast, .I32, y))
    b.ret(b.op(.Select, .I64, bits, b.integer(.I64, 1), isNumber))
    let source = module
    optimizeModule(ref module, .Full)
    const Floats: [7] u64 = [0x3FF8_0000_0000_0000, 0xFE37_E43C_8800_759C, 0x0010_0000_0000_0001, 0x406C_CCCD, 0x0080_0001,
                             0x7F7F_FFFF, 0x7FEF_FFFF_FFFF_FFFF]
    for i in Samples.count + Floats.count
    {
        let value  = i < Samples.count ? Samples[i] : Floats[i - Samples.count]
        var before = IrInterpreter{module: ref source}
        var after  = IrInterpreter{module: ref module}
        Swag.require(before.run(0, [value, 0, 0, 0]) == after.run(0, [value, 0, 0, 0]))
    }

    for ref inst in module.functions[0].code where inst.op == op
    {
        return false
    }

    return true
}

#test
{
    // Twice a number is a sum, and dividing by a power of two is multiplying, as long as both are exact.
    Swag.require(isRewritten(.MulF, .F64, cast #bit (u64, 2.0_f64)))
    Swag.require(isRewritten(.MulF, .F64, cast #bit (u64, 2.0_f64), true))
    Swag.require(isRewritten(.MulF, .F32, cast #bit (u32, 2.0_f32)))
    Swag.require(not isRewritten(.MulF, .F64, cast #bit (u64, -2.0_f64)))
    Swag.require(isRewritten(.DivF, .F64, cast #bit (u64, 8.0_f64)))
    Swag.require(isRewritten(.DivF, .F64, cast #bit (u64, -0.25_f64)))
    Swag.require(isRewritten(.DivF, .F32, cast #bit (u32, 1024.0_f32)))
    Swag.require(not isRewritten(.DivF, .F64, cast #bit (u64, 3.0_f64)))
    Swag.require(not isRewritten(.DivF, .F64, 0))
    Swag.require(not isRewritten(.DivF, .F64, cast #bit (u64, 8.0_f64), true))

    // The inverse of the smallest numbers is infinite, and that of the greatest ones is not exact.
    for exponent in [0x001_u64, 0x7FD, 0x7FE, 0x7FF]
    {
        Swag.require(not isRewritten(.DivF, .F64, exponent << 52))
    }

    Swag.require(isRewritten(.DivF, .F64, 0x002_u64 << 52) and isRewritten(.DivF, .F64, 0x7FC_u64 << 52))
}

// A square plus zero needs one multiplication. A product with two different factors can be negative zero.
#test
{
    for type in [IrType.F32, .F64]
    {
        for isSquare in [false, true]
        {
            var module: IrModule
            var b    = IrWriter.start(ref module, "square", type, [type, type])
            let zero = b.op(.Const, type)
            b.ret(b.op(.MulAddF, type, 0, isSquare ? 0 : 1, zero))
            let plain = module
            optimizeModule(ref module, .Full)
            Swag.require(verifyModule(ref module).isValid())
            Swag.require(countOf(ref module, 0, .MulF) == (isSquare ? 1 : 0), printModule(ref module).toString())
            Swag.require(countOf(ref module, 0, .MulAddF) == (isSquare ? 0 : 1))
            for ref inst in module.functions[0].code where inst.op == .MulF
            {
                Swag.require(isRounded(inst))
            }

            let one = type == .F64 ? cast #bit (u64, 1.0_f64) : cast(u64, cast #bit (u32, 1.0_f32))
            for x in Samples
            {
                var before = IrInterpreter{module: ref plain}
                var after  = IrInterpreter{module: ref module}
                Swag.require(before.run(0, [x, one]) == after.run(0, [x, one]))
            }
        }
    }
}

// A variable that gets the same constant on two ways is this constant.
#test
{
    for other in [5_s64, 6]
    {
        var module: IrModule
        var b     = IrWriter.start(ref module, "ways", .I64, [.I64])
        let x     = b.value(.I64)
        let left  = b.addBlock()
        let right = b.addBlock()
        let done  = b.addBlock()
        b.branch(b.op(.LtS, .I64, 0, b.integer(.I64, 9)), left, right)
        b.begin(left)
        b.copy(b.value(.I64), 0)
        b.emit({op: .Const, type: .I64, dst: x, imm: 5})
        b.jump(done)
        b.begin(right)
        b.emit({op: .Const, type: .I64, dst: x, imm: cast(u64, other)})
        b.jump(done)
        b.begin(done)
        b.ret(b.op(.Mul, .I64, x, x))
        optimizeModule(ref module, .Fast)
        var isFolded: bool
        for ref inst in module.functions[0].code where inst.op == .Const and inst.imm == 25
        {
            isFolded = true
        }

        Swag.require(isFolded == (other == 5))
        for value in [1_u64, 20]
        {
            var run = IrInterpreter{module: ref module}
            Swag.require(run.run(0, [value]) == (value < 9 or other == 5 ? 25 : 36))
        }
    }
}

// A parameter that also gets a constant is not this constant.
#test
{
    var module: IrModule
    var b     = IrWriter.start(ref module, "kept", .I64, [.I64, .I64])
    let write = b.addBlock()
    let done  = b.addBlock()
    b.branch(b.op(.LtS, .I64, 1, b.integer(.I64, 9)), write, done)
    b.begin(write)
    b.emit({op: .Const, type: .I64, dst: 0, imm: 5})
    b.jump(done)
    b.begin(done)
    b.ret(0)
    optimizeModule(ref module, .Full)
    for value in [1_u64, 20]
    {
        var run = IrInterpreter{module: ref module}
        Swag.require(run.run(0, [77, value]) == (value < 9 ? 5 : 77))
    }
}

// A nested choice can prove an entry test or leave one limit on the other side of it.
#test
{
    for last in [4_u64, 0xFFFF_FFFF]
    {
        for isLeft in [false, true]
        {
            var module: IrModule
            var b      = IrWriter.start(ref module, "limit", .I8, [.I8, .I8])
            let other  = b.op(.Select, .I32, b.integer(.I32, 3), b.integer(.I32, last), 1)
            let limit  = b.op(.Select, .I32, b.integer(.I32, 2), other, 0)
            let one    = b.integer(.I32, 1)
            b.ret(b.op(.LtS, .I32, isLeft ? one : limit, isLeft ? limit : one))
            optimizeModule(ref module, .Full)
            if last == 4
            {
                Swag.require(countOf(ref module, 0, .Select) == 0 and countOf(ref module, 0, .LtS) == 0)
            }

            for x in 2_u64
            {
                for y in 2_u64
                {
                    var run = IrInterpreter{module: ref module}
                    let positive = x != 0 or y != 0 or last == 4
                    Swag.require(run.run(0, [x, y]) == (isLeft == positive ? 1_u64 : 0))
                }
            }
        }
    }
}

// A threshold between two sets of choices recovers the first condition or its opposite.
#test
{
    for inverted in [false, true]
    {
        var module: IrModule
        var b      = IrWriter.start(ref module, "threshold", .I8, [.I8])
        let first  = b.op(.LtU, .I8, 0, b.integer(.I8, 128))
        let second = b.op(.LtU, .I8, 0, b.integer(.I8, 224))
        let two    = b.integer(.I32, 2)
        let other  = b.op(.Select, .I32, b.integer(.I32, 3), b.integer(.I32, 4), second)
        let size   = b.op(.Select, .I32, two, other, first)
        b.ret(inverted ? b.op(.LtS, .I32, two, size) : b.op(.LeS, .I32, size, two))
        optimizeModule(ref module, .Full)
        Swag.require(countOf(ref module, 0, .Select) == 0, printModule(ref module).toString())
        for value in 256_u64
        {
            var run = IrInterpreter{module: ref module}
            Swag.require(run.run(0, [value]) == ((value < 128) != inverted ? 1_u64 : 0))
        }
    }
}

// Testing the sign bit alone does not need the mask. A second bit can change the answer.
#test
{
    for type in Integers
    {
        let high = 1_u64 << (widthOf(type) * 8 - 1)
        for mask in [high, high | 1]
        {
            for op in [IrOp.Eq, .Ne]
            {
                for bits in [0_u64, high]
                {
                    var module: IrModule
                    var b        = IrWriter.start(ref module, "sign", .I8, [type])
                    let constant = b.integer(type, cast #bit (s64, mask))
                    let part     = op == .Eq ? b.op(.And, type, 0, constant) : b.op(.And, type, constant, 0)
                    b.ret(b.op(op, type, part, b.integer(type, cast #bit (s64, bits))))
                    optimizeModule(ref module, .Full)
                    if mask == high
                    {
                        Swag.require(countOf(ref module, 0, .And) == 0)
                    }

                    for value in Samples
                    {
                        var run = IrInterpreter{module: ref module}
                        let expected = ((value & mask) == bits) == (op == .Eq)
                        Swag.require(run.run(0, [value]) == (expected ? 1_u64 : 0))
                    }
                }
            }
        }
    }
}

// A mask that only changes discarded bits does not survive truncation, even if it is on the left.
#test
{
    for type in [IrType.I8, .I16, .I32]
    {
        let low = maskOf(type)
        for op in [IrOp.And, .Or, .Xor]
        {
            for changes in [false, true]
            {
                let mask = (op == .And ? low : ~low) ^ (changes ? 1_u64 : 0)
                for left in [false, true]
                {
                    var module: IrModule
                    var b    = IrWriter.start(ref module, "low", type, [.I64])
                    let bits = b.integer(.I64, cast #bit (s64, mask))
                    let part = b.op(op, .I64, left ? bits : 0, left ? 0 : bits)
                    b.ret(b.op(.Truncate, type, part))
                    optimizeModule(ref module, .Full)
                    if not changes
                    {
                        Swag.require(countOf(ref module, 0, op) == 0)
                    }

                    for value in Samples
                    {
                        var run = IrInterpreter{module: ref module}
                        let expected = op == .And ? value & mask : op == .Or ? value | mask : value ^ mask
                        Swag.require(run.run(0, [value]) == (expected & low))
                    }
                }
            }
        }
    }
}
