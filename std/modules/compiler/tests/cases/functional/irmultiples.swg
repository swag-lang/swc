#global private
#global #[Swag.Safety(.Math | .Overflow, false)]     // The IR defines these results

using Core

// Tests whether a number is a multiple of a constant, for numbers around the multiples and at the ends of the type.

private func buildMultiples(type: IrType, divisor: u64, isSigned, isShared: bool)->IrModule
{
    const Shifts: [7] s64 = [0, 1, -1, 2, 7, -7, 60]

    var module: IrModule
    var b      = IrWriter.start(ref module, "multiples", .I64, [.I64, .I64, .I64, .I64])
    let by     = b.op(.Const, type, imm: divisor)
    var result = b.integer(.I64, 0)
    for i in 4_u32
    {
        let number   = type == .I64 ? i : b.op(.Truncate, type, i)
        let multiple = b.op(.Mul, type, number, by)
        for shift, k in Shifts
        {
            for from in [number, multiple]
            {
                let x    = b.op(.Add, type, from, b.integer(type, shift))
                let left = b.op(isSigned ? .RemS : .RemU, type, x, by)
                let test = b.op(k % 2 ? .Ne : .Eq, type, left, b.integer(type, 0))
                result = b.op(.Add, .I64, b.op(.Mul, .I64, result, b.integer(.I64, 3)), b.op(.ExtendU, .I64, test))
                if isShared and k == 3
                {
                    result = b.op(.Xor, .I64, result, type == .I64 ? left : b.op(.ExtendU, .I64, left))
                }
            }
        }
    }

    // The ends of the type, and what is next to them.
    for bits in [0_u64, 1, 0x8000_0000, 0x7FFF_FFFF, 0xFFFF_FFFF, 0x8000_0000_0000_0000, 0x7FFF_FFFF_FFFF_FFFF, 0xFFFF_FFFF_FFFF_FFFF]
    {
        let x    = b.op(.Xor, type, type == .I64 ? 0_u32 : b.op(.Truncate, type, 0), b.op(.Const, type, imm: type == .I64 ? bits : bits & 0xFFFF_FFFF))
        let test = b.op(.Eq, type, b.op(isSigned ? .RemS : .RemU, type, x, by), b.integer(type, 0))
        result = b.op(.Add, .I64, b.op(.Mul, .I64, result, b.integer(.I64, 3)), b.op(.ExtendU, .I64, test))
    }

    b.ret(result)
    return module
}

#test
{
    var dice = IrDice{17}
    for seed in seedCount(400)
    {
        let type     = dice.chance(50) ? IrType.I32 : .I64
        let isSigned = dice.chance(50)
        let isShared = dice.chance(10)
        let mask     = type == .I32 ? 0xFFFF_FFFF_u64 : Swag.U64.Max
        let most     = isSigned ? mask >> 1 : mask
        var divisor  = seed < 60 ? seed + 3 : (dice.next() >> dice.below(60)) & most
        if dice.chance(10)
        {
            divisor = most - dice.below(9)
        }

        // The remainder of a signed division by a negative number stays.
        if isSigned and dice.chance(15)
        {
            divisor = mask - dice.below(1000)
        }

        divisor = divisor < 3 ? 3 : divisor
        let source = buildMultiples(type, divisor, isSigned, isShared)
        let place  = Format.toString("% % %", type, divisor, isSigned)
        let check  = verifyModule(ref source)
        Swag.require(check.isValid(), check.message.toString())
        var module  = source
        var tester: MultipleTester
        let isPower = (divisor & (divisor - 1)) == 0
        Swag.require(tester.run(ref module.functions[0]) == (not isPower and divisor <= most), place.toString())
        Swag.require(verifyModule(ref module).isValid(), place.toString())
        optimizeModule(ref module, .Full)
        Swag.require(checkModule(ref module, ref source), place.toString())
    }
}
