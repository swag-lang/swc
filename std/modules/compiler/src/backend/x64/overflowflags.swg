#global #[Swag.StrictSafety]
#global internal
#global namespace X64

using Core

// Makes a test of overflow read what the operation itself told the processor.
//
// ```text
// r = a + b                       r = a + b
// f = (a ^ r) & (b ^ r) < 0       jump on overflow
// jump on f
// ```
//
// The tests of the sums, the differences and the products of 32 and 64 bits are written without the flags, with
// operations that every target has. An unsigned 16-bit sum by a constant can use its word carry too. This finds the tests
// again in front of a jump, once nothing else changes the instructions.
// The operation gets the form `Checked`, which keeps it from being written as an address. The comparison gets the
// form `Carry` or `Overflow`, and only reads the result so that the operation stays.
struct OverflowFlags
{
    private
    {
        #[Swag.View]
        target: maybe *Body
        first:  u32     // First instruction of the block
        inner:  [MaxInner] u32     // Instructions that only the test needs
        count:  u32
    }
}

// Holds an operand that is a constant or a value.
private struct Factor
{
    value: u32 = NoValue
    imm:   u64
}

private const MaxInner = 16_u32
private const MaxGap   = 32_u32     // Instructions between the operation and the jump

impl OverflowFlags
{
    mtd run(body: *Body)
        where .target keeps body
    {
        .target = body
        for block, index in body.blocks
        {
            if block.end == block.first
            {
                continue
            }

            let last = ref body.insts[block.end - 1]
            if last.op != .Branch or
               last.a == last.b or
               not (last.flags & .Fused) or
               last.form != .None
            {
                continue
            }

            let compare = ref body.insts[last.c]
            if compare.form != .None or
               compare.flags & (.MemA | .MemB) or
               compare.type != .I16 and
               compare.type != .I32 and
               compare.type != .I64 or
               last.c < block.first
            {
                continue
            }

            if compare.type != .I16 and .testNegation(cast(u32, index), last, compare)
            {
                continue
            }

            .first = block.first
            .count = 0
            if compare.type == .I16
            {
                discard .testSum(compare, last.c, block.end - 1)
                continue
            }

            if .testSum(compare, last.c, block.end - 1)
            {
                continue
            }

            .count = 0
            if .testSigns(compare, block.end - 1)
            {
                continue
            }

            .count = 0
            if .testNarrowProduct(compare, block.end - 1)
            {
                continue
            }

            .count = 0
            discard .testWideProduct(compare, block.end - 1)
        }
    }
}

private impl OverflowFlags
{
    #[Swag.Inline]
    mtd const body()->*Body => unwrap .target

    // Negating the minimum signed integer sets overflow. The next block already
    // negates that same value, so do it once and branch on the flags.
    mtd testNegation(index: u32, branch, compare: *Inst)->bool
    {
        let body = .body()
        let from = body.blocks[index]
        if compare.op != .Eq or compare.dst == NoValue or branch.flags != .Fused or branch.c != from.end - 2 or branch.b != index + 1
        {
            return false
        }

        let into = body.blocks[branch.b]
        let stop = body.blocks[branch.a]
        if into.first != from.end or into.end <= into.first + 1 or into.predecessors != 1 or into.depth != from.depth or
           stop.end != stop.first + 1 or body.insts[stop.first].op != .Trap or body.insts[stop.first].imm != cast(u8, IrTrap.Overflow)
        {
            return false
        }

        var neg = body.insts[into.first]
        if neg.op != .Neg or neg.type != compare.type or neg.form != .None or neg.flags != .Zero
        {
            return false
        }

        let a = compare.a
        let b = compare.flags & .ImmB ? NoValue : compare.b
        if a != neg.a
        {
            return false
        }

        let minimum = (maskOf(neg.type) >> 1) + 1
        var bits     = compare.imm
        if (b != NoValue and not body.constantOf(b, ref bits)) or zeroExtend(neg.type, bits) != minimum
        {
            return false
        }

        // The layout still has a single route into the negation.
        for ref other, i in body.blocks where i != index and other.end != other.first
        {
            let end = ref body.insts[other.end - 1]
            if end.op == .Jump and end.form == .Table
            {
                return false
            }

            if end.op == .Jump and end.a == branch.b or end.op == .Branch and (end.a == branch.b or end.b == branch.b)
            {
                return false
            }
        }

        let at     = branch.c
        let result = neg.dst
        var test   = deref compare
        var jump   = deref branch
        neg.form   = .Checked
        test.op    = .Ne
        test.form  = .Overflow
        test.flags = .Fused
        test.a     = result
        test.b     = NoValue
        test.imm   = 0
        jump.c     = at + 1
        body.values[result].uses += 1
        if body.values[result].lastDef == into.first + 1
        {
            body.values[result].lastDef = at + 1
        }

        body.values[test.dst].lastDef = at + 2
        body.release(a)
        if b != NoValue
        {
            body.release(b)
        }

        body.insts[at]              = neg
        body.insts[at + 1]          = test
        body.insts[at + 2]          = jump
        body.blocks[index].end    += 1
        body.blocks[index + 1].first += 1
        return true
    }

    // Finds a sum compared with one of its terms, or the terms of a difference of unsigned numbers.
    mtd testSum(compare: *Inst, at, jump: u32)->bool
    {
        if compare.op != .LtU and compare.op != .LtS or compare.flags & .ImmB
        {
            return false
        }

        let isSigned  = compare.op == .LtS
        let isSwapped = compare.flags & .Swapped != .Zero
        let less      = isSwapped ? compare.b : compare.a
        let more      = isSwapped ? compare.a : compare.b
        for result in [less, more]
        {
            let sum = .blockDef(result)
            if not sum or not isPlain(sum) or sum.type != compare.type or sum.op != .Add
            {
                continue
            }

            // Only an unsigned sum by a constant has a narrow checked encoding.
            if compare.type == .I16 and (isSigned or not (sum.flags & .ImmB))
            {
                continue
            }

            let from  = .body().indexOf(sum)
            let other = result == less ? more : less
            if sum.flags & .ImmB
            {
                // A signed result moves the way that the sign of the constant tells.
                let falls = signExtend(sum.type, sum.imm) < 0
                let isOne = isSigned ? (result == more) == falls : result == less
                if isOne and other == sum.a and .isSame(other, from, at)
                {
                    return .change(compare, sum, jump, isSigned)
                }
            }
            else if not isSigned and
                    result == less and
                    (other == sum.a or other == sum.b) and
                    .isSame(other, from, at)
            {
                return .change(compare, sum, jump, false)
            }
        }

        return compare.type != .I16 and not isSigned and .testDifference(compare, less, more, at, jump)
    }

    mtd testDifference(compare: *Inst, less, more, at, jump: u32)->bool
    {
        let body = .body()
        for i in 1 until Math.min(MaxGap, jump - .first + 1)
        {
            let inst = ref body.insts[jump - i]
            if inst.op == .Sub and
               inst.type == compare.type and
               isPlain(inst) and
               inst.flags == .Zero and
               inst.a == less and
               inst.b == more
            {
                return .isSame(less, jump - i, at) and
                       .isSame(more, jump - i, at) and
                       .change(compare, inst, jump, false)
            }

            if not body.keepsFlags(inst)
            {
                break
            }
        }

        return false
    }

    // Finds `(a ^ r) & (b ^ r) < 0` for a sum, and `(a ^ b) & (a ^ r) < 0` for a difference.
    mtd testSigns(compare: *Inst, jump: u32)->bool
    {
        if compare.op != .LtS or
           compare.flags & (.ImmB | .Swapped) != .ImmB or
           zeroExtend(compare.type, compare.imm)
        {
            return false
        }

        let both = .onlyUse(compare.a)
        if not both or
           both.op != .And or
           both.type != compare.type or
           not isPlain(both) or
           both.flags != .Zero
        {
            return false
        }

        let first  = .plainDef(both.a, .Xor)
        let second = .plainDef(both.b, .Xor)
        if not first or not second
        {
            return false
        }

        for result in [first.a, first.b, second.a, second.b]
        {
            let from = .resultAt(result, jump)
            if from == NoValue or (.body().values[result].defs != 1 and (from >= .body().indexOf(first) or from >= .body().indexOf(second)))
            {
                continue
            }

            let def = ref .body().insts[from]
            if not isPlain(def) or def.type != compare.type or def.op != .Add and def.op != .Sub
            {
                continue
            }

            let a      = Factor{def.a}
            let b      = .second(def)
            let r      = Factor{result}
            let isSum  = def.op == .Add
            let pairs: [2] struct {x, y: Factor} = [isSum ? {a, r} : {a, b}, isSum ? {b, r} : {a, r}]
            let isMade = .isPair(first, pairs[0].x, pairs[0].y) and .isPair(second, pairs[1].x, pairs[1].y) or .isPair(second, pairs[0].x, pairs[0].y) and .isPair(first, pairs[1].x, pairs[1].y)
            if not isMade
            {
                continue
            }

            if .isSame(def.a, from, .body().indexOf(first)) and
               .isSame(def.a, from, .body().indexOf(second)) and
               .isSame(b.value, from, .body().indexOf(first)) and
               .isSame(b.value, from, .body().indexOf(second))
            {
                .addInner(compare.a)
                .addInner(both.a)
                .addInner(both.b)
                return .change(compare, def, jump, true, from)
            }
        }

        return false
    }

    // A rotated loop can write the same result on entry and on the back edge. Only the last
    // write in the block can supply both sign tests and the branch.
    mtd resultAt(value, jump: u32)->u32
    {
        if value == NoValue
        {
            return NoValue
        }

        let body = .body()
        if body.values[value].defs == 1
        {
            return .blockDef(value) ? body.values[value].lastDef - 1 : NoValue
        }

        var i = jump
        while i > .first and jump - i < MaxGap
        {
            i -= 1
            if body.insts[i].dst == value and body.insts[i].op != .Nop
            {
                return i
            }
        }

        return NoValue
    }

    // A small unsigned sample plus a bias can also fit in a signed word over its whole range.
    mtd signedFactor(value, low: u32)->maybe *Inst
    {
        let body = .body()
        let def  = body.onlyDef(value)
        if def and
           def.op == .Add and
           def.flags == .ImmB and
           def.form == .None and
           body.values[value].uses == 1
        {
            let from = .plainDef(def.a, .ExtendU)
            if from and body.values[def.a].uses == 1
            {
                let type = body.values[from.a].type
                let bias = cast #bit(s64, def.imm)
                if (type == .I8 or type == .I16) and
                   bias >= Swag.S32.Min and
                   bias <= cast(s64, Swag.S32.Max) - cast(s64, maskOf(type))
                {
                    return def
                }
            }

            return null
        }

        if not def or def.op != .ExtendS or def.form != .None or body.values[def.a].type != .I32
        {
            return null
        }

        if def.flags == .MemA
        {
            return body.values[value].uses == 1 ? def : null
        }

        return isPlain(def) and .isSame(def.a, .body().indexOf(def), low) ? def : null
    }

    mtd takeFactor(def: *Inst)->u32
    {
        if def.op == .Add
        {
            let body = .body()
            body.onlyDef(def.a)!.type = .I32
            body.values[def.a].type   = .I32
            def.type                  = .I32
            body.values[def.dst].type = .I32
            return def.dst
        }

        if def.flags != .MemA
        {
            return def.a
        }

        def.op    = .Load
        def.flags = .Zero
        def.type  = .I32
        .body().values[def.dst].type = .I32
        return def.dst
    }

    // Finds the product of 64 bits of two signed numbers of 32 bits, which its low half has to give back.
    mtd testNarrowProduct(compare: *Inst, jump: u32)->bool
    {
        if not comparesWords(compare)
        {
            return false
        }

        let body = .body()
        for whole in [compare.a, compare.b]
        {
            let back    = .plainDef(whole == compare.a ? compare.b : compare.a, .ExtendS)
            let narrow  = back ? .plainDef(back.a, .Truncate) : null
            let product = .blockDef(whole)
            if not back or
               not narrow or
               not product or
               narrow.type != .I32 or
               narrow.a != whole or
               not isPlain(product) or
               body.values[whole].uses != 2
            {
                continue
            }

            let isShift = isSmallShift(product)
            if product.op != .Mul and not isShift
            {
                continue
            }

            // The operation goes where the low half is.
            let from  = .body().indexOf(product)
            let low   = .body().indexOf(narrow)
            let left  = .signedFactor(product.a, low)
            let right = product.flags & .ImmB ? null : .signedFactor(product.b, low)
            if low < from or not left or not (product.flags & .ImmB) and not right
            {
                continue
            }

            let imm = isShift ? 1_u64 << cast(u32, product.imm) : product.imm
            if product.flags & .ImmB and cast #bit(s64, imm) != signExtend(.I32, imm)
            {
                continue
            }

            .addInner(compare.a == whole ? compare.b : compare.a)
            if not .isReached(low, jump)
            {
                continue
            }

            // The new operands count before the old ones go.
            let a = .takeFactor(left)
            let b = right ? .takeFactor(right) : NoValue
            body.values[a].uses += 1
            if b != NoValue
            {
                body.values[b].uses += 1
            }

            narrow.op    = .Mul
            narrow.flags = product.flags & .ImmB
            narrow.imm   = product.flags & .ImmB ? imm : 0
            narrow.a     = a
            narrow.b     = b
            body.release(whole)
            return .change(compare, narrow, jump, true)
        }

        return false
    }

    // Finds the product of 64 bits whose high half has to repeat the sign of the low one.
    //
    // The high half is the one of unsigned numbers: `b` is taken from it when `a` is negative, then `a` when `b` is.
    mtd testWideProduct(compare: *Inst, jump: u32)->bool
    {
        if not comparesWords(compare)
        {
            return false
        }

        for whole in [compare.a, compare.b]
        {
            let other   = whole == compare.a ? compare.b : compare.a
            let sign    = .plainDef(other, .ShrS)
            let product = sign ? .blockDef(sign.a) : null
            if not sign or
               not product or
               sign.flags != .ImmB or
               sign.imm != 63 or
               not isPlain(product)
            {
                continue
            }

            let isShift = isSmallShift(product)
            if product.op != .Mul and not isShift
            {
                continue
            }

            let a = Factor{product.a}
            let b = isShift ? Factor{NoValue, 1_u64 << cast(u32, product.imm)} : .second(product)
            if not .isWholeOf(whole, a, b, .body().indexOf(product), jump)
            {
                continue
            }

            .addInner(other)
            if not .isReached(.body().indexOf(product), jump)
            {
                return false
            }

            if isShift
            {
                product.op  = .Mul
                product.imm = b.imm
            }

            return .change(compare, product, jump, true)
        }

        return false
    }

    // A rotated loop may define a factor separately on entry and on its back edge.
    // The high half and both sign corrections must read the same value as the low half.
    mtd readsFactor(factor: Factor, use: *const Inst, low, jump: u32)->bool
    {
        if factor.value == NoValue or .body().values[factor.value].defs == 1
        {
            return true
        }

        let at = .body().indexOf(use)
        return at < jump and .isSame(factor.value, low, at)
    }

    // Tells whether `name` is the high half of the product of two signed numbers.
    mtd isWholeOf(name: u32, a, b: Factor, low, jump: u32)->bool
    {
        var whole = name
        var taken = NoValue
        var left: [2] bool = [not isPositive(a), not isPositive(b)]
        .addInner(whole)
        for _ in 2
        {
            let step = .plainDef(whole, .Sub)
            if not step or step.flags & .ImmB
            {
                break
            }

            for side in 2_u32 where left[side]
            {
                if .isTakenWhen(step, side == 0 ? a : b, side == 0 ? b : a, low, jump)
                {
                    // A square can subtract the same correction twice.
                    // Both uses then disappear with the two subtractions.
                    .addInner(step.b, step.b == taken ? 2 : 1)
                    taken = step.b
                    .addInner(step.a)
                    left[side] = false
                    whole      = step.a
                    break
                }
            }
        }

        let high = .plainDef(whole, .MulHigh)
        return high != null and
               not left[0] and
               not left[1] and
               .isPair(high, a, b) and
               .readsFactor(a, high, low, jump) and
               .readsFactor(b, high, low, jump)
    }

    // Tells whether a name is `other` when `number` is negative, and zero when it is not.
    mtd isTakenWhen(step: *const Inst, number, other: Factor, low, jump: u32)->bool
    {
        let name = step.b
        if number.value == NoValue
        {
            return areSame(.factorOf(name), other) and .readsFactor(other, step, low, jump)
        }

        let both = .plainDef(name, .And)
        if not both
        {
            return false
        }

        for isSecond in [false, true]
        {
            let mask = isSecond ? .second(both).value : both.a
            let kept = isSecond ? .factorOf(both.a) : .second(both)
            let sign = mask != NoValue ? .plainDef(mask, .ShrS) : null
            if sign and
               sign.flags == .ImmB and
               sign.imm == 63 and
               sign.a == number.value and
               areSame(kept, other) and
               .readsFactor(number, sign, low, jump) and
               .readsFactor(other, both, low, jump)
            {
                .addInner(mask)
                return true
            }
        }

        return false
    }

    // Makes the comparison read the flags of `operation`, which the jump follows, and tells whether it can.
    mtd change(compare, operation: *Inst, jump: u32, isSigned: bool, at = NoValue)->bool
    {
        let body = .body()
        if not .isReached(at == NoValue ? .body().indexOf(operation) : at, jump)
        {
            return false
        }

        // The operation stays even when nothing else reads its result.
        let result = operation.dst
        let a      = compare.a
        let b      = compare.flags & .ImmB ? NoValue : compare.b
        body.values[result].uses += 1
        operation.form = .Checked
        compare.form   = isSigned ? .Overflow : .Carry
        compare.op     = compare.op == .Eq ? .Eq : .Ne
        compare.type   = operation.type
        compare.flags  = .Fused
        compare.a      = result
        compare.b      = NoValue
        compare.imm    = 0
        body.release(a)
        if b != NoValue
        {
            body.release(b)
        }

        body.foldCheckedLoad(operation, .first)
        return true
    }

    // Tells whether the flags that the instruction at `from` leaves are still there at `jump`, once what only the
    // test needs is gone.
    mtd isReached(from, jump: u32)->bool
    {
        if from < .first or from >= jump or jump - from > MaxGap
        {
            return false
        }

        let body = .body()
        for i in from + 1 until jump
        {
            var isInner = false
            for k in .count where .inner[k] == i
            {
                isInner = true
                break
            }

            if not isInner and not body.keepsFlags(ref body.insts[i])
            {
                return false
            }
        }

        return true
    }

    // Records the instruction that computes `value` when what is already recorded is all that reads it.
    mtd addInner(value: u32, uses = 1_u32)
    {
        let body = .body()
        if .count < MaxInner and body.values[value].uses == uses and body.onlyDef(value)
        {
            .inner[.count] = body.values[value].lastDef - 1
            .count         += 1
        }
    }

    // Tells whether two values of 64 bits are the same.
    func comparesWords(inst: *const Inst)->bool => (inst.op == .Ne or inst.op == .Eq) and inst.type == .I64 and not (inst.flags & .ImmB)

    // Tells whether a shift is a product by a power of two that a signed number of 32 bits holds.
    func isSmallShift(inst: *const Inst)->bool => inst.op == .Shl and inst.flags == .ImmB and inst.imm < 31

    func isPlain(inst: *const Inst)->bool   => inst.form == .None and not (inst.flags & ~InstFlags.ImmB) and inst.dst != NoValue
    func isPositive(factor: Factor)->bool   => factor.value == NoValue and cast #bit(s64, factor.imm) >= 0
    func areSame(left, right: Factor)->bool => left.value == right.value and (left.value != NoValue or left.imm == right.imm)
    mtd second(inst: *const Inst)->Factor   => inst.flags & .ImmB ? Factor{NoValue, inst.imm} : .factorOf(inst.b)

    mtd factorOf(value: u32)->Factor
    {
        var bits: u64
        return .body().constantOf(value, ref bits) ? Factor{NoValue, bits} : Factor{value}
    }

    // Tells whether `inst` works on two factors, in either order.
    mtd isPair(inst: *const Inst, x, y: Factor)->bool
    {
        let a = .factorOf(inst.a)
        let b = .second(inst)
        return areSame(a, x) and areSame(b, y) or areSame(a, y) and areSame(b, x)
    }

    // Returns the instruction of the block that computes `value`, if it is the only one.
    mtd blockDef(value: u32)->maybe *Inst
    {
        if value == NoValue
        {
            return null
        }

        let def = .body().onlyDef(value)
        return def and .body().values[value].lastDef > .first ? def : null
    }

    // Returns the only instruction that computes `value` when it is a plain one that does `op`.
    mtd plainDef(value: u32, op: IrOp)->maybe *Inst
    {
        let def = value == NoValue ? null : .body().onlyDef(value)
        return def and def.op == op and isPlain(def) ? def : null
    }

    mtd onlyUse(value: u32)->maybe *Inst => .body().values[value].uses == 1 ? .blockDef(value) : null

    // Tells whether `value` holds the same at two instructions, whichever comes first.
    mtd isSame(value, left, right: u32)->bool
    {
        let body = .body()
        if value == NoValue or body.values[value].defs == 1
        {
            return true
        }

        let from = Math.min(left, right)
        if from < .first
        {
            return false
        }

        for i in from until Math.max(left, right) where body.insts[i].dst == value
        {
            return false
        }

        return true
    }
}
