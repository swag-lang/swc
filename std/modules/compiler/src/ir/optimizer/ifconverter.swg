#global internal

using Core

// Replaces short branches by selections.
//
// `if c { x = a }` runs as `x = c ? a : x`, and both sides of an `else` the same way. A jump that
// goes either way at random costs more than the few instructions it avoids, and a loop without jumps
// inside can work on several elements at once. Only what is cheap and has no effect moves: neither
// loads, divisions nor calls.
struct IfConverter
{
    isForDevice: bool     // Every test that is cheap is computed: a device goes through both ways when its invocations differ

    private
    {
        kinds:       Array!{Conversion}     // What to do with each block that branches
        definitions: Array!{u32}            // Number of instructions that write each value
        constants:   Array!{u32}            // Instruction that writes each constant, or `NoValue`
        tests:       Array!{u32}            // The same, for each comparison
        writers:     Array!{u32}            // The same, for the last instruction that writes any value
        renamed:     Array!{u32}            // Value that stands for each variable on one side
        yes:         Array!{Result}
        no:          Array!{Result}
        isLate:      bool     // The variables no longer tell which address they give
        code:        Array!{IrInst}
        blocks:      Array!{IrBlock}
    }
}

private enum Conversion: u8
{
    None
    Yes     // Only the way taken when the condition holds has code
    No
    Both
    Returns     // Both ways return a value
    Guards      // One way only branches again, with the other way as one of its own
}

// Tells that one side gives `value` to `variable`.
private struct Result
{
    variable: u32
    value:    u32
}

private const MaxComputed      = 4_u32
private const MaxMasked        = 1_u32      // The same, when a float is chosen
private const MaxResults       = 3_u32
private const MaxDeviceCost    = 14_u32     // Instead of the first two for a device, where each lane counts
private const MaxDeviceResults = 8_u32      // Lanes that it chooses

impl IfConverter
{
    // A bit can choose between two small computations, one of which starts with an upper
    // bound on the same number. Test the bound first. Below it both computations are safe
    // to select from. Otherwise only the original choice can take the failure edge.
    mtd liftBitGuard(function: *IrFunction, graph: *FlowGraph)->bool
    {
        if graph.loops.isEmpty()
        {
            return false
        }

        var counted = false
        for block in graph.order where graph.loopOf[block] != NoValue
        {
            let head  = function.blocks[block]
            let outer = deref function.terminatorOf(block)
            if outer.op != .Branch or outer.a == outer.b or head.count < 3
            {
                continue
            }

            // The two tests are consecutive. Swapping them keeps the selected work inline.
            let at   = head.first + head.count
            let mask = function.code[at - 3]
            let cmp  = function.code[at - 2]
            if mask.op != .And or cmp.op != .Eq and cmp.op != .Ne or cmp.dst != outer.dst or cmp.a != mask.dst
            {
                continue
            }

            let inner = function.blocks[outer.a].first == at ? outer.a : outer.b
            let tail  = function.blocks[inner]
            if tail.first != at or tail.count != 2 or graph.predecessorsOf(inner).count != 1
            {
                continue
            }

            let limit = function.code[at]
            let check = function.code[at + 1]
            if check.op != .Branch or limit.op != .LtU and limit.op != .LeU or limit.dst != check.dst or limit.b != mask.a
            {
                continue
            }

            // A shared check can itself choose between two trap sites.
            let stop = function.terminatorOf(check.a)
            if stop.op != .Trap and not (stop.op == .Branch and isStop(function, stop.a) and isStop(function, stop.b))
            {
                continue
            }

            let defs = graph.describeValues(function)
            if defs.isVariable[limit.dst] or
               defs.isVariable[mask.dst] or
               defs.isVariable[cmp.dst] or
               not defs.isConstant[limit.a] or
               not defs.isConstant[mask.b] or
               not defs.isConstant[cmp.b]
            {
                continue
            }

            let bit      = function.code[defs.at[mask.b]].imm
            let compared = function.code[defs.at[cmp.b]].imm
            if not isPowerOfTwo(bit) or compared != 0 and compared != bit
            {
                continue
            }

            if not counted
            {
                .isLate = false
                .countDefinitions(function)
                counted = true
            }

            var choice = outer
            choice.a = inner == outer.a ? check.b : outer.a
            choice.b = inner == outer.b ? check.b : outer.b
            if choice.a == choice.b or .weigh(function, choice, .shapeOf(function, graph, block, choice), true) != .Both
            {
                continue
            }

            // On the cold edge repeat the bit test before reporting anything. The other
            // choice still reaches the selection, even for an input above the limit.
            let test = function.addBlock()
            function.blocks[block].count -= 1
            function.blocks[inner]       = {at - 1, 3}
            function.code[at - 3]        = limit
            function.code[at - 2]        = {op: .Branch, dst: check.dst, a: test, b: inner, position: check.position}
            function.code[at - 1]        = mask
            function.code[at]            = cmp
            function.code[at + 1]        = choice
            function.blocks[test]        = {cast(u32, function.code.count), 3}
            function.code.add(mask)
            function.code.add(cmp)
            function.code.add(IrInst{op: .Branch, dst: outer.dst, a: inner == outer.a ? check.a : inner, b: inner == outer.b ? check.a : inner, position: outer.position})
            return true
        }

        return false
    }

    // Converts the branches of `function`, and tells whether there was one. `graph` must be built.
    // The blocks that nothing reaches any more stay.
    //
    // `isLate` tells that the function was simplified since its first conversion. What a rare case changes keeps its
    // branch then: it can be the place where the next turn of a loop reads.
    mtd run(function: *IrFunction, graph: *const FlowGraph, isLate = false)->bool
    {
        .isLate = isLate
        reset(ref .kinds, function.blocks.count, Conversion.None)
        var found     = false
        var isCounted = false
        for block in cast(u32, function.blocks.count) where function.terminatorOf(block).op == .Branch
        {
            if not isCounted
            {
                .countDefinitions(function)
                isCounted = true
            }

            if .isLate and not .isForDevice and .adaptCopies(function, graph, block)
            {
                return true
            }

            .kinds[block] = .conversionOf(function, graph, block)
            if .kinds[block] == .None and .isGuard(function, graph, block)
            {
                .kinds[block] = .Guards
            }

            found = found or .kinds[block] != .None
        }

        if found
        {
            reset(ref .renamed, function.values.count, NoValue)
            .rebuild(function)
        }

        return found
    }
}

private impl IfConverter
{
    // Each cursor starts in the preheader and advances by a constant. The
    // lowered form sometimes names the sum before assigning it to the cursor.
    func advances(function: *IrFunction, graph: *const FlowGraph, facts: *const Definitions, entry, side, join: u32)->bool
    {
        let part   = function.blocks[side]
        let target = function.terminatorOf(side)
        const MaxSide = 6_u32     // Copy, two pairs of add and assignment, then the jump.
        if part.count < 3 or part.count > MaxSide or target.op != .Jump or target.a != join
        {
            return false
        }

        let setup = function.blocks[entry]
        var at    = part.first + 1
        let end   = part.first + part.count - 1
        while at < end
        {
            let add = function.code[at]
            at += 1
            if add.op != .Add or
               add.type != .I64 or
               not facts.constantOf(function, add.b) or
               not graph.dominates(facts.block[add.b], entry)
            {
                return false
            }

            var initialized = false
            for init in function.code[setup.first until setup.first + setup.count - 1] where init.op == .Copy and init.dst == add.a
            {
                initialized = true
                break
            }

            if not initialized
            {
                return false
            }

            if add.dst != add.a
            {
                if at >= end or facts.isVariable[add.dst]
                {
                    return false
                }

                let copy = function.code[at]
                if copy.op != .Copy or copy.a != add.dst or copy.dst != add.a
                {
                    return false
                }

                at += 1
            }
        }

        return true
    }

    mtd loadedPair(function: *IrFunction, block: u32, choice, left, right: IrInst)->bool
    {
        // Each candidate address must already be read unconditionally in this block.
        let at = .tests[choice.dst]
        if at == NoValue or .definitions[choice.dst] != 1
        {
            return false
        }

        let test = function.code[at]
        if test.op != .LtS and test.op != .LtU and test.op != .LeS and test.op != .LeU
        {
            return false
        }

        let body = function.blocks[block]
        if at < body.first or body.count < 4 or at >= body.first + body.count - 3
        {
            return false
        }

        // The last two instructions form the destination. Delaying their pure
        // arithmetic lets the destination reuse a source register.
        let offset  = function.code[body.first + body.count - 3]
        let pointer = function.code[body.first + body.count - 2]
        if offset.op != .Mul or
           pointer.op != .Add or
           pointer.b != offset.dst or
           pointer.dst != left.a or
           .definitions[offset.dst] != 1 or
           .definitions[pointer.dst] != 1
        {
            return false
        }

        for item, index in [test.a, test.b]
        {
            let from   = .writers[item]
            let source = index == 0 ? left.b : right.b
            if from == NoValue or
               from < body.first or
               from >= at or
               .definitions[item] != 1 or
               function.code[from].op != .Load or
               function.code[from].a != source or
               .definitions[source] != 1
            {
                return false
            }
        }

        return true
    }

    // One entry test may already have admitted control into the preceding
    // loop. Its true edge must dominate the preheader of the copies.
    func repeatsEntry(function: *IrFunction, graph: *const FlowGraph, entry: u32, condition: IrValue)->bool
    {
        let edges = graph.predecessorsOf(entry)
        if edges.count != 1 or edges[0] == 0 or not graph.dominates(edges[0], entry)
        {
            return false
        }

        let outer   = edges[0]
        let parents = graph.predecessorsOf(outer)
        if parents.count != 2 or (parents[0] != outer and parents[1] != outer)
        {
            return false
        }

        let prior = function.terminatorOf(parents[0] == outer ? parents[1] : parents[0])
        return prior.op == .Branch and prior.dst == condition and prior.a == outer and prior.b != outer
    }

    // A data-dependent copy can keep both cursors waiting on a load when the same
    // side usually wins. Leave these loops a path back to the original branch.
    mtd adaptCopies(function: *IrFunction, graph: *const FlowGraph, block: u32)->bool
    {
        const MaxBytes = 16_u64     // A copy small enough to inline.
        const MaxPart  = 10_u32     // Bound the code repeated for each path.
        if block < 2 or block + 4 >= function.blocks.count
        {
            return false
        }

        let choice = deref function.terminatorOf(block)
        if choice.a != block + 1 or choice.b != block + 2
        {
            return false
        }

        let left = function.code[function.blocks[choice.a].first]
        if left.op != .MemCopy or not left.imm or left.imm > MaxBytes
        {
            return false
        }

        let right = function.code[function.blocks[choice.b].first]
        if right.op != .MemCopy or
           right.a != left.a or
           right.imm != left.imm or
           right.detail != left.detail or
           right.type != left.type
        {
            return false
        }

        let head  = block - 1
        let enter = deref function.terminatorOf(head - 1)
        let check = deref function.terminatorOf(head)
        let tests = function.blocks[head]
        if enter.op != .Branch or
           enter.a != head or
           enter.b != check.b or
           check.op != .Branch or
           check.a != block or
           tests.count != 2 or
           graph.predecessorsOf(head).count != 2
        {
            return false
        }

        let range = function.code[tests.first]
        if range.type != .I64 or range.op != .LtS and range.op != .LtU or range.dst != check.dst
        {
            return false
        }

        if not .loadedPair(function, block, choice, left, right)
        {
            return false
        }

        // Both sides converge before the latch, possibly through a checked
        // counter update. Its overflow exit keeps the original target.
        let join = block + 3
        let last = function.terminatorOf(join).a == head ? join : join + 1
        let end  = deref function.terminatorOf(last)
        if end.op != .Branch or end.a != head or end.b != check.b
        {
            return false
        }

        if last != join
        {
            let guard = function.terminatorOf(join)
            if guard.op != .Branch or guard.b != last or (guard.a >= head and guard.a <= last)
            {
                return false
            }
        }

        if end.b >= head and end.b <= last
        {
            return false
        }

        if graph.predecessorsOf(block).count != 1 or
           graph.predecessorsOf(join).count != 2 or
           (last != join and graph.predecessorsOf(last).count != 1)
        {
            return false
        }

        var facts: Definitions
        facts.build(function, graph)
        if facts.isVariable[choice.dst] or facts.isVariable[left.b] or facts.isVariable[right.b]
        {
            return false
        }

        for side in [choice.a, choice.b]
        {
            if graph.predecessorsOf(side).count != 1 or not advances(function, graph, ref facts, head - 1, side, join)
            {
                return false
            }
        }

        for index in block to last where index != choice.a and index != choice.b
        {
            let part = function.blocks[index]
            if part.count > MaxPart
            {
                return false
            }

            for inst in function.code[part.first until part.first + part.count - 1]
            {
                if traitsOf(inst.op) & (.Effect | .ReadsList) or
                   (writesValue(inst) and facts.isVariable[inst.dst] and .definitions[inst.dst] == 1)
                {
                    return false
                }
            }
        }

        let from = .tests[enter.dst]
        if from == NoValue or facts.isVariable[enter.dst]
        {
            return false
        }

        let count = function.code[from]
        if count.type != .I64 or
           (count.op != .LtS and count.op != .LtU) or
           facts.isVariable[count.b] or
           facts.numberOf(function, count.a, 1) != 0
        {
            return false
        }

        if repeatsEntry(function, graph, head - 1, enter.dst)
        {
            deref function.terminatorOf(head - 1) = IrInst{op: .Jump, a: head, dst: NoValue, position: enter.position}
        }

        .chooseCopies(function, block, last, count.b)
        return true
    }

    mtd finishCopyBlock(function: *IrFunction, first: u32, branch: IrInst)
    {
        .code.add(branch)
        .blocks.add(IrBlock{cast(u32, function.code.count) + first, cast(u32, .code.count) - first})
    }

    // Give each path local temporaries. The original loop and the exits
    // still need the same names for cursors and values read outside.
    mtd renameCopyLoop(function: *IrFunction, head, last, begin: u32)
    {
        reset(ref .renamed, .definitions.count, NoValue)
        for ref inst in .code[begin until .code.count] where writesValue(inst) and inst.dst < .definitions.count and .definitions[inst.dst] == 1
        {
            .renamed[inst.dst] = function.addValue(function.values[inst.dst])
        }

        for part, number in function.blocks where number < head or number > last
        {
            for ref inst in function.code[part.first until part.first + part.count]
            {
                visitReads(function, inst)
                {
                    if deref operand < .renamed.count
                    {
                        .renamed[deref operand] = NoValue
                    }
                }
            }
        }

        for ref inst in .code[begin until .code.count]
        {
            renameReads(function, inst, ref .renamed)
            if writesValue(inst) and inst.dst < .renamed.count and .renamed[inst.dst] != NoValue
            {
                inst.dst = .renamed[inst.dst]
            }
        }

        reset(ref .renamed, .definitions.count, NoValue)
    }

    // Repeat the branch while sampling. The other path selects a source
    // first, copies it once, then commits only the chosen cursor increments.
    mtd writeCopyLoop(function: *IrFunction, block, last, history, one: u32, sample: bool)
    {
        let start   = cast(u32, function.blocks.count)
        let head    = block - 1
        let join    = block + 3
        let choice  = deref function.terminatorOf(block)
        let pos     = choice.position
        let begin   = cast(u32, .code.count)
        let body    = function.blocks[block]
        let address = body.first + body.count - 3
        for index in head to last
        {
            let side = index == choice.a or index == choice.b
            if not sample and side
            {
                continue
            }

            let part  = function.blocks[index]
            let first = cast(u32, .code.count)
            if side
            {
                .code.add(rangeOf(ref function.code, address, 2))
            }

            .code.add(rangeOf(ref function.code, part.first, part.count - (index == block ? 3 : 1)))
            var target = deref function.terminatorOf(index)
            let next   = start + cast(u32, .blocks.count) + 1
            if index == block and not sample
            {
                var copy   = function.code[function.blocks[choice.a].first]
                let other  = function.code[function.blocks[choice.b].first]
                let source = function.addValue(.I64)
                .select(function, choice, source, copy.b, other.b)
                .code.add(rangeOf(ref function.code, address, 2))
                copy.b = source
                .code.add(copy)

                .yes.clear()
                .no.clear()
                discard .copySide(function, choice.a, ref .yes, skip: 1)
                discard .copySide(function, choice.b, ref .no, skip: 1)
                .writeResults(function, choice)
                let bit     = function.compute(ref .code, IrInst{.ExtendU, .I32, NoValue, choice.dst, NoValue, pos})
                let shifted = function.compute(ref .code, IrInst{.Shl, .I32, NoValue, history, one, pos})
                .code.add(IrInst{.Or, .I32, history, shifted, bit, pos})
                target = IrInst{op: .Jump, a: next, dst: NoValue, position: pos}
            }
            else if index == block
            {
                target.a = next
                target.b = next + 1
            }
            else if index == choice.a
            {
                let twice = function.compute(ref .code, IrInst{.Shl, .I32, NoValue, history, one, pos})
                .code.add(IrInst{.Add, .I32, history, twice, one, pos})
                target.a = next + 1
            }
            else if index == join and index != last
            {
                target.b = next
            }
            else
            {
                if index == choice.b
                {
                    .code.add(IrInst{.Shl, .I32, history, history, one, pos})
                }

                target.a = next
            }

            .finishCopyBlock(function, first, target)
        }

        .renameCopyLoop(function, head, last, begin)
    }

    // One sentinel bit counts the first few decisions. Uniform choices
    // stay on the original branch. The other choices start using selects.
    mtd chooseCopies(function: *IrFunction, block, last, available: u32)
    {
        const MinCount   = 128_u64     // Amortize the sample on long inputs.
        const FirstMixed = 17_u64      // Four choices after the sentinel, excluding 10000 and 11111.
        const MixedCount = 14_u64
        const Period     = 8_u64     // Detect constant or alternating runs and other short cycles.
        const Recent     = (1_u64 << 18) - 1     // Require 18 matches to avoid most accidental repeats.

        let start = cast(u32, function.blocks.count)
        let head  = block - 1
        let pos   = function.terminatorOf(block).position
        .code.clear()
        .blocks.clear()
        reset(ref .renamed, function.values.count, NoValue)
        let minimum = function.compute(ref .code, IrInst{.Const, .I64, NoValue, NoValue, NoValue, pos, imm: MinCount})
        let small   = function.compute(ref .code, IrInst{.LtU, .I64, NoValue, available, minimum, pos})
        .finishCopyBlock(function, 0, IrInst{.Branch, .Void, small, head, start + 1, pos})

        let seed    = cast(u32, .code.count)
        let history = function.compute(ref .code, IrInst{.Const, .I32, NoValue, NoValue, NoValue, pos, imm: 1})
        let one     = function.compute(ref .code, IrInst{.Const, .I32, NoValue, NoValue, NoValue, pos, imm: 1})
        let limit   = function.compute(ref .code, IrInst{.Const, .I32, NoValue, NoValue, NoValue, pos, imm: FirstMixed - 1})
        .finishCopyBlock(function, seed, IrInst{op: .Jump, dst: NoValue, a: start + 2, position: pos})

        let sample = start + cast(u32, .blocks.count)
        .writeCopyLoop(function, block, last, history, one, true)
        let check = cast(u32, .code.count)
        let more  = function.compute(ref .code, IrInst{.LtU, .I32, NoValue, history, limit, pos})
        let phase = start + cast(u32, .blocks.count) + 1
        .finishCopyBlock(function, check, IrInst{.Branch, .Void, more, sample, phase, pos})
        let first = cast(u32, .code.count)
        let base  = function.compute(ref .code, IrInst{.Const, .I32, NoValue, NoValue, NoValue, pos, imm: FirstMixed})
        let count = function.compute(ref .code, IrInst{.Const, .I32, NoValue, NoValue, NoValue, pos, imm: MixedCount})
        let index = function.compute(ref .code, IrInst{.Sub, .I32, NoValue, history, base, pos})
        let mixed = function.compute(ref .code, IrInst{.LtU, .I32, NoValue, index, count, pos})
        .finishCopyBlock(function, first, IrInst{.Branch, .Void, mixed, phase + 1, head, pos})

        // Rejoin the original header with all cursor updates complete when
        // the most recent decisions match the ones a period earlier.
        let select = start + cast(u32, .blocks.count)
        .writeCopyLoop(function, block, last, history, one, false)
        let probe  = cast(u32, .code.count)
        let bits   = function.compute(ref .code, IrInst{.Const, .I32, NoValue, NoValue, NoValue, pos, imm: Period})
        let mask   = function.compute(ref .code, IrInst{.Const, .I32, NoValue, NoValue, NoValue, pos, imm: Recent})
        let zero   = function.compute(ref .code, IrInst{.Const, .I32, NoValue, NoValue, NoValue, pos})
        let older  = function.compute(ref .code, IrInst{.ShrU, .I32, NoValue, history, bits, pos})
        let diff   = function.compute(ref .code, IrInst{.Xor, .I32, NoValue, history, older, pos})
        let recent = function.compute(ref .code, IrInst{.And, .I32, NoValue, diff, mask, pos})
        let fixed  = function.compute(ref .code, IrInst{.Eq, .I32, NoValue, recent, zero, pos})
        .finishCopyBlock(function, probe, IrInst{.Branch, .Void, fixed, head, select, pos})

        function.terminatorOf(head - 1).a = start
        function.code.add(.code.toSlice())
        function.blocks.add(.blocks.toSlice())
    }

    mtd countDefinitions(function: *IrFunction)
    {
        reset(ref .definitions, function.values.count, 0)
        for i in function.paramCount
        {
            .definitions[i] = 1
        }

        reset(ref .constants, function.values.count, NoValue)
        reset(ref .tests, function.values.count, NoValue)
        reset(ref .writers, function.values.count, NoValue)
        for ref inst, at in function.code where writesValue(inst)
        {
            .definitions[inst.dst] += 1
            .writers[inst.dst]     = cast(u32, at)
            if inst.op == .Const
            {
                .constants[inst.dst] = cast(u32, at)
            }
            else if traitsOf(inst.op) & .Compares
            {
                .tests[inst.dst] = cast(u32, at)
            }
        }
    }

    mtd conversionOf(function: *IrFunction, graph: *const FlowGraph, block: u32)->Conversion
    {
        let last = deref function.terminatorOf(block)
        let kind = .shapeOf(function, graph, block, last)
        if kind != .None and not .isForDevice and .endsSwitch(function, graph, block)
        {
            return .None
        }

        return .weigh(function, last, kind, true)
    }

    // Tells whether `block` is the last of several tests of one integer against constants, which one
    // jump through a table can replace.
    mtd endsSwitch(function: *IrFunction, graph: *const FlowGraph, block: u32)->bool
    {
        const MinTests = 4

        var value = NoValue
        var it    = block
        for i in MinTests
        {
            let last = function.terminatorOf(it)
            let test = last.op == .Branch ? .testedBefore(function, it, last.dst) : NoValue
            if test == NoValue or (i and test != value)
            {
                return false
            }

            value = test
            if i + 1 < MinTests
            {
                let before = graph.predecessorsOf(it)
                if before.count != 1
                {
                    return false
                }

                it = before[0]
            }
        }

        return true
    }

    // Returns the integer whose equality with something gives `condition` in `block`, or `NoValue`.
    mtd testedBefore(function: *IrFunction, block, condition: u32)->u32
    {
        const MaxDistance = 6_u32

        let it = function.blocks[block]
        var at = it.first + it.count - 1
        for _ in Swag.min(it.count - 1, MaxDistance)
        {
            at -= 1
            let inst = ref function.code[at]
            if inst.op != .Nop and inst.dst == condition
            {
                return inst.op == .Eq or inst.op == .Ne ? inst.a : NoValue
            }
        }

        return NoValue
    }

    // Returns `kind`, or nothing when it would make too much code run each time. `isAlone` tells that
    // the condition of `last` is the whole test.
    mtd weigh(function: *IrFunction, last: IrInst, kind: Conversion, isAlone: bool)->Conversion
    {
        if kind == .None
        {
            return .None
        }

        // Weigh what would always run.
        var computed: u32
        var results:  u32
        var longest:  u32
        var hasFloat = kind == .Returns and isFloat(function.returnType)
        let compared = isAlone ? .floatTestedBy(function, last) : .Void
        var isMasked = hasFloat and function.returnType == compared
        for side in 2
        {
            if kind == (side == 0 ? Conversion.No : .Yes)
            {
                continue
            }

            let it = function.blocks[side == 0 ? last.a : last.b]
            if not .isForDevice and
               .isRare(function, last, side == 0) and
               (.isLate or .hasSlowUpdate(function, it) or .movesCursor(function, it, last))
            {
                return .None
            }

            let previous = computed
            for at in it.first until it.first + it.count - 1
            {
                let inst = ref function.code[at]
                if inst.op == .Nop
                {
                    continue
                }

                if inst.dst == last.dst
                {
                    return .None
                }

                if .isForDevice
                {
                    computed += costOnDevice(inst)
                }
                else if inst.op != .Copy and inst.op != .Const
                {
                    if inst.op != .Select or at == it.first or not isExtreme(inst, ref function.code[at - 1])
                    {
                        computed += 1
                    }
                }

                if .definitions[inst.dst] > 1
                {
                    let type = function.values[inst.dst]
                    if .isForDevice
                    {
                        results += hasLanes(type) ? laneCount(type) : 1
                        continue
                    }

                    if isVector(type) or hasLanes(type)
                    {
                        return .None
                    }

                    results += 1
                    if isFloat(type)
                    {
                        isMasked = type == compared and (isMasked or not hasFloat)
                        hasFloat = true
                    }
                }
            }

            longest = Swag.max(longest, computed - previous)
        }

        if .isForDevice
        {
            return computed <= MaxDeviceCost and results <= MaxDeviceResults ? kind : .None
        }

        // Independent return expressions can run together. Allow three
        // instructions on each side when only the return value is chosen.
        if kind == .Returns and not hasFloat and not results and longest <= 3
        {
            return .Returns
        }

        // The machine has no conditional move of floats: only the choice between two values is short, unless
        // a test of floats of the same type makes a mask.
        let limit       = kind == .Both or kind == .Returns ? MaxResults * 2 : MaxResults
        let maxComputed = not hasFloat ? MaxComputed : isMasked ? MaxMasked : 0
        return computed <= maxComputed and results <= limit ? kind : Conversion.None
    }

    // A strict comparison immediately selecting one of its operands
    // becomes a single minimum or maximum. The comparison already counts.
    func isExtreme(choice, test: *const IrInst)->bool
    {
        return test.op == .LtF and
               test.dst == choice.imm and
               test.type == choice.type and
               (choice.a == test.a and choice.b == test.b or choice.a == test.b and choice.b == test.a)
    }

    // Returns the type of the floats that the condition of `branch` compares, or `Void`.
    mtd floatTestedBy(function: *IrFunction, branch: IrInst)->IrType
    {
        let at = .tests[branch.dst]
        if .definitions[branch.dst] != 1 or at == NoValue
        {
            return .Void
        }

        let type = function.values[function.code[at].a]
        return isFloat(type) ? type : .Void
    }

    // Tells whether few values lead to one side of `branch`: the first one if `isYes`.
    //
    // This is a guess: a number is seldom equal to another one, or in a short range.
    mtd isRare(function: *IrFunction, branch: IrInst, isYes: bool)->bool
    {
        const MaxRange = 16_u64

        let at = .tests[branch.dst]
        if .definitions[branch.dst] != 1 or at == NoValue
        {
            return false
        }

        let test = function.code[at]
        switch test.op
        {
        case .Eq:
            return isYes

        case .Ne:
            return not isYes

        case .LtU, .LeU:
            let isLimitLast = .constants[test.b] != NoValue
            let limit       = isLimitLast ? test.b : test.a
            return .definitions[limit] == 1 and
                   .constants[limit] != NoValue and
                   function.code[.constants[limit]].imm <= MaxRange and
                   isLimitLast == isYes

        default:
            return false
        }
    }

    // Tells whether `value` is a factor that the machine applies as fast as a sum.
    mtd isScale(function: *IrFunction, value: u32)->bool
    {
        let at = .constants[value]
        return .definitions[value] == 1 and
               at != NoValue and
               (function.code[at].imm == 3 or
                function.code[at].imm == 5 or
                function.code[at].imm == 9)
    }

    // Tells whether `block` multiplies a variable to change it, like `value = value * 10 + digit`.
    //
    // In a loop, a selection would wait for this product at every turn. A branch only does when it is taken.
    mtd hasSlowUpdate(function: *IrFunction, block: IrBlock)->bool
    {
        const MaxSize = 10_u32

        var products: [MaxSize] struct {variable: u32, value: u32}
        var count = 0_u32
        if block.count > MaxSize
        {
            return false
        }

        for at in block.first until block.first + block.count - 1
        {
            let inst = ref function.code[at]
            if not writesValue(inst)
            {
                continue
            }

            var variable = inst.op == .Mul and .definitions[inst.a] > 1 and not .isScale(function, inst.b) ? inst.a : NoValue
            for i in count
            {
                let reads = products[i].value == inst.a or (traitsOf(inst.op) & .ReadsB and products[i].value == inst.b)
                variable = reads ? products[i].variable : variable
            }

            if variable == NoValue
            {
                continue
            }

            if inst.dst == variable
            {
                return true
            }

            products[count] = {variable, inst.dst}
            count += 1
        }

        return false
    }

    // Tells whether `block` changes a variable that gives the address of what the condition of `branch` reads, like
    // `if text[i] == '\\' { i += 1 }`.
    //
    // In a loop, a selection would make each address wait for the previous load.
    mtd movesCursor(function: *IrFunction, block: IrBlock, branch: IrInst)->bool
    {
        let at = .tests[branch.dst]
        for i in block.first until block.first + block.count - 1
        {
            let inst = ref function.code[i]
            if writesValue(inst) and
               .definitions[inst.dst] > 1 and
               .dependsOn(function, function.code[at].a, inst.dst, false, 0)
            {
                return true
            }
        }

        return false
    }

    // Tells whether `value` comes from a load whose address depends on `variable`. `isAddress` tells that `value` is a
    // part of this address.
    mtd dependsOn(function: *IrFunction, value, variable: u32, isAddress: bool, depth: u32)->bool
    {
        const MaxDepth = 6_u32

        if isAddress and value == variable
        {
            return true
        }

        let at = .writers[value]
        if depth == MaxDepth or .definitions[value] != 1 or at == NoValue
        {
            return false
        }

        let inst = function.code[at]
        switch inst.op
        {
        case .Load:
            return not isAddress and .dependsOn(function, inst.a, variable, true, depth + 1)

        case .Copy, .ExtendS, .ExtendU, .Truncate:
            return .dependsOn(function, inst.a, variable, isAddress, depth + 1)

        case .Add, .Sub, .Mul, .Shl, .And:
            return .dependsOn(function, inst.a, variable, isAddress, depth + 1) or
                   .dependsOn(function, inst.b, variable, isAddress, depth + 1)

        default:
            return false
        }
    }

    // Tells whether `if a and b { x } else { y }` starts at `block`, as two branches with the same `y`,
    // when both sides, or the only one, can become selections once the branches are one. A device needs no such reason.
    mtd isGuard(function: *IrFunction, graph: *const FlowGraph, block: u32)->bool
    {
        let first = function.terminatorOf(block)
        for inner in [first.a, first.b]
        {
            let other = inner == first.a ? first.b : first.a
            let last  = function.terminatorOf(inner)
            if inner == other or
               inner == block or
               last.op != .Branch or
               last.a == last.b or
               (last.a != other and last.b != other) or
               not .isTest(function, graph, inner)
            {
                continue
            }

            if .isForDevice
            {
                return true
            }

            let far     = last.a == other ? last.b : last.a
            let isFar   = .isSide(function, graph, inner, far)
            let isOther = .isSide(function, graph, inner, other, block)
            let a       = function.terminatorOf(far)
            let b       = function.terminatorOf(other)

            // Only one of them can have code.
            let isOnlyFar   = isFar and a.op == .Jump and a.a == other
            let isOnlyOther = isOther and b.op == .Jump and b.a == far
            if isOnlyFar or isOnlyOther
            {
                // The choice of a float needs the flags of one comparison, or else a branch.
                let side = isOnlyFar ? far : other
                return not .choosesFloat(function, side) and .weigh(function, deref last, side == last.a ? .Yes : .No, false) != .None
            }

            if not isFar or not isOther
            {
                continue
            }

            if a.op == b.op and (a.op == .Return ? a.type != .Void : a.a == b.a)
            {
                return .weigh(function, deref last, a.op == .Return ? .Returns : .Both, false) != .None
            }
        }

        return false
    }

    mtd choosesFloat(function: *IrFunction, side: u32)->bool
    {
        let it = function.blocks[side]
        for at in it.first until it.first + it.count - 1
        {
            let inst = ref function.code[at]
            if writesValue(inst) and .definitions[inst.dst] > 1 and isFloat(function.values[inst.dst])
            {
                return true
            }
        }

        return false
    }

    // Tells whether `block`, which has one predecessor, only computes the condition it branches on.
    mtd isTest(function: *IrFunction, graph: *const FlowGraph, block: u32)->bool
    {
        const MaxSize       = 3_u32
        const MaxDeviceSize = 6_u32

        let it = function.blocks[block]
        if it.count > (.isForDevice ? MaxDeviceSize : MaxSize) or graph.predecessorsOf(block).count != 1
        {
            return false
        }

        for at in it.first until it.first + it.count - 1
        {
            let inst = ref function.code[at]
            if traitsOf(inst.op) & (.Effect | .LoadsMemory | .Divides) or
               inst.op == .SqrtF or
               inst.op == .DivF or
               inst.op == .Compute and
               readsTexture(deviceCallOf(inst.detail)) or
               isOptional(inst) or
               (inst.op != .Nop and .definitions[inst.dst] > 1)
            {
                return false
            }
        }

        return true
    }

    mtd shapeOf(function: *IrFunction, graph: *const FlowGraph, block: u32, last: IrInst)->Conversion
    {
        let yes = .isSide(function, graph, block, last.a)
        let no  = .isSide(function, graph, block, last.b)
        let a   = function.terminatorOf(last.a)
        let b   = function.terminatorOf(last.b)
        if yes and no and a.op == b.op and (a.op == .Return ? a.type != .Void : a.a == b.a)
        {
            return a.op == .Return ? .Returns : .Both
        }

        if yes and a.op == .Jump and a.a == last.b
        {
            return .Yes
        }

        return no and b.op == .Jump and b.a == last.a ? .No : Conversion.None
    }

    // Tells whether `side` only computes a few things after `block`, or `second` if there is one, and
    // then goes on or returns.
    mtd isSide(function: *IrFunction, graph: *const FlowGraph, block, side: u32, second = NoValue)->bool
    {
        const MaxSize       = 10_u32
        const MaxDeviceSize = 24_u32

        let it   = function.blocks[side]
        let last = function.terminatorOf(side).op
        if side == block or
           it.count > (.isForDevice ? MaxDeviceSize : MaxSize) or
           (last != .Jump and last != .Return) or
           graph.predecessorsOf(side).count != (second == NoValue ? 1_u64 : 2)
        {
            return false
        }

        for at in it.first until it.first + it.count - 1
        {
            let inst   = ref function.code[at]
            let traits = traitsOf(inst.op)
            if traits & (.Effect | .LoadsMemory | .Divides) or
               inst.op == .SqrtF or
               inst.op == .DivF or
               inst.op == .Compute and
               readsTexture(deviceCallOf(inst.detail)) or
               isOptional(inst)
            {
                return false
            }
        }

        return true
    }

    // Writes the code again, each converted block followed by its sides.
    mtd rebuild(function: *IrFunction)
    {
        .code.clear()
        .blocks.clear()
        for ref block, i in function.blocks
        {
            let first = cast(u32, .code.count)
            let kind  = .kinds[i]
            let last  = function.code[block.first + block.count - 1]
            .code.add(rangeOf(ref function.code, block.first, kind == .None ? block.count : block.count - 1))
            if kind == .Guards
            {
                .joinGuards(function, last)
            }
            else if kind != .None
            {
                .yes.clear()
                .no.clear()
                let join = kind == .No ? last.a : function.terminatorOf(last.a).a
                let a    = kind == .No ? NoValue : .copySide(function, last.a, ref .yes)
                let b    = kind == .Yes ? NoValue : .copySide(function, last.b, ref .no)
                if kind == .Returns
                {
                    let result = function.addValue(function.returnType)
                    .select(function, last, result, a, b)
                    .code.add(IrInst{op: .Return, type: function.returnType, dst: NoValue, a: result, position: last.position})
                    .blocks.add(IrBlock{first, cast(u32, .code.count) - first})
                    continue
                }

                .writeResults(function, last)
                .code.add(IrInst{op: .Jump, dst: NoValue, a: join, position: last.position})
            }

            .blocks.add(IrBlock{first, cast(u32, .code.count) - first})
        }

        swap(ref function.code, ref .code)
        swap(ref function.blocks, ref .blocks)
    }

    // Ends a block with the two conditions that `first`, its branch, starts to test.
    mtd joinGuards(function: *IrFunction, first: IrInst)
    {
        let isFirst = .isBranchTo(function, first.a, first.b)
        let inner   = isFirst ? first.a : first.b
        let other   = isFirst ? first.b : first.a
        let it      = function.blocks[inner]
        let last    = function.code[it.first + it.count - 1]
        .code.add(rangeOf(ref function.code, it.first, it.count - 1))

        // `inner` runs when one condition holds, and goes on to its own side when the other one does.
        let far = last.a == other ? last.b : last.a
        if not isFirst and last.a == other
        {
            let either = function.addValue(.I8)
            .code.add(IrInst{.Or, .I8, either, first.dst, last.dst, first.position})
            .code.add(IrInst{.Branch, first.type, either, other, far, first.position})
            return
        }

        let left  = isFirst ? first.dst : .opposite(function, first.dst, first.position)
        let right = last.a == far ? last.dst : .opposite(function, last.dst, first.position)
        let both  = function.addValue(.I8)
        .code.add(IrInst{.And, .I8, both, left, right, first.position})
        .code.add(IrInst{.Branch, first.type, both, far, other, first.position})
    }

    // Tells whether `block` is the inner test, which has `other` as one of its ways.
    mtd isBranchTo(function: *IrFunction, block, other: u32)->bool
    {
        let last = function.terminatorOf(block)
        return last.op == .Branch and (last.a == other or last.b == other)
    }

    mtd opposite(function: *IrFunction, condition, position: u32)->u32
    {
        let zero   = function.addValue(.I8)
        let result = function.addValue(.I8)
        .code.add(IrInst{.Const, .I8, zero, NoValue, NoValue, position})
        .code.add(IrInst{.Eq, .I8, result, condition, zero, position})
        return result
    }

    // Copies the code of `side`, where each variable it writes becomes a value of its own. Returns
    // the value that the side returns, if any.
    mtd copySide(function: *IrFunction, side: u32, results: *Array!{Result}, skip = 0_u32)->u32
    {
        let it = function.blocks[side]
        for at in it.first + skip until it.first + it.count - 1 where function.code[at].op != .Nop
        {
            var inst = function.code[at]
            renameReads(function, ref inst, ref .renamed)

            let variable = inst.dst
            if .definitions[variable] > 1
            {
                inst.dst = function.addValue(function.values[variable])
                if .renamed[variable] == NoValue
                {
                    results.add(Result{variable, inst.dst})
                }

                .renamed[variable] = inst.dst
            }

            .code.add(inst)
        }

        let last     = function.code[it.first + it.count - 1]
        let isReturn = last.op == .Return
        let returned = isReturn and last.a < .renamed.count and .renamed[last.a] != NoValue ? .renamed[last.a] : last.a
        for ref result in results
        {
            result.value = .renamed[result.variable]
            .renamed[result.variable] = NoValue
        }

        return isReturn ? returned : NoValue
    }

    // Gives each variable the value of the side that `branch` would have taken.
    mtd writeResults(function: *IrFunction, branch: IrInst)
    {
        for result in .yes
        {
            var other = result.variable
            for ref it in .no where it.variable == result.variable
            {
                other       = it.value
                it.variable = NoValue
            }

            .select(function, branch, result.variable, result.value, other)
        }

        for result in .no where result.variable != NoValue
        {
            .select(function, branch, result.variable, result.variable, result.value)
        }
    }

    mtd select(function: *IrFunction, branch: IrInst, variable, yes, no: u32)
    {
        .code.add(IrInst{
            op: .Select,
            type: function.values[variable],
            dst: variable,
            a: yes,
            b: no,
            position: branch.position,
            imm: branch.dst})
    }
}

// Returns how many numbers a device computes for `inst`, whose lanes it handles one by one. What only names them costs nothing.
private func costOnDevice(inst: *const IrInst)->u32
{
    const SlowCost = 4_u32     // What a device computes with a part that has few lanes

    switch inst.op
    {
    case .Copy, .Const, .Extract, .Insert, .Shuffle, .Spread, .BitCast:
        return 0

    case .Each:
        return laneCount(inst.type)

    case .Compute:
        let call  = deviceCallOf(inst.detail)
        let count = hasLanes(inst.type) ? laneCount(inst.type) : 1
        return call >= .Sin and call <= .Log2 or call == .Length or call == .Normalize ? SlowCost * count : count

    default:
        return 1
    }
}
