#global internal

using Core

// Moves the test of the loops from their start to their end.
//
// A loop that tests its condition first runs two jumps for each turn. The test is copied before the
// loop, where it guards the first turn, and the original goes after the body, which is then only
// reached when it runs. Besides the jump, this makes the first block of the body run whenever the
// loop does, so what it computes can leave the loop.
struct LoopRotator
{
    isForDevice: bool     // Only the loops that need no guard change: a device tests each turn as fast at both ends

    private
    {
        guards:    Array!{u32}     // Index of the copy of each rotated header, or `NoValue`
        followers: Array!{u32}     // First header to store after each block, as linked lists
        nextOf:    Array!{u32}
        stack:     Array!{u32}
        newIndex:  Array!{u32}
        writes:    Array!{u32}      // Number of definitions of each value
        homes:     Array!{u32}      // Block of the last one
        isFixed:   Array!{bool}     // Instructions of the headers that give the same result at each turn
        code:      Array!{IrInst}
        blocks:    Array!{IrBlock}
    }
}

private const MaxHeaderSize = 10_u32

impl LoopRotator
{
    // Rotates the loops of `function`, and tells whether there was one. `graph` must know the loops.
    mtd run(function: *IrFunction, graph: *const FlowGraph)->bool
    {
        reset(ref .guards, function.blocks.count, NoValue)
        reset(ref .followers, function.blocks.count, NoValue)
        reset(ref .nextOf, function.blocks.count, NoValue)

        var found = false
        for loop, i in graph.loops where .canRotate(function, graph, loop.header, cast(u32, i))
        {
            // The header goes after the last block that jumps back to it.
            var last = 0_u32
            for latch in graph.predecessorsOf(loop.header) where graph.dominates(loop.header, latch)
            {
                last = Swag.max(last, latch)
            }

            // The first ones are inner loops, which end first.
            var link = ref .followers[last]
            while deref link != NoValue
            {
                link = ref .nextOf[deref link]
            }

            deref link = loop.header
            .guards[loop.header] = 0
            found      = true
        }

        if found
        {
            .rebuild(function, graph)
        }

        return found
    }
}

private impl LoopRotator
{
    mtd canRotate(function: *IrFunction, graph: *const FlowGraph, header, loop: u32)->bool
    {
        let block = function.blocks[header]
        let last  = function.terminatorOf(header)
        if block.count > MaxHeaderSize or last.op != .Branch
        {
            return false
        }

        // One way must leave the loop, and the other one must go to another block of it.
        let staysA = graph.isInLoop(last.a, loop)
        let staysB = graph.isInLoop(last.b, loop)
        if staysA == staysB or (staysA ? last.a : last.b) == header
        {
            return false
        }

        for at in block.first until block.first + block.count - 1 where traitsOf(function.code[at].op) & .Effect
        {
            return false
        }

        return not .isForDevice or .isFirstKnown(function, graph, header, loop)
    }

    // Tells whether the test of a loop only reads constants on the first turn.
    mtd isFirstKnown(function: *IrFunction, graph: *const FlowGraph, header, loop: u32)->bool
    {
        let block = function.blocks[header]
        let test  = block.count >= 2 ? ref function.code[block.first + block.count - 2] : null
        if not test or
           not (traitsOf(test.op) & .Compares) or
           test.dst != function.terminatorOf(header).dst
        {
            return false
        }

        for value in [test.a, test.b]
        {
            if not .startsConstant(function, graph, loop, value)
            {
                return false
            }
        }

        return true
    }

    // Tells whether `value` is a constant when `loop` starts.
    mtd startsConstant(function: *IrFunction, graph: *const FlowGraph, loop, value: u32, depth = 0_u32)->bool
    {
        const MaxDepth = 4_u32
        var found = false
        for ref block, i in function.blocks where depth != MaxDepth and value >= function.paramCount
        {
            for ref inst in function.code.toSlice()[block.first until block.first + block.count] where writesValue(inst) and inst.dst == value
            {
                let isStart = inst.op == .Const or inst.op == .Copy and .startsConstant(function, graph, loop, inst.a, depth + 1)
                if not isStart and not graph.isInLoop(cast(u32, i), loop)
                {
                    return false
                }

                found = found or isStart
            }
        }

        return found
    }

    mtd rebuild(function: *IrFunction, graph: *const FlowGraph)
    {
        .placeBlocks(function)
        .findFixed(function, graph)
        .code.clear()
        for ref it in .blocks
        {
            // `first` is the old block here, and `count` tells whether this is the guard.
            let old     = it.first
            let isGuard = it.count != 0
            let block   = function.blocks[old]
            let first   = cast(u32, .code.count)
            for at in block.first until block.first + block.count
            {
                // The guard comes before everything else: a second definition of what never changes would
                // make a variable of it.
                let inst = function.code[at]
                if isGuard or .guards[old] == NoValue or not .isFixed[at]
                {
                    deref append(ref .code) = inst
                }
            }

            deref it = IrBlock{first, cast(u32, .code.count) - first}

            let last = .code.backPtr()
            if last.op == .Jump or last.op == .Branch
            {
                last.a = .targetOf(graph, old, isGuard, last.a)
            }

            if last.op == .Branch
            {
                last.b = .targetOf(graph, old, isGuard, last.b)
            }
        }

        swap(ref function.code, ref .code)
        swap(ref function.blocks, ref .blocks)
    }

    // Finds what the headers of the rotated loops compute from values that their loop never changes.
    mtd findFixed(function: *IrFunction, graph: *const FlowGraph)
    {
        reset(ref .writes, function.values.count, 0)
        reset(ref .homes, function.values.count, NoValue)
        reset(ref .isFixed, function.code.count, false)
        for ref block, i in function.blocks
        {
            for ref inst in function.code.toSlice()[block.first until block.first + block.count] where writesValue(inst)
            {
                .writes[inst.dst] += 1
                .homes[inst.dst]  = cast(u32, i)
            }
        }

        for loop, i in graph.loops where .guards[loop.header] != NoValue
        {
            let block = function.blocks[loop.header]
            for at in block.first until block.first + block.count - 1
            {
                let inst = ref function.code[at]
                if not writesValue(inst) or .writes[inst.dst] != 1 or traitsOf(inst.op) & .Effect
                {
                    continue
                }

                var isFixed = not (traitsOf(inst.op) & .LoadsMemory) or
                              (inst.op == .Load and not hasEffect(function, graph, cast(u32, i)))
                visitReads(function, inst)
                {
                    isFixed = isFixed and not .changesIn(function, graph, cast(u32, i), deref operand)
                }

                .isFixed[at] = isFixed
            }
        }
    }

    // Tells whether `loop` changes `value`.
    mtd changesIn(function: *IrFunction, graph: *const FlowGraph, loop, value: u32)->bool
    {
        let home = .homes[value]
        if home == NoValue
        {
            return false
        }

        if graph.isInLoop(home, loop)
        {
            // What its header computes from the same values stays the same.
            let header = function.blocks[graph.loops[loop].header]
            for at in header.first until header.first + header.count where .isFixed[at] and function.code[at].dst == value
            {
                return false
            }

            return true
        }

        if .writes[value] == 1
        {
            return false
        }

        for ref block, i in function.blocks where graph.isInLoop(cast(u32, i), loop)
        {
            for ref inst in function.code.toSlice()[block.first until block.first + block.count] where writesValue(inst) and inst.dst == value
            {
                return true
            }
        }

        return false
    }

    // Lists the blocks in their new order.
    mtd placeBlocks(function: *IrFunction)
    {
        reset(ref .newIndex, function.blocks.count, NoValue)
        .blocks.clear()
        for i in cast(u32, function.blocks.count)
        {
            if .guards[i] != NoValue
            {
                .guards[i] = cast(u32, .blocks.count)
                deref append(ref .blocks) = IrBlock{i, 1}
            }
            else
            {
                .newIndex[i] = cast(u32, .blocks.count)
                deref append(ref .blocks) = IrBlock{i, 0}
            }

            // Places the headers that follow this block, then the ones that follow them.
            deref append(ref .stack) = .followers[i]
            while .stack.count != 0
            {
                let header = .stack.popBack()
                if header != NoValue
                {
                    .newIndex[header]         = cast(u32, .blocks.count)
                    deref append(ref .blocks) = IrBlock{header, 0}
                    deref append(ref .stack)  = .nextOf[header]
                    deref append(ref .stack)  = .followers[header]
                }
            }
        }
    }

    // Returns where a jump from the old block `from` to the old block `target` goes now.
    mtd targetOf(graph: *const FlowGraph, from: u32, isGuard: bool, target: u32)->u32
    {
        if .guards[target] == NoValue
        {
            return .newIndex[target]
        }

        // Only what jumps back to the header of a loop goes to its test.
        let isBack = graph.dominates(target, from) and not (isGuard and from == target)
        return isBack ? .newIndex[target] : .guards[target]
    }
}

// Tells whether something in `loop` can write the memory.
private func hasEffect(function: *IrFunction, graph: *const FlowGraph, loop: u32)->bool
{
    for ref block, i in function.blocks where graph.isInLoop(cast(u32, i), loop)
    {
        for ref inst in function.code.toSlice()[block.first until block.first + block.count - 1] where traitsOf(inst.op) & .Effect
        {
            return true
        }
    }

    return false
}
