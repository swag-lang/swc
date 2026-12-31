#global #[Swag.StrictSafety]
#global internal

using Core

// Moves what a block computes to the branches that use it, when some path does without.
//
// ```text
// t = [p + 1]                             if op != 0:
// if op != 0:                                 t = [p + 1]
//     use t                                   use t
// ```
//
// The cases of a `switch` each read a few fields of the same record, that the code names before it: an instruction, a
// message, a token. A field is then read by the cases that need it. A value that several of them use is computed in
// each one, as only one of them runs.
//
// What moves gives the same result there: nothing writes its operands on the way, and a load only passes what writes
// nothing in memory, unless it reads a constant. Nothing enters a loop, and nothing is computed twice on a path. It runs late, since a
// branch that computes nothing can become a selection, and a loop without them works on vectors.
struct WorkSinker
{
    private
    {
        writes:     Array!{u32}     // Number of instructions that write each value
        homes:      Array!{u32}     // The last of them
        lists:      Array!{u32}     // First item of `defs` for each value, or `NoValue`
        defs:       Array!{SinkItem}
        changes:    Array!{u32}     // Last search for which each block writes an operand
        search:     u32
        firstUse:   Array!{u32}     // First item of `uses` for each value, or `NoValue`
        uses:       Array!{SinkItem}
        code:       Array!{IrInst}     // Those of the function, then the new ones
        blockOf:    Array!{u32}        // Block of each of them, or `NoValue` once moved
        next:       Array!{u32}        // Instruction that follows each new one, at the start of a block
        firstNew:   Array!{u32}        // First one of each block, or `NoValue`
        hasEffect:  Array!{bool}       // The block writes in memory, or calls
        targets:    Array!{u32}
        pending:    Array!{u32}
        seen:       Array!{u32}     // Last walk that found each block
        walk:       u32
        steps:      u32     // Blocks that the walks have found
        minTargets: u32
        out:        Array!{IrInst}
    }
}

private struct SinkItem
{
    inst: u32     // Instruction that reads the value, or that writes it
    next: u32
}

private const MaxTargets = 16_u64
private const MaxSteps   = 20_000_u32     // For one function

impl WorkSinker
{
    // Changes the function, and tells whether something moved. `graph` must be built and know the loops. What goes to
    // less than `minTargets` branches stays.
    mtd run(function: *IrFunction, graph: *const FlowGraph, minTargets = 1_u32)->bool
        where .out keeps function
        where function.code keeps me
        where ends .out
        where ends .pending
        where ends .targets
        where ends .blockOf
        where ends .code
        where ends .changes
        where ends .firstUse
        where ends .firstNew
        where ends .homes
        where ends .hasEffect
        where ends .writes
        where ends .lists
        where ends function.values
        where ends .seen
    {
        if function.blocks.count < 3
        {
            return false
        }

        .minTargets = minTargets
        .start(function)

        // What uses a value comes before what computes it.
        var changed = false
        var left    = graph.order.count
        while left > 0
        {
            left -= 1
            let block = graph.order[left]
            let range = function.blocks[block]
            if range.count < 3 or function.code[range.first + range.count - 1].op != .Branch
            {
                continue
            }

            var isClear = true
            var at      = range.first + range.count - 1
            while at > range.first
            {
                at -= 1
                let traits = traitsOf(.code[at].op)
                if .canSink(function, at, traits, isClear) and .findTargets(function, graph, at, block)
                {
                    .sink(function, graph, at)
                    changed = true
                }

                isClear = isClear and (not (traits & .Effect) or .code[at].op == .Prefetch)
            }
        }

        if changed
        {
            .rebuild(function)
        }

        return changed
    }
}

private impl WorkSinker
{
    mtd start(function: *IrFunction)
    {
        reset(ref .writes, function.values.count, 0)
        reset(ref .homes, function.values.count, NoValue)
        reset(ref .lists, function.values.count, NoValue)
        reset(ref .changes, function.blocks.count, 0)
        reset(ref .firstUse, function.values.count, NoValue)
        reset(ref .firstNew, function.blocks.count, NoValue)
        reset(ref .hasEffect, function.blocks.count, false)
        reset(ref .seen, function.blocks.count, 0)
        reset(ref .blockOf, function.code.count, NoValue)
        .next.clear()
        .uses.clear()
        .defs.clear()
        .walk   = 0
        .search = 0
        .steps  = 0
        .code.clear()
        .code.add(function.code.toSlice())
        for i in function.paramCount
        {
            .writes[i] = 1
        }

        for block, b in function.blocks
        {
            for at in block.first until block.first + block.count
            {
                let inst   = ref .code[at]
                let traits = traitsOf(inst.op)
                .blockOf[at] = cast(u32, b)
                if traits & .Effect and not (traits & .Ends) and inst.op != .Prefetch
                {
                    .hasEffect[b] = true
                }

                .addUses(function, at)
                if writesValue(inst)
                {
                    .writes[inst.dst] += 1
                    .homes[inst.dst]  = at
                    .defs.add(SinkItem{at, .lists[inst.dst]})
                    .lists[inst.dst] = cast(u32, .defs.count) - 1
                }
            }
        }
    }

    mtd addUses(function: *IrFunction, at: u32)
    {
        visitReads(function, ref .code[at])
        {
            .uses.add(SinkItem{at, .firstUse[deref operand]})
            .firstUse[deref operand] = cast(u32, .uses.count) - 1
        }
    }

    // Tells whether the instruction at `at` can move below its block. `isClear` is set when nothing after it there
    // writes in memory.
    mtd canSink(function: *IrFunction, at: u32, traits: IrTraits, isClear: bool)->bool
    {
        let inst = ref .code[at]
        if not writesValue(inst) or
           traits & (.Effect | .Divides) or
           traits & .LoadsMemory and
           inst.op != .Load or
           .writes[inst.dst] != 1 or
           .firstUse[inst.dst] == NoValue
        {
            return false
        }

        // The backend already puts these where they are used.
        switch inst.op
        {
        case .Const, .SlotAddress, .GlobalAddress, .FuncAddress, .HostAddress, .Copy: return false
        default: break
        }

        var variables = 0_u32
        visitReads(function, inst)
        {
            let home = .homes[deref operand]
            variables += home == NoValue or .code[home].op != .Const ? 1 : 0
        }

        // The value takes the register of its operand, but not of two.
        let isCheap = inst.op == .Add or inst.op == .Sub or inst.op == .And or inst.op == .Or or inst.op == .Xor
        return (variables < 2 or not isCheap) and (inst.op != .Load or isClear or .readsConstant(inst.a))
    }

    // Tells whether `value` is an address in a constant of the module.
    mtd readsConstant(value: u32)->bool
    {
        const MaxTerms = 4
        var at = value
        for _ in MaxTerms
        {
            let home = .homes[at]
            if home == NoValue or .writes[at] != 1
            {
                return false
            }

            let inst = ref .code[home]
            if inst.op != .Add
            {
                return inst.op == .GlobalAddress and inst.detail != 0
            }

            let other   = .homes[inst.b]
            let isOther = other != NoValue and .writes[inst.b] == 1 and .code[other].op == .GlobalAddress
            at = isOther ? inst.b : inst.a
        }

        return false
    }

    // Finds the blocks where to compute the value of the instruction at `at` instead of `block`, in `targets`. Returns
    // false when it is better, or needed, to leave it there.
    mtd findTargets(function: *IrFunction, graph: *const FlowGraph, at, block: u32)->bool
    {
        let inst = .code[at]
        .targets.clear()
        var use = .firstUse[inst.dst]
        while use != NoValue
        {
            let user = .blockOf[.uses[use].inst]
            use = .uses[use].next
            if user == NoValue
            {
                continue
            }

            if user == block or not graph.dominates(block, user) or not isOutside(graph, block, user)
            {
                return false
            }

            // Only the first blocks of each path are kept.
            var isNew = true
            var i     = .targets.count
            while i > 0
            {
                i -= 1
                if graph.dominates(.targets[i], user)
                {
                    isNew = false
                    break
                }

                if graph.dominates(user, .targets[i])
                {
                    .targets.removeAt(i)
                }
            }

            if isNew
            {
                if .targets.count == MaxTargets
                {
                    return false
                }

                .targets.add(user)
            }
        }

        if .targets.isEmpty() or .targets.count < .minTargets
        {
            return false
        }

        if not .markChanges(function, at, block)
        {
            return false
        }

        let isLoad = inst.op == .Load and not .readsConstant(inst.a)
        for target in .targets
        {
            if not .isClearBetween(graph, block, target, isLoad)
            {
                return false
            }
        }

        return .isSkipped(function, block)
    }

    // Finds the blocks that write an operand of the instruction at `at`. Returns false when `block` does it after that.
    mtd markChanges(function: *IrFunction, at, block: u32)->bool
    {
        .search += 1
        var isKept = true
        visitReads(function, ref .code[at])
        {
            var item = .writes[deref operand] > 1 ? .lists[deref operand] : NoValue
            while item != NoValue
            {
                let def  = .defs[item]
                let home = .blockOf[def.inst]
                .changes[home] = .search
                isKept         = isKept and (home != block or def.inst < at)
                item           = def.next
            }
        }

        return isKept
    }

    // Tells whether no path goes from `block` to `target` through another target, through a block that changes an operand,
    // or through a write in memory when `isLoad` is set.
    mtd isClearBetween(graph: *const FlowGraph, block, target: u32, isLoad: bool)->bool
    {
        .walk += 1
        .pending.clear()
        .pending.add(target)
        while not .pending.isEmpty()
        {
            let at = .pending.popBack()
            for before in graph.predecessorsOf(at) where before != block and .seen[before] != .walk
            {
                .seen[before] = .walk
                .steps        += 1
                if .steps > MaxSteps or isLoad and .hasEffect[before] or .changes[before] == .search or .targets.contains(before)
                {
                    return false
                }

                .pending.add(before)
            }
        }

        return true
    }

    // Tells whether a path from `block` ends, or comes back to it, without any of the targets.
    mtd isSkipped(function: *IrFunction, block: u32)->bool
    {
        .walk += 1
        for target in .targets
        {
            .seen[target] = .walk
        }

        .pending.clear()
        .pending.add(block)
        while not .pending.isEmpty()
        {
            let at    = .pending.popBack()
            let range = function.blocks[at]
            let last  = ref function.code[range.first + range.count - 1]
            if last.op == .Return
            {
                return true
            }

            if last.op == .Trap
            {
                continue
            }

            for i in last.op == .Branch ? 2 : 1
            {
                let after = i == 0 ? last.a : last.b
                if after == block
                {
                    return true
                }

                if .seen[after] != .walk
                {
                    .seen[after] = .walk
                    .steps       += 1
                    if .steps > MaxSteps
                    {
                        return false
                    }

                    .pending.add(after)
                }
            }
        }

        return false
    }

    // Moves the instruction at `at` to the start of each target, where it gives another value.
    mtd sink(function: *IrFunction, graph: *const FlowGraph, at: u32)
    {
        let inst  = .code[at]
        let first = .firstUse[inst.dst]
        .blockOf[at]        = NoValue
        .firstUse[inst.dst] = NoValue
        for target in .targets
        {
            var copy = inst
            copy.dst = function.addValue(function.values[inst.dst])
            let number = cast(u32, .code.count)
            .code.add(copy)
            .blockOf.add(target)
            .next.add(.firstNew[target])
            .firstNew[target] = number
            .writes.add(1)
            .homes.add(number)
            .firstUse.add(NoValue)
            var use = first
            while use != NoValue
            {
                let user = .uses[use]
                if .blockOf[user.inst] != NoValue and graph.dominates(target, .blockOf[user.inst])
                {
                    visitReads(function, ref .code[user.inst])
                    {
                        if deref operand == inst.dst
                        {
                            deref operand = copy.dst
                        }
                    }

                    .uses.add(SinkItem{user.inst, .firstUse[copy.dst]})
                    .firstUse[copy.dst] = cast(u32, .uses.count) - 1
                }

                use = user.next
            }

            .addUses(function, number)
        }
    }

    mtd rebuild(function: *IrFunction)
    {
        let count = cast(u32, function.code.count)
        .out.clear()
        .out.reserve(.code.count)
        for ref block, b in function.blocks
        {
            let first = cast(u32, .out.count)
            var at    = .firstNew[b]
            while at != NoValue
            {
                .out.add(.code[at])
                at = .next[at - count]
            }

            for i in block.first until block.first + block.count where .blockOf[i] != NoValue
            {
                .out.add(.code[i])
            }

            deref block = IrBlock{first, cast(u32, .out.count) - first}
        }

        swap(ref function.code, ref .out)
    }
}

// Tells whether `user` is in no loop that `block` is not in too.
private func isOutside(graph: *const FlowGraph, block, user: u32)->bool
{
    let loop = graph.loopOf[user]
    return loop == NoValue or graph.loopOf[block] != NoValue and isInside(graph, graph.loopOf[block], loop)
}
