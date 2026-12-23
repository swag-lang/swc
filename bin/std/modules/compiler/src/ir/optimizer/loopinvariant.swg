#global internal

using Core

// Moves out of the loops the computations that give the same result at each turn.
//
// A computation goes directly before the outermost loop where its operands do not change. Only what
// cannot trap moves, since it then runs even if the loop would not have reached it. A load also
// needs a loop that does not write memory, and an address that is read in any case.
struct LoopInvariantMover
{
    private
    {
        definitions: Definitions
        writers:     Array!{Merge}     // Blocks that define each variable, as linked lists
        firstWriter: Array!{u32}
        home:        Array!{u32}      // Innermost loop around the definition of each value
        isChanging:  Array!{bool}     // Loops that write memory
        moved:       Array!{MovedInst}
        lastMoved:   Array!{u32}     // Last instruction moved before each loop
        firstMoved:  Array!{u32}
        newIndex:    Array!{u32}
        landing:     Array!{u32}     // Block added before each loop, or `NoValue`
        loopAt:      Array!{u32}     // Loop each block is the header of, or `NoValue`
        code:        Array!{IrInst}
        blocks:      Array!{IrBlock}
    }
}

// A variable written in more places is taken for one that changes.
private const MaxWriters = 32

private struct MovedInst
{
    inst: IrInst
    next: u32
}

impl LoopInvariantMover
{
    // Moves what can be moved, and tells whether something was. `graph` must know the loops.
    mtd run(function: *IrFunction, graph: *const FlowGraph)->bool
    {
        if graph.loops.count == 0
        {
            return false
        }

        .prepare(function, graph)
        for block in graph.order where graph.loopOf[block] != NoValue
        {
            let range   = function.blocks[block]
            var certain = true
            for at in range.first until range.first + range.count
            {
                let inst = ref function.code[at]
                let loop = .outermostLoop(function, graph, inst, block, certain)
                if traitsOf(inst.op) & .Divides
                {
                    certain = false
                }

                if loop != NoValue
                {
                    .move(graph, inst, loop)
                }
            }
        }

        if .moved.count == 0
        {
            return false
        }

        .rebuild(function, graph)
        return true
    }
}

private impl LoopInvariantMover
{
    mtd prepare(function: *IrFunction, graph: *const FlowGraph)
    {
        .definitions.build(function, graph)
        reset(ref .firstWriter, function.values.count, NoValue)
        reset(ref .home, function.values.count, NoValue)
        reset(ref .isChanging, graph.loops.count, false)
        reset(ref .firstMoved, graph.loops.count, NoValue)
        reset(ref .lastMoved, graph.loops.count, NoValue)
        .writers.clear()
        .moved.clear()

        for ref block, i in function.blocks where graph.loopOf[i] != NoValue
        {
            let loop = graph.loopOf[i]
            for at in block.first until block.first + block.count
            {
                let inst = ref function.code[at]
                if inst.op != .Prefetch and
                   traitsOf(inst.op) & .Effect and
                   not (traitsOf(inst.op) & .Ends)
                {
                    .isChanging[loop] = true
                }

                if not writesValue(inst)
                {
                    continue
                }

                .home[inst.dst] = loop
                if .definitions.isVariable[inst.dst]
                {
                    .writers.add(Merge{loop, .firstWriter[inst.dst]})
                    .firstWriter[inst.dst] = cast(u32, .writers.count - 1)
                }
            }
        }

        // The loops come after the ones they contain.
        for ref loop, i in graph.loops where .isChanging[i] and loop.parent != NoValue
        {
            .isChanging[loop.parent] = true
        }
    }

    // Tells whether `value` holds the same thing during all the turns of `loop`.
    mtd isInvariant(graph: *const FlowGraph, value, loop: u32)->bool
    {
        if not .definitions.isVariable[value]
        {
            return not isInside(graph, .home[value], loop)
        }

        var writer = .firstWriter[value]
        var count  = 0
        while writer != NoValue
        {
            count += 1
            if count > MaxWriters or isInside(graph, .writers[writer].value, loop)
            {
                return false
            }

            writer = .writers[writer].next
        }

        return true
    }

    // Returns the outermost loop that `inst` can leave, or `NoValue`.
    mtd outermostLoop(function: *IrFunction, graph: *const FlowGraph, inst: *IrInst, block: u32, certain: bool)->u32
    {
        let traits = traitsOf(inst.op)
        if not (traits & .Writes) or traits & .Effect or .definitions.isVariable[inst.dst]
        {
            return NoValue
        }

        if traits & .Divides and not .hasSafeDivisor(function, inst)
        {
            return NoValue
        }

        var best = NoValue
        var loop = graph.loopOf[block]
        while loop != NoValue
        {
            if traits & .LoadsMemory
            {
                // The first block of a loop runs whenever the loop is reached.
                let isRead = certain and graph.loops[loop].header == block or .isValidAddress(function, inst)
                if .isChanging[loop] or not isRead
                {
                    break
                }
            }

            var invariant = true
            visitReads(function, inst)
            {
                if invariant and not .isInvariant(graph, deref operand, loop)
                {
                    invariant = false
                }
            }

            if not invariant
            {
                break
            }

            best = loop
            loop = graph.loops[loop].parent
        }

        return best
    }

    mtd hasSafeDivisor(function: *IrFunction, inst: *const IrInst)->bool
    {
        let at = .definitions.at[inst.b]
        return .definitions.writes[inst.b] == 1 and
               at != NoValue and
               not trapsWithDivisor(inst, ref function.code[at])
    }

    // Tells whether a load reads inside of a stack variable, at an offset known now.
    mtd isValidAddress(function: *IrFunction, inst: *const IrInst)->bool
    {
        let at = .definitions.at[inst.a]
        if inst.op != .Load or
           .definitions.writes[inst.a] != 1 or
           at == NoValue or
           function.code[at].op != .SlotAddress
        {
            return false
        }

        let address = ref function.code[at]
        let size    = cast(u64, function.slots[address.a].size)
        let offset  = address.imm + #wrap inst.imm
        return offset <= size and sizeOf(inst.type) <= size - offset
    }

    mtd move(graph: *const FlowGraph, inst: *IrInst, loop: u32)
    {
        let index = cast(u32, .moved.count)
        .moved.add(MovedInst{deref inst, NoValue})
        if .lastMoved[loop] == NoValue
        {
            .firstMoved[loop] = index
        }
        else
        {
            .moved[.lastMoved[loop]].next = index
        }

        .lastMoved[loop] = index
        .home[inst.dst]  = graph.loops[loop].parent
        deref inst       = {op: .Nop, dst: NoValue}
    }

    // Adds a block before each loop that something leaves.
    mtd rebuild(function: *IrFunction, graph: *const FlowGraph)
    {
        reset(ref .newIndex, function.blocks.count, NoValue)
        reset(ref .landing, graph.loops.count, NoValue)
        reset(ref .loopAt, function.blocks.count, NoValue)
        for ref loop, i in graph.loops
        {
            .loopAt[loop.header] = cast(u32, i)
        }

        var count = 0_u32
        for i in function.blocks.count
        {
            let loop = .loopAt[i]
            if loop != NoValue and .firstMoved[loop] != NoValue
            {
                .landing[loop] = count
                count += 1
            }

            .newIndex[i] = count
            count        += 1
        }

        .code.clear()
        .blocks.clear()
        for ref block, i in function.blocks
        {
            let loop  = .loopAt[i]
            var first = cast(u32, .code.count)
            if loop != NoValue and .landing[loop] != NoValue
            {
                var at = .firstMoved[loop]
                while at != NoValue
                {
                    .code.add(.moved[at].inst)
                    at = .moved[at].next
                }

                .code.add(IrInst{op: .Jump, dst: NoValue, a: .newIndex[i]})
                .blocks.add(IrBlock{first, cast(u32, .code.count) - first})
                first = cast(u32, .code.count)
            }

            for at in block.first until block.first + block.count where function.code[at].op != .Nop
            {
                .code.add(function.code[at])
            }

            let last = .code.backPtr()
            if last.op == .Jump or last.op == .Branch
            {
                last.a = .targetOf(graph, cast(u32, i), last.a)
            }

            if last.op == .Branch
            {
                last.b = .targetOf(graph, cast(u32, i), last.b)
            }

            .blocks.add(IrBlock{first, cast(u32, .code.count) - first})
        }

        swap(ref function.code, ref .code)
        swap(ref function.blocks, ref .blocks)
    }

    // Returns the new index of `target`, or the block before its loop when `from` enters that loop.
    mtd targetOf(graph: *const FlowGraph, from, target: u32)->u32
    {
        let loop = .loopAt[target]
        if loop != NoValue and .landing[loop] != NoValue and not graph.dominates(target, from)
        {
            return .landing[loop]
        }

        return .newIndex[target]
    }
}

// Tells whether `inner` is `loop` or one of the loops inside of it.
func isInside(graph: *const FlowGraph, inner, loop: u32)->bool
{
    // A loop comes after the ones it contains, so the search can stop early.
    var at = inner
    while at != NoValue and at < loop
    {
        at = graph.loops[at].parent
    }

    return at == loop
}
