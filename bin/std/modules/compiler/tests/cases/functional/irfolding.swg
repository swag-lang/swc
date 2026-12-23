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
