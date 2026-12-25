#global private

using Core

private const DivisionOps: [4] IrOp = [.DivS, .RemS, .DivU, .RemU]

// Writes divisions of a few variables, which other divisions change, with something else between them.
private func addDivisions(module: *IrModule, seed: u64)
{
    var dice = IrDice{seed}
    var b    = IrWriter.start(module, "divisions", .I64, [.I64, .I64, .I64, .I64])
    let type:   IrType = dice.chance(30) ? .I16 : dice.chance(50) ? .I32 : .I64
    let slot = b.op(.SlotAddress, .I64, b.slot(8))
    var values: [4] IrValue
    for i in 4_u32
    {
        values[i] = b.value(type)
        b.copy(values[i], type == .I64 ? i : b.op(.Truncate, type, i))
    }

    // The last variable is a divisor that is zero for some inputs, and the constants are the usual ones.
    let ten = b.integer(type, dice.chance(50) ? 10 : -1)
    for 10
    {
        let isSigned = dice.chance(50)
        let first    = DivisionOps[(isSigned ? 0_u32 : 2) + dice.below(2)]
        let last     = DivisionOps[(isSigned == dice.chance(90) ? 0_u32 : 2) + dice.below(2)]
        let a        = values[dice.below(4)]
        let divisor  = dice.chance(50) ? ten : dice.chance(20) ? values[3] : b.op(.Or, type, values[dice.below(4)], b.integer(type, 1))
        let one      = dice.chance(80) ? b.value(type) : values[dice.below(4)]
        b.copy(one, b.op(first, type, a, divisor))
        if dice.chance(20)
        {
            b.store(type, slot, one)
        }

        if dice.chance(20)
        {
            b.copy(values[dice.below(4)], b.op(.Add, type, values[dice.below(4)], one))
        }

        let other = b.op(last, type, a, divisor)
        b.copy(values[dice.below(4)], dice.chance(50) ? other : b.op(.Xor, type, other, one))
        b.copy(values[dice.below(4)], b.op(.Mul, type, b.op(.Add, type, one, values[dice.below(4)]), b.integer(type, 0x9E35)))
    }

    var sum = b.integer(.I64, 0)
    for value in values
    {
        sum = b.op(.Add, .I64, b.op(.Mul, .I64, sum, b.integer(.I64, 31)), type == .I64 ? value : b.op(.ExtendU, .I64, value))
    }

    b.ret(sum)
}

private func countDivisions(module: *const IrModule)->u32
{
    var count = 0_u32
    for op in DivisionOps
    {
        count += countOf(module, 0, op)
    }

    return count
}

// Runs the divisions as they are written, and once merged.
#test
{
    var before, after: u32
    for seed in 1500_u64
    {
        var module: IrModule
        addDivisions(ref module, seed)
        Swag.require(verifyModule(ref module).isValid())
        var merged = module
        optimizeModule(ref merged, .Full)
        Swag.require(checkModule(ref merged, ref module), Format.toString("seed %", seed).toString())
        before += countDivisions(ref module)
        after  += countDivisions(ref merged)
    }

    Swag.require(after * 10 < before * 9, Format.toString("% %", before, after).toString())
}

// Two results share one division only when they have the same operands, taken in the same way.
#test
{
    enum DivisionShape { QuotientFirst, RemainderFirst, OtherSign, Changed, Swapped, Narrow }
    for shape in DivisionShape
    {
        var module: IrModule
        let type:   IrType = shape == .Narrow ? .I16 : .I32
        var b = IrWriter.start(ref module, "pair", type, [type, type, type])
        let a = b.value(type)
        b.copy(a, 0)
        b.store(type, b.op(.SlotAddress, .I64, b.slot(8)), a)
        let one = b.op(shape == .RemainderFirst ? .RemU : .DivU, type, a, 1)
        if shape == .Changed
        {
            b.copy(a, 2)
        }

        let isSwapped = shape == .Swapped
        let op: IrOp  = shape == .RemainderFirst ? .DivU : shape == .OtherSign ? .RemS : .RemU
        let other     = b.op(op, type, isSwapped ? 1 : a, isSwapped ? a : 1)
        b.ret(b.op(.Xor, type, one, other))
        optimizeModule(ref module, .Full)
        Swag.require(countDivisions(ref module) == (shape <= .RemainderFirst ? 1_u32 : 2))
    }
}
