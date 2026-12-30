#global internal

using Core

// Makes the turns of a short loop wait less for each other.
//
// ```text
// t = h + mix(e) + keys[i] + w[i]         t = h + keys[i] + w[i] + mix(e)
// e = d + t                               e = d + t
// ```
//
// The result of an addition of integers does not depend on the order of its terms. The processor runs several turns at
// once, and each one only needs `e` from the turn before: what depends on it is added last. This is only done in a loop
// of one block, when a turn can then start sooner after another one.
//
// ```text
// t = (a < b ? a : b) + 1                 t = a < b ? a + 1 : b + 1
// ```
//
// In the same way, what is added to a choice is added to both values while they are compared.
struct ChainShortener
{
    private
    {
        homes:   Array!{u32}     // Instruction that writes each value, `NoValue` for none, or `Several`
        uses:    Array!{u32}
        times:   Array!{u64}            // When each value is ready, in cycles
        starts:  Array!{ChainStart}     // Of each instruction, at the last turn
        isInner: Array!{bool}           // Instructions of the block that another one of a chain replaces
        terms:   Array!{ChainTerm}
        code:    Array!{IrInst}     // New instructions of the block
        added:   Array!{IrInst}
        all:     Array!{IrInst}
    }
}

// Tells when the two operands of an instruction are ready.
private struct ChainStart
{
    a, b: u64
}

private struct ChainTerm
{
    value: u32
    time:  u64
}

private const MaxBlock = 512_u32
private const MaxTerms = 16_u64

impl ChainShortener
{
    // Changes the loops of `function`, and tells whether there was one.
    mtd run(function: *IrFunction)->bool
        where .all keeps function
        where function.code keeps me
        where ends .added
        where ends .all
        where ends .code
        where ends .homes
        where ends .isInner
        where ends .starts
        where ends .terms
        where ends .times
        where ends .uses
        where ends function.values
        where ends function.code
    {
        var isReady, isChanged: bool
        for i in cast(u32, function.blocks.count) where isShortLoop(function, i)
        {
            if not isReady
            {
                isReady = true
                .describe(function)
            }

            if .shorten(function, function.blocks[i])
            {
                .replace(function, i)
                .describe(function)
                isChanged = true
            }

            while .addFirst(function, function.blocks[i])
            {
                .replace(function, i)
                .describe(function)
                isChanged = true
            }
        }

        isChanged = .spread(function) or isChanged
        return .joinTests(function) or isChanged
    }
}

private impl ChainShortener
{
    // Each step extends a bit set by one position through a mask:
    // x |= (x << n) & m. After the first step, extending by two through
    // m & (m << n) gives the same set as two more single steps.
    mtd spread(f: *IrFunction)->bool
    {
        var ready, changed: bool
        for block in f.blocks where block.count >= 16
        {
            for at in block.first + 14 until block.first + block.count - 1
            {
                if f.code[at].op != .Or or
                   f.code[at - 1].op != .And or
                   (f.code[at - 2].op != .Shl and f.code[at - 2].op != .ShrU)
                {
                    continue
                }

                if not ready
                {
                    .describe(f)
                    ready = true
                }

                changed = .spreadFive(f, block.first, at) or changed
            }
        }

        return changed
    }

    mtd spreadFive(f: *IrFunction, first, last: u32)->bool
    {
        let code  = f.code.storage()
        let shift = code[last - 2]
        let mask  = code[last - 1].a
        let type  = shift.type
        let count = .homes[shift.b]
        if (type != .I32 and type != .I64) or
           count >= Several or
           code[count].op != .Const or
           code[count].type != type or
           not code[count].imm or
           code[count].imm >= sizeOf(type) * 4
        {
            return false
        }

        var steps: [5] u32
        var at = last
        for i in 5
        {
            if at >= Several or at < first + 2 or at > last
            {
                return false
            }

            let a = code[at - 2]
            let b = code[at - 1]
            let c = code[at]
            if a.op != shift.op or
               a.type != type or
               a.b != shift.b or
               b.op != .And or
               b.type != type or
               b.a != mask or
               b.b != a.dst or
               c.op != .Or or
               c.type != type or
               c.a != a.a or
               c.b != b.dst or
               .homes[a.dst] != at - 2 or
               .homes[b.dst] != at - 1 or
               .homes[c.dst] != at or
               .uses[a.dst] != 1 or
               .uses[b.dst] != 1 or
               (i & 1 and .uses[c.dst] != 2)
            {
                return false
            }

            steps[4 - i] = at
            if i != 4
            {
                let previous = .homes[a.a]
                if previous >= at - 2
                {
                    return false
                }

                at = previous
            }
        }

        for i in steps[0] - 1 until last
        {
            if writesValue(ref f.code[i]) and code[i].dst == mask
            {
                return false
            }
        }

        // Reuse the second step for the double mask and the shift count.
        // Steps three and five now cover two positions each. Step four dies.
        let second = steps[1]
        let stride = code[second].dst
        let both   = code[second - 1].dst
        f.code[second - 2].a = mask
        f.code[second]       = IrInst{.Const, type, stride, NoValue, NoValue, code[second].position, imm: code[count].imm * 2}
        for i in [2, 4]
        {
            let end   = steps[i]
            let input = code[steps[i - 2]].dst
            f.code[end - 2].a = input
            f.code[end - 2].b = stride
            f.code[end - 1].a = both
            f.code[end].a     = input
        }

        return true
    }

    // Tells whether block `index` is a whole loop, with a chain that is worth a look.
    func isShortLoop(function: *const IrFunction, index: u32)->bool
    {
        let block = function.blocks[index]
        let last  = ref function.code[block.first + block.count - 1]
        if last.op != .Branch or (last.a != index and last.b != index) or block.count > MaxBlock
        {
            return false
        }

        var links      = 0_u32
        var hasProduct = false
        for ref inst in function.code[block.first until block.first + block.count]
        {
            links      += isLink(inst) ? 1 : 0
            hasProduct = hasProduct or inst.op == .Mul
            if traitsOf(inst.op) & .ReadsList
            {
                return false
            }
        }

        return links > 2 or links == 2 and hasProduct
    }

    // Tells whether `inst` gives the same result whatever the order of the operations of its kind around it.
    func isLink(inst: *const IrInst)->bool
    {
        return (inst.type == .I32 or inst.type == .I64) and (inst.op == .Add or inst.op == .Xor or inst.op == .And or inst.op == .Or)
    }

    mtd describe(function: *IrFunction)
    {
        reset(ref .homes, function.values.count, NoValue)
        reset(ref .uses, function.values.count, 0_u32)
        reset(ref .times, function.values.count, 0_u64)
        for i in function.paramCount
        {
            .homes[i] = Several
        }

        // One written several times has no home.
        for ref inst, i in function.code
        {
            visitReads(function, inst)
            {
                .uses[deref operand] += 1
            }

            if writesValue(inst)
            {
                .homes[inst.dst] = .homes[inst.dst] == NoValue ? cast(u32, i) : Several
            }
        }
    }

    // Returns whether the new code grows less than `before`. Otherwise, forgets the values after the first `count` ones.
    mtd isSooner(function: *IrFunction, before, count: u64)->bool
    {
        .times.resize(function.values.count)
        if .growthOf(function, .code.toSlice()) < before
        {
            return true
        }

        function.values.resize(count)
        return false
    }

    // Writes in `code` a shorter form of `block`. Returns false when there is none.
    mtd shorten(function: *IrFunction, block: IrBlock)->bool
    {
        let before = .growthOf(function, function.code[block.first until block.first + block.count])
        let count  = function.values.count
        reset(ref .isInner, block.count, false)

        // The end of a chain comes last. The new code is made in reverse.
        .code.clear()
        var isChanged = false
        var at        = block.first + block.count
        while at > block.first
        {
            at -= 1
            if .isInner[at - block.first]
            {
                continue
            }

            let inst = function.code[at]
            if isLink(ref inst)
            {
                if inst.op == .Add and .splitProduct(function, block.first, at)
                {
                    isChanged = true
                    continue
                }

                .terms.clear()
                .findTerms(function, block.first, at, at)
                if .terms.count > 2
                {
                    isChanged = true
                    .join(function, ref inst)
                    continue
                }
            }

            .code.add(inst)
        }

        if not isChanged
        {
            return false
        }

        .added.clear()
        while .code.count
        {
            .added.add(.code.popBack())
        }

        swap(ref .code, ref .added)
        return .isSooner(function, before, count)
    }

    // The shift of h and the difference x - h can start together in h * (2^k - 1) + x.
    // The same holds for a sum with 2^k + 1. Both computations wrap at the original width.
    mtd splitProduct(function: *IrFunction, first, at: u32)->bool
    {
        let sum = function.code[at]
        for isLeft in [true, false]
        {
            let value = isLeft ? sum.a : sum.b
            let home  = .homes[value]
            if home < first or home >= at or .uses[value] != 1
            {
                continue
            }

            // The unroller can advance a sequence by several turns at once when both terms are constants.
            let term    = isLeft ? sum.b : sum.a
            let product = function.code[home]
            if product.op != .Mul or .isConstant(function, term)
            {
                continue
            }

            let onRight = .isConstant(function, product.b)
            if not onRight and not .isConstant(function, product.a)
            {
                continue
            }

            // Three, five and nine already take one instruction. The shift must fit the width.
            let factor = function.code[.homes[onRight ? product.b : product.a]].imm
            let limit  = sum.type == .I32 ? 1_u64 << 31 : 1_u64 << 63
            if factor <= 5 or factor == 9 or factor > limit + 1
            {
                continue
            }

            let above = Math.isPowerOf2(factor - 1)
            if (not above and not Math.isPowerOf2(factor + 1)) or not .isKept(function, home, at)
            {
                continue
            }

            let input  = onRight ? product.a : product.b
            let shift  = Math.trailingZeros(above ? factor - 1 : factor + 1)
            let amount = function.addValue(sum.type)
            let other  = function.addValue(sum.type)
            .code.add(IrInst{.Add, sum.type, sum.dst, value, other, sum.position})
            .code.add(IrInst{above ? IrOp.Add : .Sub, sum.type, other, term, input, sum.position})
            .code.add(IrInst{.Shl, sum.type, value, input, amount, product.position})
            .code.add(IrInst{.Const, sum.type, amount, position: product.position, imm: shift})
            .isInner[home - first] = true
            return true
        }

        return false
    }

    // Writes in `code` the block with one constant added before a choice instead of after. Returns false when no turn starts
    // sooner this way.
    mtd addFirst(function: *IrFunction, block: IrBlock)->bool
    {
        let before = .growthOf(function, function.code[block.first until block.first + block.count])
        for at in block.first until block.first + block.count
        {
            let sum  = function.code[at]
            let home = sum.op == .Add and isLink(ref sum) ? .homes[sum.a] : NoValue
            if home == NoValue or
               home == Several or
               home < block.first or
               home >= at or
               .uses[sum.a] != 1 or
               function.code[home].op != .Select or
               not .isConstant(function, sum.b) or
               not .isKept(function, home, at)
            {
                continue
            }

            let count  = function.values.count
            let choice = function.code[home]
            let yes    = function.addValue(sum.type)
            let no     = function.addValue(sum.type)
            .code.clear()
            .code.add(rangeOf(ref function.code, block.first, home - block.first))
            .code.add(rangeOf(ref function.code, home + 1, at - home - 1))
            .code.add(IrInst{.Add, sum.type, yes, choice.a, sum.b, sum.position})
            .code.add(IrInst{.Add, sum.type, no, choice.b, sum.b, sum.position})
            .code.add(IrInst{.Select, sum.type, sum.dst, yes, no, choice.position, imm: choice.imm})
            .code.add(function.code[at + 1 until block.first + block.count])
            if .isSooner(function, before, count)
            {
                return true
            }
        }

        return false
    }

    mtd isConstant(function: *const IrFunction, value: u32)->bool
    {
        let home = .homes[value]
        return home != NoValue and home != Several and function.code[home].op == .Const
    }

    // Tells whether what the instruction at `home` reads is the same at `at`.
    mtd isKept(function: *IrFunction, home, at: u32)->bool
    {
        for i in home + 1 until at where writesValue(ref function.code[i])
        {
            var isRead = false
            visitReads(function, ref function.code[home])
            {
                isRead = isRead or deref operand == function.code[i].dst
            }

            if isRead
            {
                return false
            }
        }

        return true
    }

    // Finds what the chain that ends at `at` joins, from the operands of instruction `from`.
    mtd findTerms(function: *const IrFunction, first, at, from: u32)
    {
        let inst  = ref function.code[from]
        let start = .starts[from - first]
        for value, side in [inst.a, inst.b]
        {
            let home = .homes[value]
            if home != NoValue and
               home != Several and
               home >= first and
               home < at and
               .uses[value] == 1 and
               .terms.count < MaxTerms and
               .isSame(function, inst, home, at)
            {
                .isInner[home - first] = true
                .findTerms(function, first, at, home)
                continue
            }

            .terms.add(ChainTerm{value, side ? start.b : start.a})
        }
    }

    // Tells whether the instruction at `home` belongs to the chain of `inst`, and could be at `at`.
    mtd isSame(function: *const IrFunction, inst: *const IrInst, home, at: u32)->bool
    {
        let inner = ref function.code[home]
        if inner.op != inst.op or inner.type != inst.type
        {
            return false
        }

        for i in home + 1 until at where writesValue(ref function.code[i])
        {
            let dst = function.code[i].dst
            if dst == inner.a or dst == inner.b
            {
                return false
            }
        }

        return true
    }

    // Writes the operations that join the terms, those that are ready first before the others.
    mtd join(function: *IrFunction, inst: *const IrInst)
    {
        .added.clear()
        while .terms.count > 1
        {
            let one   = .takeFirst()
            let other = .takeFirst()
            let isEnd = .terms.isEmpty()
            var link  = deref inst
            link.a   = one.value
            link.b   = other.value
            link.dst = isEnd ? inst.dst : function.addValue(inst.type)
            .added.add(link)
            if isEnd
            {
                break
            }

            .terms.add(ChainTerm{link.dst, Math.max(one.time, other.time) + 1})
        }

        while .added.count
        {
            .code.add(.added.popBack())
        }
    }

    // Takes the term that is ready first.
    mtd takeFirst()->ChainTerm
    {
        var best = 0_u64
        for term, i in .terms where term.time < .terms[best].time
        {
            best = i
        }

        let result = .terms[best]
        .terms.removeAtOrdered(best)
        return result
    }

    // Returns how many cycles some turns of the loop take, when each operation starts as soon as it can.
    mtd growthOf(function: *IrFunction, code: [..] IrInst)->u64
    {
        const Warmup = 8
        const Turns  = 8
        .times.fill(0)
        .starts.clear()
        .starts.resize(code.count)
        var start = 0_u64
        var end   = 0_u64
        for turn in Warmup + Turns
        {
            start = turn == Warmup ? end : start
            for ref inst, i in code
            {
                var time = 0_u64
                if isLink(inst)
                {
                    .starts[i] = ChainStart{.times[inst.a], .times[inst.b]}
                }

                visitReads(function, inst)
                {
                    time = Math.max(time, .times[deref operand])
                }

                time += latencyOf(inst)
                end  = Math.max(end, time)
                if writesValue(inst)
                {
                    .times[inst.dst] = time
                }
            }
        }

        return end - start
    }

    // Returns the cycles that an operation takes, more or less.
    func latencyOf(inst: *const IrInst)->u64
    {
        switch inst.op
        {
        case .Copy, .Const, .ExtendU, .Truncate, .BitCast: return 0
        case .Mul, .MulHigh:                               return 3
        case .Load:                                        return 5
        case .AddF, .SubF, .MulF, .MulAddF:                return 4
        case .DivS, .DivU, .RemS, .RemU, .DivF, .SqrtF:    return 15
        default:                                           return 1
        }
    }

    // Puts `code` in place of block `index`.
    mtd replace(function: *IrFunction, index: u32)
    {
        .all.clear()
        for ref block, i in function.blocks
        {
            let first = cast(u32, .all.count)
            if i == index
            {
                .all.add(.code.toSlice())
            }
            else
            {
                .all.add(function.code[block.first until block.first + block.count])
            }

            deref block = IrBlock{first, cast(u32, .all.count) - first}
        }

        swap(ref function.code, ref .all)
    }
}

private const Several = NoValue - 1     // Home of a value that is written more than once

private impl ChainShortener
{
    // Test two independent pairs by gathering their differing bits. One
    // comparison of the union with zero replaces two boolean results.
    mtd joinTests(f: *IrFunction)->bool
    {
        var ready = false
        for block, index in f.blocks where block.count >= 4
        {
            if isSingleBlockLoop(f, block, index)
            {
                continue
            }

            for at in block.first + 2 until block.first + block.count - 1
            {
                if not isPair(f, at)
                {
                    continue
                }

                if not ready
                {
                    .describe(f)
                    ready = true
                }

                if .ownsPair(f, at)
                {
                    .combineTests(f)
                    return true
                }
            }
        }

        return false
    }

    // In a straight-line loop the vectorizer can use the lane masks
    // directly. Do not trade them for a pair of full-width XORs.
    func isSingleBlockLoop(f: *const IrFunction, block: IrBlock, index: u64)->bool
    {
        let term = f.code[block.first + block.count - 1]
        return term.op == .Branch and (term.a == index or term.b == index)
    }

    func isPair(f: *const IrFunction, at: u32)->bool
    {
        let join = f.code[at]
        if join.type != .I8 or (join.op != .Or and join.op != .And)
        {
            return false
        }

        let a  = f.code[at - 2]
        let b  = f.code[at - 1]
        let op = join.op == .Or ? IrOp.Ne : IrOp.Eq
        return (a.type == .I32 or a.type == .I64) and
               a.type == b.type and
               a.op == op and
               b.op == op and
               a.a != b.a and
               a.a != b.b and
               a.b != b.a and
               a.b != b.b and
               ((join.a == a.dst and join.b == b.dst) or (join.b == a.dst and join.a == b.dst))
    }

    mtd ownsPair(f: *const IrFunction, at: u32)->bool
    {
        let a = f.code[at - 2]
        let b = f.code[at - 1]
        if .homes[a.dst] != at - 2 or .homes[b.dst] != at - 1 or .uses[a.dst] != 1 or .uses[b.dst] != 1
        {
            return false
        }

        // Keep comparisons against immediate operands available for
        // predicates such as the two limits of a signed division.
        for value in [a.a, a.b, b.a, b.b]
        {
            let home = .homes[value]
            if home < f.code.count and f.code[home].op == .Const
            {
                return false
            }
        }

        return true
    }

    mtd combineTests(f: *IrFunction)
    {
        .all.clear()
        rewriteBlocks(f, ref .all)
        {
            let scalar = not isSingleBlockLoop(f, deref block, index)
            var at     = block.first
            let end    = at + block.count
            while at < end
            {
                if scalar and end - at >= 4 and isPair(f, at + 2) and .ownsPair(f, at + 2)
                {
                    var a    = f.code[at]
                    var b    = f.code[at + 1]
                    let join = f.code[at + 2]
                    let op   = a.op
                    a.op = .Xor
                    b.op = .Xor
                    let left  = f.compute(ref .all, a)
                    let right = f.compute(ref .all, b)
                    let bits  = f.compute(ref .all, IrInst{op: .Or, type: a.type, a: left, b: right, position: join.position})
                    let zero  = f.constant(ref .all, a.type, 0, join.position)
                    .all.add(IrInst{op: op, type: a.type, dst: join.dst, a: bits, b: zero, position: join.position})
                    at += 3
                }
                else
                {
                    .all.add(f.code[at])
                    at += 1
                }
            }
        }
    }
}
