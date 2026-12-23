#global internal

using Core

// Writes the short loops that always turn the same few times without a loop.
//
// The blocks are copied once for each turn, with the same values: the numbering of the values, which
// comes next, sees a constant in the counter of each copy.
struct LoopUnfolder
{
    private
    {
        turns:    Array!{u32}     // Times each loop turns, or zero to leave it alone
        newIndex: Array!{u32}     // Position of the first copy of each block
        lastOf:   Array!{u32}     // Last block of each loop
        sizes:    Array!{u32}     // Number of blocks of each loop
        firstOf:  Array!{u32}     // First block of each loop
        nextOf:   Array!{u32}     // Block of the same loop after each one
        rank:     Array!{u32}     // Position of each block among the ones of its loop
        writes:   Array!{u32}     // Number of definitions of each value
        earlier:  Array!{u32}     // First of them, as an index in the code
        writer:   Array!{u32}     // Last of them
        blockOf:  Array!{u32}     // Block of each instruction
        code:     Array!{IrInst}
        blocks:   Array!{IrBlock}
    }
}

private const MaxTurns        = 8_u32
private const MaxUnfoldedLoop = 96_u32

impl LoopUnfolder
{
    // Unfolds the loops of `function`, and tells whether there was one. `graph` must know the loops.
    mtd run(function: *IrFunction, graph: *const FlowGraph)->bool
    {
        if not graph.loops.count
        {
            return false
        }

        .findWriters(function)
        .measure(function, graph)
        var found = false
        for i in cast(u32, graph.loops.count) where .turns[i]
        {
            .turns[i] = .countTurns(function, graph, i)
            found     = found or .turns[i] != 0
        }

        if found
        {
            .rebuild(function, graph)
        }

        return found
    }
}

// Analysis.
private impl LoopUnfolder
{
    mtd findWriters(function: *IrFunction)
    {
        reset(ref .writes, function.values.count, 0)
        reset(ref .earlier, function.values.count, NoValue)
        reset(ref .writer, function.values.count, NoValue)
        reset(ref .blockOf, function.code.count, 0)
        for i in function.paramCount
        {
            .writes[i] = 1
        }

        for block, b in function.blocks
        {
            for at in block.first until block.first + block.count
            {
                .blockOf[at] = cast(u32, b)
                let inst     = ref function.code[at]
                if writesValue(inst)
                {
                    if .writer[inst.dst] == NoValue
                    {
                        .earlier[inst.dst] = at
                    }

                    .writes[inst.dst] += 1
                    .writer[inst.dst] = at
                }
            }
        }
    }

    // Sets one turn to the loops that have no loop inside, no call, and few instructions.
    mtd measure(function: *IrFunction, graph: *const FlowGraph)
    {
        reset(ref .turns, graph.loops.count, 1)
        reset(ref .sizes, graph.loops.count, 0)
        reset(ref .firstOf, graph.loops.count, NoValue)
        reset(ref .lastOf, graph.loops.count, NoValue)
        reset(ref .nextOf, function.blocks.count, NoValue)
        reset(ref .rank, function.blocks.count, 0)
        for loop in graph.loops where loop.parent != NoValue
        {
            .turns[loop.parent] = 0
        }

        for block, b in function.blocks
        {
            let loop = graph.loopOf[b]
            if loop == NoValue
            {
                continue
            }

            deref (.sizes[loop] ? ref .nextOf[.lastOf[loop]] : ref .firstOf[loop]) = cast(u32, b)
            .rank[b]      = .sizes[loop]
            .sizes[loop]  += 1
            .lastOf[loop] = cast(u32, b)
            for at in block.first until block.first + block.count
            {
                // The arguments of a call are a list, which each copy would need.
                let traits = traitsOf(function.code[at].op)
                if traits & .ReadsList
                {
                    .turns[loop] = 0
                }
            }
        }
    }

    // Returns how many times `loop` turns, when it is known, small, and worth a copy for each time.
    mtd countTurns(function: *IrFunction, graph: *const FlowGraph, loop: u32)->u32
    {
        let header = graph.loops[loop].header
        var latch  = NoValue
        for from in graph.predecessorsOf(header) where graph.dominates(header, from)
        {
            if latch != NoValue
            {
                return 0
            }

            latch = from
        }

        if latch == NoValue
        {
            return 0
        }

        let last = deref function.terminatorOf(latch)
        if last.op != .Branch or last.a == last.b or .writes[last.dst] != 1
        {
            return 0
        }

        let testAt = .writer[last.dst]
        let test   = function.code[testAt]
        if .blockOf[testAt] != latch or not (traitsOf(test.op) & .Compares) or not isInteger(test.type)
        {
            return 0
        }

        // One side is a constant, and the other one the counter once it has grown.
        var limit: u64
        let isLast = .constantOf(function, test.b, ref limit)
        if not isLast and not .constantOf(function, test.a, ref limit)
        {
            return 0
        }

        var value: u64
        var step:  u64
        if not .findCounter(function, graph, loop, latch, isLast ? test.a : test.b, testAt, ref value, ref step)
        {
            return 0
        }

        let stays = last.a == header
        for turn in 1 to MaxTurns
        {
            value = (value + #wrap step) & maskOf(test.type)
            if (isLast ? compares(test.op, test.type, value, limit) : compares(test.op, test.type, limit, value)) != stays
            {
                return .isSmall(function, loop, turn) ? turn : 0
            }
        }

        return 0
    }

    mtd isSmall(function: *IrFunction, loop, turns: u32)->bool
    {
        var size = 0_u32
        var b    = .firstOf[loop]
        while b != NoValue
        {
            let block = function.blocks[b]
            b = .nextOf[b]
            for at in block.first until block.first + block.count
            {
                let op = function.code[at].op
                size += op == .Nop or op == .Const or op == .Copy ? 0 : 1
            }
        }

        return size <= MaxUnfoldedLoop / turns
    }

    // Finds what `tested`, read by the instruction at `testAt`, is the next value of: a counter that starts
    // at constant `start` and takes `step` more at each turn.
    mtd findCounter(function: *IrFunction, graph: *const FlowGraph, loop, latch, tested, testAt: u32, start, step: *u64)->bool
    {
        var counter = tested
        var sum     = tested
        if .writes[tested] == 1
        {
            // The sum itself is tested. The counter is what it adds to.
            let at = .writer[tested]
            if at == NoValue or function.code[at].op != .Add
            {
                return false
            }

            counter = .writes[function.code[at].a] == 2 ? function.code[at].a : function.code[at].b
        }

        if .writes[counter] != 2 or counter < function.paramCount
        {
            return false
        }

        // One definition is in the loop, and the other one just before.
        var inner = .writer[counter]
        var outer = .earlier[counter]
        if graph.loopOf[.blockOf[inner]] != loop
        {
            swap(ref inner, ref outer)
        }

        if graph.loopOf[.blockOf[inner]] != loop
        {
            return false
        }

        let header = graph.loops[loop].header
        let entry  = .blockOf[outer]
        if graph.loopOf[entry] != graph.loops[loop].parent or
           not graph.dominates(entry, header) or
           not graph.dominates(.blockOf[inner], latch)
        {
            return false
        }

        var change = function.code[inner]
        if change.op == .Copy
        {
            // The sum must read the counter of this turn, and be the only one.
            sum = change.a
            let at = .writer[sum]
            if .writes[sum] != 1 or at == NoValue or graph.loopOf[.blockOf[at]] != loop
            {
                return false
            }

            change = function.code[at]
        }

        if change.op != .Add or change.type != function.values[counter]
        {
            return false
        }

        if tested == counter ? .blockOf[inner] != latch or inner > testAt : tested != sum
        {
            return false
        }

        let isFirst = change.a == counter
        if not isFirst and change.b != counter
        {
            return false
        }

        if not .constantOf(function, isFirst ? change.b : change.a, step)
        {
            return false
        }

        let first = function.code[outer]
        if first.op == .Const
        {
            deref start = first.imm & maskOf(first.type)
            return true
        }

        return first.op == .Copy and .constantOf(function, first.a, start)
    }

    mtd constantOf(function: *IrFunction, value: u32, bits: *u64)->bool
    {
        if .writes[value] != 1 or .writer[value] == NoValue
        {
            return false
        }

        let inst = ref function.code[.writer[value]]
        if inst.op != .Const
        {
            return false
        }

        deref bits = inst.imm & maskOf(inst.type)
        return true
    }
}

// The new code.
private impl LoopUnfolder
{
    mtd rebuild(function: *IrFunction, graph: *const FlowGraph)
    {
        // The other copies of the blocks of a loop come after its last block.
        reset(ref .newIndex, function.blocks.count, 0)
        var next = 0_u32
        for i in cast(u32, function.blocks.count)
        {
            .newIndex[i] = next
            next         += 1
            let loop     = graph.loopOf[i]
            if loop != NoValue and .turns[loop] and .lastOf[loop] == i
            {
                next += (.turns[loop] - 1) * .sizes[loop]
            }
        }

        .code.clear()
        .blocks.clear()
        for i in cast(u32, function.blocks.count)
        {
            .copyBlock(function, graph, i, 0)
            let loop = graph.loopOf[i]
            if loop == NoValue or not .turns[loop] or .lastOf[loop] != i
            {
                continue
            }

            for turn in 1 until .turns[loop]
            {
                var k = .firstOf[loop]
                while k != NoValue
                {
                    .copyBlock(function, graph, k, turn)
                    k = .nextOf[k]
                }
            }
        }

        swap(ref function.code, ref .code)
        swap(ref function.blocks, ref .blocks)
    }

    mtd copyBlock(function: *IrFunction, graph: *const FlowGraph, index, turn: u32)
    {
        let block = function.blocks[index]
        let first = cast(u32, .code.count)
        .code.add(rangeOf(ref function.code, block.first, block.count))
        .blocks.add(IrBlock{first, block.count})

        let last = .code.backPtr()
        let loop = graph.loopOf[index]
        if loop == NoValue or not .turns[loop]
        {
            if last.op == .Jump or last.op == .Branch
            {
                last.a = .newIndex[last.a]
            }

            if last.op == .Branch
            {
                last.b = .newIndex[last.b]
            }

            return
        }

        let header = graph.loops[loop].header
        if last.op == .Branch and (last.a == header or last.b == header)
        {
            // The number of turns tells where the test goes.
            let exit   = last.a == header ? last.b : last.a
            let isLast = turn == .turns[loop] - 1
            deref last = IrInst{.Jump, .Void, NoValue, isLast ? .newIndex[exit] : .copyOf(graph, loop, header, turn + 1), NoValue, last.position, 0}
            return
        }

        if last.op == .Jump or last.op == .Branch
        {
            last.a = .copyOf(graph, loop, last.a, turn)
        }

        if last.op == .Branch
        {
            last.b = .copyOf(graph, loop, last.b, turn)
        }
    }

    // Returns where the copy of `block` for `turn` is.
    mtd copyOf(graph: *const FlowGraph, loop, block, turn: u32)->u32
    {
        if graph.loopOf[block] != loop or not turn
        {
            return .newIndex[block]
        }

        return .newIndex[.lastOf[loop]] + 1 + (turn - 1) * .sizes[loop] + .rank[block]
    }
}

// Returns whether comparison `op` of two integers of type `type` is true.
private func compares(op: IrOp, type: IrType, a, b: u64)->bool
{
    switch op
    {
    case .Eq:  return a == b
    case .Ne:  return a != b
    case .LtU: return a < b
    case .LeU: return a <= b
    case .LtS: return signedOf(a, type) < signedOf(b, type)
    case .LeS: return signedOf(a, type) <= signedOf(b, type)
    default:   return false
    }
}
