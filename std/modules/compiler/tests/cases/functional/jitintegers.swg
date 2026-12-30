#global #[Swag.StrictSafety]
#global private
#global #[Swag.Safety(.Math | .Overflow | .NaN, false)]     // The IR defines these results

const Types: [4] IrType = [.I8, .I16, .I32, .I64]

const BinaryOps: [13] IrOp = [
    .Add, .Sub, .Mul, .And, .Or, .Xor, .Shl, .ShrS, .ShrU, .DivS, .DivU, .RemS, .RemU]

const CompareOps: [6] IrOp = [.Eq, .Ne, .LtS, .LeS, .LtU, .LeU]

// Operands around every limit that matters to an encoding or to a strength reduction.
const Operands: [40] u64 = [
    0, 1, 2, 3, 4, 5, 7, 8, 9, 10, 12, 16, 25, 60, 63, 100, 127, 128, 255, 256, 1000, 32767, 32768,
    65535, 65536, 1_000_000_007, 0x7FFF_FFFF, 0x8000_0000, 0xFFFF_FFFF, 0x1_0000_0000,
    0x7FFF_FFFF_FFFF_FFFF, 0x8000_0000_0000_0000, 0xFFFF_FFFF_FFFF_FFFF, 0xFFFF_FFFF_FFFF_FFFE,
    0xFFFF_FFFF_FFFF_FFFD, 0xFFFF_FFFF_FFFF_FFF9, 0xFFFF_FFFF_FFFF_FFF6, 0xFFFF_FFFF_FFFF_FF80,
    0xFFFF_FFFF_8000_0000, 0xCCCC_CCCC_CCCC_CCCD]

func isDivision(op: IrOp)->bool => op == .DivS or op == .DivU or op == .RemS or op == .RemU

// Whether `a op b` is defined.
func isValid(op: IrOp, type: IrType, b: u64)->bool
{
    let value = clip(type, b)
    if isDivision(op)
    {
        return value != 0
    }

    return not (op == .Shl or op == .ShrS or op == .ShrU) or value < widthOf(type) * 8
}

// What the caller leaves above a narrow argument must not matter.
func soil(type: IrType, bits: u64)->u64
{
    return type == .I64 ? bits : clip(type, bits) | (0xA5A5_A5A5_A5A5_A5A5 << cast(u32, widthOf(type) * 8))
}

// Checks every operation with its operands in registers, or one of them constant.
#test
{
    for type in Types
    {
        for op in BinaryOps
        {
            var b: IrBuilder
            discard buildBinary(ref b, op, type, type, null, null)
            for bits in Operands
            {
                let constant = bits
                discard buildBinary(ref b, op, type, type, null, isValid(op, type, bits) ? ref constant : null)
                discard buildBinary(ref b, op, type, type, ref constant, null)
            }

            for v in VariantCount
            {
                let variant = compileVariant(ref b.module, v)
                for x, i in Operands
                {
                    for y in Operands where isValid(op, type, y)
                    {
                        let dirtyX = soil(type, x)
                        let dirtyY = soil(type, y)
                        let wanted = clip(type, compute(op, type, type, clip(type, x), clip(type, y)))
                        Swag.require(clip(type, variant.call(0, dirtyX, dirtyY, 0, 0)) == wanted)
                        Swag.require(clip(type, variant.call(cast(u32, i) * 2 + 2, 0, dirtyY, 0, 0)) == wanted)
                    }

                    if not isValid(op, type, x)
                    {
                        continue
                    }

                    for y in Operands
                    {
                        let wanted = clip(type, compute(op, type, type, clip(type, y), clip(type, x)))
                        let index  = cast(u32, i) * 2 + 1
                        Swag.require(clip(type, variant.call(index, soil(type, y), 0, 0, 0)) == wanted)
                    }
                }
            }
        }
    }
}

// A difference can reuse the left register only when no copy of it survives.
#test
{
    var b: IrBuilder
    for type in [IrType.I32, .I64]
    {
        for keep in [false, true]
        {
            discard b.begin("difference", type, [IrType.I64, .I64])
            let left  = b.emit(.ExtendU, type, type, b.load(.I8, 0))
            let right = b.emit(.ExtendU, type, type, b.load(.I8, 1))
            let copy  = b.value(type)
            b.copy(copy, left)
            let diff = b.binary(.Sub, type, left, right)
            b.ret(type, keep ? b.binary(.Xor, type, diff, copy) : diff)
        }
    }

    for v in VariantCount
    {
        let variant = compileVariant(ref b.module, v)
        for x in [0_u64, 37, 255]
        {
            for y in [0_u64, 82, 255]
            {
                for type, i in [IrType.I32, .I64]
                {
                    let first  = cast(u64, ref x)
                    let second = cast(u64, ref y)
                    let index  = cast(u32, i) * 2
                    Swag.require(clip(type, variant.call(index, first, second, 0, 0)) == clip(type, x - #wrap y))
                    Swag.require(clip(type, variant.call(index + 1, first, second, 0, 0)) == clip(type, (x - #wrap y) ^ x))
                }
            }
        }
    }
}

// Adds a function that compares its parameters, or the first one to a constant, and gives the
// result as a value, through a branch or through a selection, possibly reversed.
func buildCompare(b: *IrBuilder, op: IrOp, type: IrType, form: u32, constant: maybe *const u64)
{
    discard b.begin("compare", .I64, [type, type])
    let right = constant ? b.constant(type, deref constant) : 1_u32
    var test  = b.compare(op, type, 0, right)
    if form >= 3
    {
        test = b.compare(.Eq, .I8, test, b.constant(.I8, 0))
    }

    let one  = b.constant(.I64, form >= 3 ? 0 : 1)
    let zero = b.constant(.I64, form >= 3 ? 1 : 0)
    switch form % 3
    {
    case 0:
        let result = b.emit(.ExtendU, .I64, .I64, test)
        b.ret(.I64, form >= 3 ? b.binary(.Xor, .I64, result, b.constant(.I64, 1)) : result)

    case 1:
        let yes = b.newBlock()
        let no  = b.newBlock()
        b.branch(test, yes, no)
        b.enter(yes)
        b.ret(.I64, one)
        b.enter(no)
        b.ret(.I64, zero)

    case 2:
        b.ret(.I64, b.emit(.Select, .I64, .I64, one, zero, test))
    }
}

#test
{
    for type in Types
    {
        for op in CompareOps
        {
            var b: IrBuilder
            for form in 6_u32
            {
                buildCompare(ref b, op, type, form, null)
                for bits in Operands
                {
                    let constant = bits
                    buildCompare(ref b, op, type, form, ref constant)
                }
            }

            for v in VariantCount
            {
                let variant = compileVariant(ref b.module, v)
                for form in 6_u32
                {
                    for y, i in Operands
                    {
                        for x in Operands
                        {
                            let wanted = compute(op, type, type, clip(type, x), clip(type, y))
                            let first  = form * (cast(u32, Operands.count) + 1)
                            Swag.require(variant.call(first, soil(type, x), soil(type, y), 0, 0) == wanted)
                            Swag.require(variant.call(first + 1 + cast(u32, i), soil(type, x), 0, 0, 0) == wanted)
                        }
                    }
                }
            }
        }
    }
}

// Checks the operations of one operand and the changes of width.
#test
{
    var b: IrBuilder
    for type in Types
    {
        for op in [IrOp.Neg, IrOp.Not]
        {
            discard b.begin("unary", type, [type])
            b.ret(type, b.unary(op, type, 0))
        }

        for into in Types where X64.sizeLog2(into) != X64.sizeLog2(type)
        {
            let isWider = X64.sizeLog2(into) > X64.sizeLog2(type)
            for op in [IrOp.ExtendS, IrOp.ExtendU, IrOp.Truncate] where (op == .Truncate) != isWider
            {
                // Give the whole register, to check that an extension clears it.
                discard b.begin("resize", into, [type])
                b.ret(into, b.emit(op, into, into, 0))

                // The same from a value whose register is already clean.
                discard b.begin("resize", into, [type])
                b.ret(into, b.emit(op, into, into, b.binary(.ShrU, type, 0, b.constant(type, 1))))
            }
        }
    }

    for v in VariantCount
    {
        let variant = compileVariant(ref b.module, v)
        for ref function, i in b.module.functions
        {
            for x in Operands
            {
                var interpreter = IrInterpreter{module: ref b.module}
                let from        = function.values[0]
                let wanted      = interpreter.run(cast(u32, i), [x])
                let result      = variant.call(cast(u32, i), soil(from, x), 0, 0, 0)
                Swag.require(clip(function.returnType, result) == clip(function.returnType, wanted))
            }
        }
    }
}

// The byte that chooses between zero and one can hold any nonzero
// value. Both orders must yield a single bit, even for wide results.
#test
{
    var b: IrBuilder
    for type in Types
    {
        for inverted in [false, true]
        {
            discard b.begin("pick", type, [.I8])
            let yes = b.constant(type, inverted ? 0 : 1)
            let no  = b.constant(type, inverted ? 1 : 0)
            b.ret(type, b.emit(.Select, type, type, yes, no, 0))
        }
    }

    for v in VariantCount
    {
        let variant = compileVariant(ref b.module, v)
        for type, i in Types
        {
            let at = cast(u32, i) * 2
            for x in 256_u64
            {
                let input = soil(.I8, x)
                Swag.require(clip(type, variant.call(at, input, 0, 0, 0)) == (x ? 1_u64 : 0))
                Swag.require(clip(type, variant.call(at + 1, input, 0, 0, 0)) == (x ? 0_u64 : 1))
            }
        }
    }
}
