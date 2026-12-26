#global internal

using Core

// Compares a number with a product instead of comparing its quotient, which takes a division.
//
// ```text
// q = x / 10            old = x
// if q >= 10            q   = x / 10
//                       if old >= 100
// ```
//
// The loop that takes the digits of a number then knows that it ends without waiting for the last division. Both numbers
// can be signed when the limit is above zero: a quotient of a negative number is not above zero.
//
// The division and the comparison are in the same block. The division stays, and goes away later when nothing reads it.
struct QuotientTester
{
    private
    {
        writes: Array!{u32}           // Number of instructions that write each value
        at:     Array!{u32}           // The last of them, or `NoValue`
        open:   Array!{Quotient}      // Divisions of the block whose quotient did not change
        tests:  Array!{LimitTest}     // In the order of their comparisons
        saved:  Array!{u32}           // Value that has the number that each instruction divides, or `NoValue`
        code:   Array!{IrInst}
    }
}

// Division by a constant.
private struct Quotient
{
    at:      u32
    divisor: u64
    isLost:  bool     // Something wrote the number since
}

// Comparison to write.
private struct LimitTest
{
    at:      u32
    from:    u32      // The division
    limit:   u64      // The number is compared with this
    isBelow: bool     // It must be below, or else it must not
}

impl QuotientTester
{
    // Changes the comparisons of `function`, and tells whether there were some.
    mtd run(function: *IrFunction)->bool
        where ends .code
        where ends .open
        where ends .tests
        where ends function.values
    {
        var isFound = false
        for ref inst in function.code
        {
            isFound = isFound or isQuotient(inst)
        }

        if not isFound
        {
            return false
        }

        .count(function)
        .tests.clear()
        reset(ref .saved, function.code.count, NoValue)
        for ref block in function.blocks
        {
            .open.clear()
            for at in block.first until block.first + block.count
            {
                .visit(function, at)
            }
        }

        if not .tests.count
        {
            return false
        }

        .rewrite(function)
        return true
    }
}

private func isQuotient(inst: *const IrInst)->bool
{
    return (inst.op == .DivU or inst.op == .DivS) and (inst.type == .I32 or inst.type == .I64)
}

private impl QuotientTester
{
    mtd count(function: *IrFunction)
    {
        reset(ref .writes, function.values.count, 0_u32)
        reset(ref .at, function.values.count, NoValue)
        for i in function.paramCount
        {
            .writes[i] = 1
        }

        for ref inst, i in function.code where writesValue(inst)
        {
            .writes[inst.dst] += 1
            .at[inst.dst]     = cast(u32, i)
        }
    }

    mtd const isConstant(function: *const IrFunction, value: u32)->bool
    {
        return .writes[value] == 1 and .at[value] != NoValue and function.code[.at[value]].op == .Const
    }

    mtd visit(function: *IrFunction, at: u32)
        where ends .open
        where ends .tests
        where ends function.values
    {
        const MaxOpen = 8_u64

        let inst = ref function.code[at]
        .findTest(function, at)
        if not writesValue(inst)
        {
            return
        }

        // Another quotient takes the place of the one that `dst` had.
        var i = .open.count
        while i
        {
            i -= 1
            let division = ref function.code[.open[i].at]
            if division.dst == inst.dst
            {
                .open[i] = .open.back()
                discard .open.popBack()
            }
            else if division.a == inst.dst
            {
                .open[i].isLost = true
            }
        }

        if not isQuotient(inst) or .open.count == MaxOpen or not .isConstant(function, inst.b)
        {
            return
        }

        let most    = inst.op == .DivS ? maskOf(inst.type) >> 1 : maskOf(inst.type)
        let divisor = function.code[.at[inst.b]].imm & maskOf(inst.type)
        if divisor > 1 and divisor <= most
        {
            .open.add(Quotient{at, divisor, inst.dst == inst.a})
        }
    }

    // Notes the comparison at `at` when it is one of a quotient with a constant.
    mtd findTest(function: *IrFunction, at: u32)
        where ends .tests
        where ends function.values
    {
        let test    = ref function.code[at]
        let isEqual = test.op == .Eq or test.op == .Ne
        if not isEqual and test.op != .LtU and test.op != .LeU and test.op != .LtS and test.op != .LeS
        {
            return
        }

        for ref entry in .open
        {
            let division = ref function.code[entry.at]
            let isLeft   = test.a == division.dst
            let isSigned = division.op == .DivS
            if test.type != division.type or
               (not isLeft and test.b != division.dst) or
               not .isConstant(function, isLeft ? test.b : test.a)
            {
                continue
            }

            // Write it as `quotient < count` or its opposite.
            var count   = function.code[.at[isLeft ? test.b : test.a]].imm & maskOf(test.type)
            var isBelow = isLeft
            let most    = isSigned ? maskOf(test.type) >> 1 : maskOf(test.type)
            if count >= most
            {
                return
            }

            if isEqual
            {
                // A quotient that rounds to zero comes from numbers of both signs.
                if isSigned or count != 0
                {
                    return
                }

                count   = 1
                isBelow = test.op == .Eq
            }
            else
            {
                if isSigned != (test.op == .LtS or test.op == .LeS)
                {
                    return
                }

                let isStrict = test.op == .LtU or test.op == .LtS
                count += isLeft != isStrict ? 1 : 0
            }

            if count == 0 or count > most / entry.divisor
            {
                return
            }

            if entry.isLost and .saved[entry.at] == NoValue
            {
                .saved[entry.at] = function.addValue(division.type)
            }

            .tests.add(LimitTest{at, entry.at, count * entry.divisor, isBelow})
            return
        }
    }

    mtd rewrite(function: *IrFunction)
        where ends .code
        where ends function.values
    {
        .code.clear()
        .code.reserve(function.code.count + .tests.count * 2)
        var next = 0_u64
        for ref block in function.blocks
        {
            let first = cast(u32, .code.count)
            for i in block.first until block.first + block.count
            {
                let inst = function.code[i]
                if .saved[i] != NoValue
                {
                    .code.add(IrInst{op: .Copy, type: inst.type, dst: .saved[i], a: inst.a, position: inst.position})
                }

                if next == .tests.count or .tests[next].at != i
                {
                    .code.add(inst)
                    continue
                }

                let test     = .tests[next]
                let division = ref function.code[test.from]
                let number   = .saved[test.from] == NoValue ? division.a : .saved[test.from]
                let isSigned = division.op == .DivS
                let limit    = function.addValue(inst.type)
                next += 1
                .code.add(IrInst{op: .Const, type: inst.type, dst: limit, imm: test.limit, position: inst.position})
                var changed = inst
                changed.op = test.isBelow ? (isSigned ? .LtS : .LtU) : isSigned ? .LeS : .LeU
                changed.a  = test.isBelow ? number : limit
                changed.b  = test.isBelow ? limit : number
                .code.add(changed)
            }

            deref block = IrBlock{first, cast(u32, .code.count) - first}
        }

        swap(ref function.code, ref .code)
    }
}
