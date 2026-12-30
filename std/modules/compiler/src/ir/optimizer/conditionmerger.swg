#global internal

using Core

// Replaces several tests of one integer against constants by a single one.
//
// `c >= 'a' and c <= 'z'` runs as `c - 'a' <= 25`, and `c == ' ' or c == '\t' or c == '\n'` looks up a
// bit of a constant. The tests can be jumps from a block to the next, or truth values combined by
// selections. Each one is known by the set of integers for which it holds.
struct ConditionMerger
{
    private
    {
        definitions: maybe *Definitions
        sets:        Array!{ValueSet}
        setOf:       Array!{u32}      // Set of each truth value, or `NoValue`
        isMerged:    Array!{bool}     // The truth values to compute again from their set
        reads:       Array!{u32}      // Number of reads of each value
        plans:       Array!{BranchPlan}
        planOf:      Array!{u32}     // Plan of each block that branches elsewhere, or `NoValue`
        inside:      Array!{u32}     // First block of the last region that holds each block
        exits:       [MaxExits + 1] RegionExit
        exitCount:   u32
        code:        Array!{IrInst}
        blocks:      Array!{IrBlock}
    }
}

private const MaxRanges = 8_u32
private const MaxExits  = 4_u32
private const MaxRegion = 16_u32     // Blocks

// Holds the integers from `first` to `last`, both included, taken as unsigned.
private struct ValueRange
{
    first: u64
    last:  u64
}

// Holds the integers for which a truth value is one. The ranges are in order and do not touch.
private struct ValueSet
{
    ranges: [MaxRanges] ValueRange
    count:  u32
    value:  u32     // The integer that is tested, or `NoValue` when the truth value is constant
    type:   IrType
    tests:  u32     // Number of comparisons it comes from
}

// Holds one way out of a region: the block it leads to, and the integers that take it.
private struct RegionExit
{
    block: u32
    set:   ValueSet
}

private struct BranchPlan
{
    set: ValueSet
    yes: u32
    no:  u32
}

// Names the ways to test a set with a few instructions.
private enum TestForm: u8
{
    None
    Constant
    Range      // `value - first <= last - first`
    Masked     // The same, once the bit that separates two ranges is cleared
    Bits       // Reads a bit of a constant
}

// Holds a way to test a set, or its complement when `isInverted` is set.
private struct SetTest
{
    form:       TestForm
    isInverted: bool
    first:      u64
    last:       u64
    mask:       u64     // The bits kept by `Masked`, and the ones looked up by `Bits`
}

impl ConditionMerger
{
    // Merges the tests of `function`, and tells whether there were some. `graph` must be built.
    // The blocks that nothing reaches any more stay.
    mtd run(function: *IrFunction, graph: *FlowGraph)->bool
    {
        if not hasSeveralTests(function)
        {
            return false
        }

        .definitions = graph.describeValues(function)
        var found = .findSets(function, graph)
        if not .sets.count
        {
            return false
        }

        .countReads(function)
        reset(ref .planOf, function.blocks.count, NoValue)
        reset(ref .inside, function.blocks.count, NoValue)
        .plans.clear()
        for block in graph.order where .inside[block] == NoValue
        {
            if .mergeBranches(function, graph, block)
            {
                found = true
            }
        }

        if found
        {
            .rebuild(function)
        }

        return found
    }

    // Tells whether `function` compares integers more than once.
    private func hasSeveralTests(function: *const IrFunction)->bool
    {
        var count = 0_u32
        for ref inst in function.code where isTest(inst.op)
        {
            count += 1
        }

        return count > 1
    }
}

private func isTest(op: IrOp)->bool => op >= .Eq and op <= .LeU

// Sets.
private impl ValueSet
{
    mtd add(first, last: u64)
    {
        .ranges[.count] = ValueRange{first, last}
        .count += 1
    }

    mtd const isFull()->bool => .count == 1 and .ranges[0].first == 0 and .ranges[0].last == maskOf(.type)

    // Returns the integers that are not in the set. There can be one range too many.
    mtd const complement(result: *ValueSet)->bool
    {
        deref result = ValueSet{value: .value, type: .type, tests: .tests}
        var next   = 0_u64
        var isOpen = true
        for range in .ranges[0 until .count]
        {
            if range.first > next
            {
                if result.count == MaxRanges
                {
                    return false
                }

                result.add(next, range.first - 1)
            }

            isOpen = range.last != maskOf(.type)
            next   = isOpen ? range.last + 1 : 0
        }

        if isOpen
        {
            if result.count == MaxRanges
            {
                return false
            }

            result.add(next, maskOf(.type))
        }

        return true
    }

    // Adds the integers of `other`, which tests the same value.
    mtd unite(other: *const ValueSet)->bool
    {
        var result = ValueSet{value: .value, type: .type, tests: .tests + other.tests}
        var i, k: u32
        while i < .count or k < other.count
        {
            let isMine = k == other.count or (i < .count and .ranges[i].first <= other.ranges[k].first)
            let range  = isMine ? .ranges[i] : other.ranges[k]
            if isMine
            {
                i += 1
            }
            else
            {
                k += 1
            }

            // Join the ranges that touch.
            if result.count
            {
                let last = ref result.ranges[result.count - 1]
                if range.first <= last.last or range.first == last.last + 1
                {
                    last.last = Swag.max(last.last, range.last)
                    continue
                }
            }

            if result.count == MaxRanges
            {
                return false
            }

            result.add(range.first, range.last)
        }

        deref me = result
        return true
    }

    // Keeps only the integers of `other`, which tests the same value.
    mtd intersect(other: *const ValueSet)->bool
    {
        var result = ValueSet{value: .value, type: .type, tests: .tests + other.tests}
        for a in .ranges[0 until .count]
        {
            for b in other.ranges[0 until other.count]
            {
                let first = Swag.max(a.first, b.first)
                let last  = Swag.min(a.last, b.last)
                if first > last
                {
                    continue
                }

                if result.count == MaxRanges
                {
                    return false
                }

                result.add(first, last)
            }
        }

        deref me = result
        return true
    }

    // Returns the best way to test the set, and nothing when keeping the comparisons is as good.
    mtd const chooseTest()->SetTest
    {
        if not .count or .isFull()
        {
            return SetTest{form: .Constant, isInverted: .count == 0}
        }

        var other: ValueSet
        let hasOther = .complement(ref other)
        if .count == 1
        {
            return SetTest{.Range, false, .ranges[0].first, .ranges[0].last, 0}
        }

        if hasOther and other.count == 1
        {
            return SetTest{.Range, true, other.ranges[0].first, other.ranges[0].last, 0}
        }

        for isInverted in [false, true] where not isInverted or hasOther
        {
            let set = isInverted ? ref other : me
            if set.count != 2
            {
                continue
            }

            // The upper range is the lower one with one more bit. It starts after the lower one ends.
            let low = set.ranges[0]
            let bit = set.ranges[1].first - low.first
            if Math.isPowerOf2(bit) and
               not (low.first & bit) and
               not (low.last & bit) and
               set.ranges[1].last == low.last + bit
            {
                return SetTest{.Masked, isInverted, low.first, low.last, maskOf(.type) & ~bit}
            }
        }

        // Looking up a bit is worth three comparisons.
        if .tests < 3
        {
            return SetTest{}
        }

        for isInverted in [false, true] where not isInverted or hasOther
        {
            let set  = isInverted ? ref other : me
            let last = set.ranges[set.count - 1].last
            var base = set.ranges[0].first
            if last - base >= 64
            {
                continue
            }

            if last < 64
            {
                base = 0
            }

            var result = SetTest{.Bits, isInverted, base, last, 0}
            for range in set.ranges[0 until set.count]
            {
                let size = range.last - range.first
                result.mask |= (Swag.U64.Max >> cast(u32, 63 - size)) << cast(u32, range.first - base)
            }

            return result
        }

        return SetTest{}
    }
}

// What each truth value tells.
private impl ConditionMerger
{
    // Finds the set of each truth value, and tells whether one is worth computing in another way.
    mtd findSets(function: *IrFunction, graph: *const FlowGraph)->bool
    {
        reset(ref .setOf, function.values.count, NoValue)
        reset(ref .isMerged, function.values.count, false)
        .sets.clear()
        var found = false
        for index in graph.order
        {
            let block = function.blocks[index]
            for at in block.first until block.first + block.count
            {
                let inst = ref function.code[at]
                if not writesValue(inst) or
                   function.values[inst.dst] != .I8 or
                   .definitions!.isVariable[inst.dst]
                {
                    continue
                }

                var set: ValueSet
                if not .findSet(function, inst, ref set)
                {
                    continue
                }

                .setOf[inst.dst] = cast(u32, .sets.count)
                .sets.add(set)
                if set.tests > 1 and not isTest(inst.op) and set.chooseTest().form != .None
                {
                    .isMerged[inst.dst] = true
                    found = true
                }
            }
        }

        return found
    }

    mtd findSet(function: *IrFunction, inst: *const IrInst, result: *ValueSet)->bool
    {
        switch inst.op
        {
        case .Copy:
            return .readSet(function, inst.a, result)

        case .Eq, .Ne:
            var bits: u64
            if inst.type == .I8 and
               .constantOf(function, inst.b, ref bits) and
               .setOf[inst.a] != NoValue and
               bits <= 1
            {
                // The opposite of a truth value, or the same.
                let source = ref .sets[.setOf[inst.a]]
                if (bits == 1) == (inst.op == .Eq)
                {
                    deref result = deref source
                    return true
                }

                return source.complement(result)
            }

            return .testSet(function, inst, result)

        case .LtS, .LeS, .LtU, .LeU:
            return .testSet(function, inst, result)

        case .And, .Or, .Select:
            var a, b: ValueSet
            if not .readSet(function, inst.a, ref a) or not .readSet(function, inst.b, ref b)
            {
                return false
            }

            if inst.op == .Select
            {
                var condition, opposite: ValueSet
                if not .readSet(function, cast(u32, inst.imm), ref condition) or
                   not condition.complement(ref opposite) or
                   not adopt(ref a, ref condition) or
                   not adopt(ref b, ref condition) or
                   not adopt(ref a, ref b)
                {
                    return false
                }

                opposite.tests = 0
                if not a.intersect(ref condition) or not b.intersect(ref opposite) or not a.unite(ref b)
                {
                    return false
                }

                deref result = a
                return true
            }

            if not adopt(ref a, ref b)
            {
                return false
            }

            let isDone = inst.op == .And ? a.intersect(ref b) : a.unite(ref b)
            deref result = a
            return isDone

        default:
            return false
        }
    }

    // Tells whether two sets test the same value. A constant tests any of them.
    func adopt(a, b: *ValueSet)->bool
    {
        func become(set: *ValueSet, model: *const ValueSet)
        {
            let isFull = set.count != 0
            deref set = ValueSet{value: model.value, type: model.type}
            if isFull
            {
                set.add(0, maskOf(model.type))
            }
        }

        if a.value == b.value
        {
            return true
        }

        if a.value == NoValue
        {
            become(a, b)
            return true
        }

        if b.value == NoValue
        {
            become(b, a)
            return true
        }

        return false
    }

    // Reads the set of the truth value `value`.
    mtd readSet(function: *IrFunction, value: u32, result: *ValueSet)->bool
    {
        var bits: u64
        if .constantOf(function, value, ref bits)
        {
            if bits > 1
            {
                return false
            }

            deref result = ValueSet{value: NoValue, type: .I8}
            if bits
            {
                result.add(0, maskOf(.I8))
            }

            return true
        }

        if .setOf[value] == NoValue
        {
            return false
        }

        deref result = .sets[.setOf[value]]
        return true
    }

    mtd constantOf(function: *IrFunction, value: u32, bits: *u64)->bool
    {
        if .definitions!.isVariable[value] or .definitions.at[value] == NoValue
        {
            return false
        }

        let inst = ref function.code[.definitions.at[value]]
        deref bits = inst.imm & maskOf(inst.type)
        return inst.op == .Const and isInteger(inst.type)
    }

    // Finds the integers for which a comparison with a constant holds.
    mtd testSet(function: *IrFunction, inst: *const IrInst, result: *ValueSet)->bool
    {
        var bits: u64
        let isSecond = .constantOf(function, inst.b, ref bits)
        if not isSecond and not .constantOf(function, inst.a, ref bits)
        {
            return false
        }

        let value = isSecond ? inst.a : inst.b
        if .definitions!.isVariable[value]
        {
            return false
        }

        // `k < x` is the opposite of `x <= k`.
        var holds: ValueSet
        holds.type  = inst.type
        holds.value = value
        holds.tests = 1
        var isEqualIn = inst.op == .LeS or inst.op == .LeU
        if not isSecond
        {
            isEqualIn = not isEqualIn
        }

        let sign = (maskOf(inst.type) >> 1) + 1
        switch inst.op
        {
        case .Eq, .Ne:
            holds.add(bits, bits)

        case .LtU, .LeU:
            if bits or isEqualIn
            {
                holds.add(0, isEqualIn ? bits : bits - 1)
            }

        default:
            if bits >= sign
            {
                if bits > sign or isEqualIn
                {
                    holds.add(sign, isEqualIn ? bits : bits - 1)
                }
            }
            else
            {
                if bits or isEqualIn
                {
                    holds.add(0, isEqualIn ? bits : bits - 1)
                }

                holds.add(sign, maskOf(inst.type))
            }
        }

        if inst.op == .Ne or (not isSecond and inst.op != .Eq)
        {
            return holds.complement(result)
        }

        deref result = holds
        return true
    }

    mtd countReads(function: *IrFunction)
    {
        reset(ref .reads, function.values.count, 0)
        for ref inst in function.code
        {
            visitReads(function, inst)
            {
                .reads[deref operand] += 1
            }
        }
    }
}

// Jumps that test one value after the other.
private impl ConditionMerger
{
    // Follows the tests that start at the end of `block` as long as they are on the same value, and
    // plans one branch for all of them once two ways are left.
    mtd mergeBranches(function: *IrFunction, graph: *const FlowGraph, block: u32)->bool
    {
        let last = function.terminatorOf(block)
        if last.op != .Branch or last.a == last.b or .setOf[last.dst] == NoValue
        {
            return false
        }

        let set = ref .sets[.setOf[last.dst]]
        .exitCount      = 2
        .exits[0].block = last.a
        .exits[1].block = last.b
        .exits[0].set   = deref set
        .inside[block]  = block
        if set.value == NoValue or not set.complement(ref .exits[1].set)
        {
            .inside[block] = NoValue
            return false
        }

        var plan:    BranchPlan
        var entered: [MaxRegion] u32
        var count = 0_u32
        var kept  = 0_u32
        var tests = set.tests
        for _ in MaxRegion
        {
            let next = .findInner(function, graph, block, set.value)
            if next == NoValue
            {
                break
            }

            entered[count] = .exits[next].block
            count += 1
            if not .enterRegion(function, block, next, ref tests)
            {
                break
            }

            if .exitCount == 2
            {
                .exits[0].set.tests = tests
                if .exits[0].set.chooseTest().form != .None
                {
                    kept = count
                    plan = BranchPlan{.exits[0].set, .exits[0].block, .exits[1].block}
                }
            }
        }

        // The first test may have a separate exit. Later tests can still
        // form a range of their own unless the chosen plan already uses them.
        for i in kept until count
        {
            .inside[entered[i]] = NoValue
        }

        if kept
        {
            .planOf[block] = cast(u32, .plans.count)
            .plans.add(plan)
        }

        return kept != 0
    }

    // Returns an exit of the region of `start` that only tests `value` again, or `NoValue`.
    mtd findInner(function: *IrFunction, graph: *const FlowGraph, start, value: u32)->u32
    {
        for i in .exitCount
        {
            let block = .exits[i].block
            let last  = function.terminatorOf(block)
            if block == start or
               .inside[block] != NoValue or
               last.op != .Branch or
               last.a == last.b or
               last.a == block or
               last.b == block or
               .setOf[last.dst] == NoValue or
               .sets[.setOf[last.dst]].value != value
            {
                continue
            }

            var isInner = true
            for from in graph.predecessorsOf(block) where .inside[from] != start
            {
                isInner = false
                break
            }

            if isInner and .isPure(function, block)
            {
                return i
            }
        }

        return NoValue
    }

    // Tells whether `block` computes nothing but its own condition.
    mtd isPure(function: *IrFunction, block: u32)->bool
    {
        const MaxSize = 8_u32

        let it = function.blocks[block]
        if it.count > MaxSize
        {
            return false
        }

        for at in it.first until it.first + it.count - 1
        {
            let inst = ref function.code[at]
            if inst.op == .Nop
            {
                continue
            }

            if traitsOf(inst.op) & (.Effect | .LoadsMemory | .Divides) or
               .definitions!.isVariable[inst.dst] or
               isOptional(inst)
            {
                return false
            }

            // Nothing after the block may need the value.
            var local = 0_u32
            for user in at + 1 until it.first + it.count
            {
                visitReads(function, ref function.code[user])
                {
                    if deref operand == inst.dst
                    {
                        local += 1
                    }
                }
            }

            if local != .reads[inst.dst]
            {
                return false
            }
        }

        return true
    }

    // Replaces exit `index` by the two ways out of its block.
    mtd enterRegion(function: *IrFunction, start, index: u32, tests: *u32)->bool
    {
        let exit = .exits[index]
        let last = function.terminatorOf(exit.block)
        let set  = ref .sets[.setOf[last.dst]]
        var yes  = exit.set
        var no   = exit.set
        var opposite: ValueSet
        if not set.complement(ref opposite) or not yes.intersect(set) or not no.intersect(ref opposite)
        {
            return false
        }

        .exitCount          -= 1
        .exits[index]       = .exits[.exitCount]
        deref tests         += set.tests
        .inside[exit.block] = start
        return .addExit(last.a, ref yes) and .addExit(last.b, ref no)
    }

    mtd addExit(block: u32, set: *const ValueSet)->bool
    {
        for i in .exitCount where .exits[i].block == block
        {
            return .exits[i].set.unite(set)
        }

        if .exitCount == MaxExits
        {
            return false
        }

        .exits[.exitCount].block = block
        .exits[.exitCount].set   = deref set
        .exitCount += 1
        return true
    }
}

// The new code.
private impl ConditionMerger
{
    mtd rebuild(function: *IrFunction)
    {
        .code.clear()
        .blocks.clear()
        for ref block, i in function.blocks
        {
            let first = cast(u32, .code.count)
            for at in block.first until block.first + block.count
            {
                let inst = function.code[at]
                let plan = i < .planOf.count ? .planOf[i] : NoValue
                if inst.op == .Branch and plan != NoValue
                {
                    let test = function.addValue(.I8)
                    .writeTest(function, ref .plans[plan].set, test, inst.position)
                    .code.add(IrInst{op: .Branch, type: inst.type, dst: test, a: .plans[plan].yes, b: .plans[plan].no, position: inst.position})
                }
                else if writesValue(ref inst) and .isMerged[inst.dst]
                {
                    .writeTest(function, ref .sets[.setOf[inst.dst]], inst.dst, inst.position)
                }
                else
                {
                    deref append(ref .code) = inst
                }
            }

            .blocks.add(IrBlock{first, cast(u32, .code.count) - first})
        }

        swap(ref function.code, ref .code)
        swap(ref function.blocks, ref .blocks)
    }

    // Writes the code that tells whether the value of `set` is in it.
    mtd writeTest(function: *IrFunction, set: *const ValueSet, dst, position: u32)
    {
        func put(self: *ConditionMerger, function: *IrFunction, op: IrOp, type, result: IrType, a, b: u32, imm: u64, position: u32)->u32
        {
            let value = function.addValue(result)
            self.code.add(IrInst{op, type, value, a, b, position, imm: imm})
            return value
        }

        func putConstant(self: *ConditionMerger, function: *IrFunction, type: IrType, bits: u64, position: u32)->u32
        {
            return put(self, function, .Const, type, type, NoValue, NoValue, bits, position)
        }

        let test = set.chooseTest()
        let type = set.type
        if test.form == .Constant
        {
            .code.add(IrInst{.Const, .I8, dst, NoValue, NoValue, position, imm: test.isInverted ? 0_u64 : 1})
            return
        }

        var value = set.value
        var first = test.first
        var last  = test.last
        if test.form == .Masked
        {
            value = put(me, function, .And, type, type, value, putConstant(me, function, type, test.mask, position), 0, position)
        }

        if first == last and test.form != .Bits
        {
            let point = putConstant(me, function, type, first, position)
            .code.add(IrInst{test.isInverted ? .Ne : .Eq, type, dst, value, point, position})
            return
        }

        if first and last == maskOf(type) and test.form != .Bits
        {
            // Everything from `first` on.
            let limit = putConstant(me, function, type, first - 1, position)
            .code.add(IrInst{test.isInverted ? .LeU : .LtU, type, dst, test.isInverted ? value : limit, test.isInverted ? limit : value, position})
            return
        }

        if first
        {
            value = put(me, function, .Sub, type, type, value, putConstant(me, function, type, first, position), 0, position)
            last  -= first
        }

        let limit = putConstant(me, function, type, last, position)
        if test.form != .Bits
        {
            .code.add(IrInst{test.isInverted ? .LtU : .LeU, type, dst, test.isInverted ? limit : value, test.isInverted ? value : limit, position})
            return
        }

        // The count is cut, since the bit is read before the limit counts.
        let isIn         = put(me, function, .LeU, type, .I8, value, limit, 0, position)
        let word: IrType = last < 32 ? .I32 : .I64
        if sizeOf(type) < sizeOf(word)
        {
            value = put(me, function, .ExtendU, word, word, value, NoValue, 0, position)
        }
        else if sizeOf(type) > sizeOf(word)
        {
            value = put(me, function, .Truncate, word, word, value, NoValue, 0, position)
        }

        let count  = put(me, function, .And, word, word, value, putConstant(me, function, word, sizeOf(word) * 8 - 1, position), 0, position)
        let bits   = putConstant(me, function, word, test.mask, position)
        let shift  = put(me, function, .ShrU, word, word, bits, count, 0, position)
        let low    = put(me, function, .Truncate, .I8, .I8, shift, NoValue, 0, position)
        let target = test.isInverted ? function.addValue(.I8) : dst
        .code.add(IrInst{.And, .I8, target, low, isIn, position})
        if test.isInverted
        {
            .code.add(IrInst{.Eq, .I8, dst, target, putConstant(me, function, .I8, 0, position), position})
        }
    }
}
