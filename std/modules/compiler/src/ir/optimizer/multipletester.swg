#global internal

using Core

// Tells whether a number is a multiple of a constant with one product, without its remainder.
//
// ```text
// x % 3 == 0           x * 0xAAAA_AAAB <= 0x5555_5555
// x % 6 == 0           rotated(x * 0xAAAA_AAAB, 1) <= 0x2AAA_AAAA
// ```
//
// An odd divisor `d` has an inverse among the integers of the type. The product with it exchanges the integers: the
// multiples of `d` give the quotients, which are the smallest results, and the other numbers all the results above.
// For an even one, a rotation puts above them the numbers whose low bits are not zero. A signed number is first moved
// up, for the negative multiples to come right below the other ones.
//
// See "Hacker's Delight", second edition, 10-17.
struct MultipleTester
{
    private
    {
        reads:  Array!{u32}     // Number of reads of each value
        writes: Array!{u32}     // Number of instructions that write it
        at:     Array!{u32}     // The last of them, or `NoValue`
        code:   Array!{IrInst}
    }
}

impl MultipleTester
{
    // Changes the tests of `function`, and tells whether there were some.
    mtd run(function: *IrFunction)->bool
        where ends .code
    {
        var isFound = false
        for ref inst in function.code
        {
            isFound = isFound or (inst.op == .RemU or inst.op == .RemS)
        }

        if not isFound
        {
            return false
        }

        .count(function)
        var tests = 0_u32
        for i in function.code.count
        {
            tests += .remainderOf(function, ref function.code[i]) != NoValue ? 1_u32 : 0
        }

        if tests == 0
        {
            return false
        }

        .code.clear()
        .code.reserve(function.code.count + tests * 10)
        for ref block in function.blocks
        {
            let first = cast(u32, .code.count)
            for i in block.first until block.first + block.count
            {
                let inst = function.code[i]
                let from = .remainderOf(function, ref inst)
                if from != NoValue
                {
                    .write(function, inst, function.code[from])
                    continue
                }

                .code.add(inst)
            }

            deref block = IrBlock{first, cast(u32, .code.count) - first}
        }

        swap(ref function.code, ref .code)
        return true
    }
}

private impl MultipleTester
{
    mtd count(function: *IrFunction)
    {
        reset(ref .reads, function.values.count, 0_u32)
        reset(ref .writes, function.values.count, 0_u32)
        reset(ref .at, function.values.count, NoValue)
        for i in function.paramCount
        {
            .writes[i] = 1
        }

        for ref inst, i in function.code
        {
            visitReads(function, inst)
            {
                .reads[deref operand] += 1
            }

            if writesValue(inst)
            {
                .writes[inst.dst] += 1
                .at[inst.dst]     = cast(u32, i)
            }
        }
    }

    // Returns the instruction of the remainder that `test` only compares with zero, or `NoValue`.
    mtd remainderOf(function: *IrFunction, test: *const IrInst)->u32
    {
        if test.op != .Eq and test.op != .Ne
        {
            return NoValue
        }

        let from = .writes[test.a] == 1 and .reads[test.a] == 1 ? .at[test.a] : NoValue
        if from == NoValue or not .isConstant(function, test.b, 0)
        {
            return NoValue
        }

        // The number must still be there.
        let inst = ref function.code[from]
        if (inst.op != .RemU and inst.op != .RemS) or
           (inst.type != .I32 and inst.type != .I64) or
           .writes[inst.a] != 1 or
           .writes[inst.b] != 1 or
           .at[inst.b] == NoValue or
           function.code[.at[inst.b]].op != .Const
        {
            return NoValue
        }

        // A power of two only needs a mask.
        let divisor = function.code[.at[inst.b]].imm & maskOf(inst.type)
        let isBelow = inst.op == .RemU or divisor <= maskOf(inst.type) >> 1
        return isBelow and divisor > 2 and divisor & (divisor - 1) ? from : NoValue
    }

    mtd isConstant(function: *IrFunction, value: u32, bits: u64)->bool
    {
        if .writes[value] != 1 or .at[value] == NoValue
        {
            return false
        }

        let inst = ref function.code[.at[value]]
        return inst.op == .Const and (inst.imm & maskOf(inst.type)) == bits
    }

    // Writes `test` with a product. The remainder stays, and nothing reads it.
    mtd write(function: *IrFunction, test, remainder: IrInst)
    {
        let type    = remainder.type
        let mask    = maskOf(type)
        let width   = cast(u32, sizeOf(type)) * 8
        let divisor = function.code[.at[remainder.b]].imm & mask
        let shift   = cast(u32, Math.trailingZeros(divisor))
        let odd     = divisor >> shift
        var value   = .compute(function, .Mul, type, remainder.a, inverseOf(odd) & mask, test.position)
        var most    = mask / divisor
        if remainder.op == .RemS
        {
            // The greatest multiple of the odd part, and the quotients on both sides of zero.
            let above = ((mask >> 1) / odd) & ~((1_u64 << shift) - 1)
            value = .compute(function, .Add, type, value, above, test.position)
            most  = (above * 2) >> shift
        }

        if shift
        {
            let low  = .compute(function, .ShrU, type, value, shift, test.position)
            let high = .compute(function, .Shl, type, value, width - shift, test.position)
            value = function.addValue(type)
            .code.add(IrInst{op: .Or, type: type, dst: value, a: low, b: high, position: test.position})
        }

        // `most < value` is the opposite.
        let limit   = function.addValue(type)
        let isEqual = test.op == .Eq
        .code.add(IrInst{op: .Const, type: type, dst: limit, imm: most, position: test.position})
        .code.add(IrInst{op: isEqual ? .LeU : .LtU, type: type, dst: test.dst, a: isEqual ? value : limit, b: isEqual ? limit : value, position: test.position})
    }

    // Computes `a op number`.
    mtd compute(function: *IrFunction, op: IrOp, type: IrType, a: u32, number: u64, position: u32)->u32
    {
        let constant = function.addValue(type)
        let result   = function.addValue(type)
        .code.add(IrInst{op: .Const, type: type, dst: constant, imm: number, position: position})
        .code.add(IrInst{op: op, type: type, dst: result, a: a, b: constant, position: position})
        return result
    }
}

// Returns the integer whose product with `odd` is one, modulo 2 to the 64. Each step doubles the bits that are right,
// and `odd` is its own inverse on three of them.
private func inverseOf(odd: u64)->u64
{
    const Steps = 5

    var result = odd
    for _ in Steps
    {
        result = result * #wrap (2 - #wrap odd * #wrap result)
    }

    return result
}
