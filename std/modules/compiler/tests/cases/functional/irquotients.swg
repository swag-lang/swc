#global private
#global #[Swag.Safety(.Math | .Overflow, false)]     // The IR defines these results

using Core

// Compares quotients with constants, for numbers around the limits and at the ends of the type.

private func buildQuotients(type: IrType, divisor, limit: u64, isSigned, isLost: bool)->IrModule
{
    const Shifts: [6] s64 = [0, 1, -1, 2, 7, -7]

    var module: IrModule
    var b      = IrWriter.start(ref module, "quotients", .I64, [.I64])
    let by     = b.op(.Const, type, imm: divisor)
    let most   = b.op(.Const, type, imm: limit)
    let zero   = b.integer(type, 0)
    var result = b.integer(.I64, 0)
    for i in 1_u32
    {
        let number   = type == .I64 ? i : b.op(.Truncate, type, i)
        let quotient = b.op(.Mul, type, by, most)
        for shift in Shifts
        {
            for from in [number, quotient, b.op(.Add, type, quotient, by), b.integer(type, 0), b.op(.ShrU, type, b.integer(type, -1), b.integer(type, 1))]
            {
                // The number can be written before the comparisons, or with its own quotient.
                let x = b.value(type)
                b.copy(x, b.op(.Add, type, from, b.integer(type, shift)))
                let q = shift == 2 ? x : b.value(type)
                b.emit(IrInst{op: isSigned ? .DivS : .DivU, type: type, dst: q, a: x, b: by})
                if isLost and q != x
                {
                    b.copy(x, q)
                }

                for op in [isSigned ? IrOp.LtS : .LtU, isSigned ? .LeS : .LeU, isSigned ? .LtU : .LtS, .Eq, .Ne]
                {
                    let first  = b.op(op, type, q, op == .Eq or op == .Ne ? zero : most)
                    let second = b.op(op, type, op == .Eq ? zero : most, q)
                    result = b.op(.Add, .I64, b.op(.Mul, .I64, result, b.integer(.I64, 3)), b.op(.ExtendU, .I64, first))
                    result = b.op(.Add, .I64, b.op(.Mul, .I64, result, b.integer(.I64, 3)), b.op(.ExtendU, .I64, second))
                }

                // The quotient can be written too.
                b.copy(q, from)
                result = b.op(.Xor, .I64, result, b.op(.ExtendU, .I64, b.op(isSigned ? .LtS : .LtU, type, q, most)))
                result = b.op(.Xor, .I64, result, type == .I64 ? x : b.op(.ExtendU, .I64, x))
            }
        }
    }

    b.ret(result)
    return module
}

#test
{
    var dice  = IrDice{23}
    var found = 0_u32
    for seed in seedCount(160)
    {
        let type     = dice.chance(50) ? IrType.I32 : .I64
        let isSigned = dice.chance(50)
        let mask     = type == .I32 ? 0xFFFF_FFFF_u64 : Swag.U64.Max
        var divisor  = seed < 40 ? seed + 1 : (dice.next() >> dice.below(60)) & mask
        var limit    = dice.chance(50) ? dice.below(20) : (dice.next() >> dice.below(60)) & mask
        if dice.chance(20)
        {
            limit = (mask >> dice.below(2)) - dice.below(3)
        }
        else if dice.chance(40)
        {
            limit = (mask >> dice.below(2)) / Math.max(divisor, 1_u64) + #wrap dice.below(3) - #wrap 1
        }

        divisor = divisor < 2 ? 2 : divisor
        limit   = limit & mask
        let source = buildQuotients(type, divisor, limit, isSigned, dice.chance(50))
        let place  = Format.toString("% % % %", type, divisor, limit, isSigned)
        let check  = verifyModule(ref source)
        Swag.require(check.isValid(), check.message.toString())
        var module = source
        var tester: QuotientTester
        found += tester.run(ref module.functions[0]) ? 1_u32 : 0
        Swag.require(verifyModule(ref module).isValid(), place.toString())
        Swag.require(checkModule(ref module, ref source), place.toString())
        optimizeModule(ref module, .Full)
        Swag.require(checkModule(ref module, ref source), place.toString())
    }

    Swag.require(found > 0, "no comparison changed")
}

// The loop that takes the digits of a number compares it with a hundred.
#test
{
    var module: IrModule
    var b      = IrWriter.start(ref module, "digits", .I64, [.I64])
    let number = b.value(.I64)
    let count  = b.value(.I64)
    let ten    = b.integer(.I64, 10)
    let one    = b.integer(.I64, 1)
    b.copy(number, 0)
    b.copy(count, one)
    let head = b.addBlock()
    let body = b.addBlock()
    let done = b.addBlock()
    b.jump(head)
    b.begin(head)
    b.branch(b.op(.LeU, .I64, ten, number), body, done)
    b.begin(body)
    b.emit(IrInst{op: .DivU, type: .I64, dst: number, a: number, b: ten})
    b.emit(IrInst{op: .Add, type: .I64, dst: count, a: count, b: one})
    b.jump(head)
    b.begin(done)
    b.ret(count)
    let source = module
    optimizeModule(ref module, .Full)
    Swag.require(checkModule(ref module, ref source))
    var hasHundred: bool
    for ref inst in module.functions[0].code
    {
        hasHundred = hasHundred or (inst.op == .Const and inst.imm == 100)
    }

    Swag.require(hasHundred, printFunction(ref module, 0).toString())
}
