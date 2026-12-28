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
    for _ in 10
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

// Writes divisions of a number, some where a test tells that it is small, and the same ones elsewhere.
private func addKnownDividends(module: *IrModule, seed: u64)
{
    var dice         = IrDice{seed}
    var b            = IrWriter.start(module, "dividends", .I64, [.I64, .I64, .I64, .I64])
    let type: IrType = dice.chance(50) ? .I32 : .I64
    let sum          = b.value(.I64)
    let wide         = b.op(.Add, .I64, 0, b.integer(.I64, dice.pick([0_s64, 0, 69, 0x7FFF_FFA0, 0x7FFF_FFFF, -2147483648])))
    let number       = type == .I64 ? wide : b.op(.Truncate, type, wide)
    let counter      = b.value(type)
    b.copy(sum, 1)
    b.copy(counter, b.integer(type, 0))
    let turn = b.addBlock()
    let last = b.addBlock()
    b.jump(turn)
    b.begin(turn)
    for _ in 4
    {
        let isCounter = dice.chance(40)
        let value     = isCounter ? counter : number
        let limit     = b.integer(type, dice.pick([1_s64, 7, 81, 1000, 70000]))
        let small     = b.addBlock()
        let next      = b.addBlock()
        let isLow     = b.op(dice.pick([IrOp.LtU, .LtU, .LtS]), type, value, limit)
        b.branch(dice.chance(50) ? isLow : b.op(.And, .I8, isLow, b.op(.LeS, type, b.integer(type, 0), value)), small, next)
        for isGuarded in [true, false]
        {
            b.begin(isGuarded ? small : next)
            for _ in 1 + dice.below(2)
            {
                let divisor = b.integer(type, dice.pick([3_s64, 9, 10, 100, 1000]))
                let rest    = b.op(.Sub, type, value, b.op(.Mul, type, b.op(.DivS, type, value, divisor), divisor))
                let result  = b.op(dice.pick(DivisionOps), type, dice.chance(30) ? rest : value, b.integer(type, dice.pick([3_s64, 9, 10])))
                b.copy(sum, b.op(.Add, .I64, b.op(.Mul, .I64, sum, b.integer(.I64, 31)), type == .I64 ? result : b.op(.ExtendS, .I64, result)))
            }

            if isGuarded
            {
                b.jump(next)
            }
        }
    }

    b.copy(counter, b.op(.Add, type, counter, b.integer(type, 1)))
    b.branch(b.op(.LtS, type, counter, b.integer(type, 95)), turn, last)
    b.begin(last)
    b.ret(sum)
}

// What a test tells of a dividend makes its division shorter, and not the same division elsewhere.
#test
{
    var unsigned, known: u32
    for seed in seedCount(60)
    {
        var module: IrModule
        addKnownDividends(ref module, seed)
        Swag.require(verifyModule(ref module).isValid())
        var source = module
        optimizeModule(ref module, .Full)
        for ref inst in module.functions[0].code where inst.op == .DivU or inst.op == .RemU
        {
            unsigned += 1
            known    += inst.detail != 0 ? 1 : 0
        }

        Swag.require(checkModule(ref module, ref source), Format.toString("seed %", seed).toString())
    }

    Swag.require(known > 100 and unsigned > known)
}
