#global internal

using Core

// Moves out of the loops the computations that give the same result at each turn.
//
// A computation goes directly before the outermost loop where its operands do not change. A possible trap
// moves only if it runs first whenever the loop is reached. A load also
// needs a loop that does not write what it reads, and an address that is read in any case.
//
// In `(x * a) * b`, when only `x` changes, nothing can leave. Written `x * (a * b)`, a product does. In the same way,
// `c ? 0 : x` becomes `x & mask` when only `x` changes.
//
// What leaves a loop holds a register during all of its turns. A device has few of them for each invocation, and runs fewer
// invocations at once when they need more. There a computation stays in a long loop, where it costs little beside the rest. A
// load still leaves it, with what computes its address.
struct LoopInvariantMover
{
    isForDevice: bool

    private
    {
        definitions: maybe *Definitions
        writers:     Array!{Merge}     // Blocks that define each variable, as linked lists
        firstWriter: Array!{u32}
        home:        Array!{u32}     // Innermost loop around the definition of each value
        stores:      LoopStores
        moved:       Array!{MovedInst}
        lastMoved:   Array!{u32}     // Last instruction moved before each loop
        firstMoved:  Array!{u32}
        newIndex:    Array!{u32}
        landing:     Array!{u32}     // Block added before each loop, or `NoValue`
        loopAt:      Array!{u32}     // Loop each block is the header of, or `NoValue`
        reads:       Array!{u32}     // Number of reads of each value, once something needs it
        sizes:       Array!{u32}     // For a device, operations of each loop, with those of the loops inside of it
        stayed:      Array!{u32}     // For a device, the loop that a value could leave and did not, or `NoValue`
        code:        Array!{IrInst}
        blocks:      Array!{IrBlock}
    }
}

// A variable written in more places is taken for one that changes.
private const MaxWriters = 32

// Operations of a loop that keeps its computations on a device.
private const LongLoop = 256_u32

private struct MovedInst
{
    inst: IrInst
    next: u32
}

impl LoopInvariantMover
{
    // Moves what can be moved, and tells whether something was. `graph` must know the loops.
    // `places` tells where the variables of the module are.
    mtd run(function: *IrFunction, places: [..] const KeptPlace, graph: *FlowGraph)->bool
        where ends .moved
        where ends .reads
    {
        if graph.loops.count == 0
        {
            return false
        }

        .prepare(function, graph)
        .stores.prepare(function, places, graph)
        for block in graph.order where graph.loopOf[block] != NoValue
        {
            let range   = function.blocks[block]
            var certain = true
            for at in range.first until range.first + range.count
            {
                let inst = ref function.code[at]
                .groupInvariants(function, graph, inst, block)
                .maskSelection(function, graph, inst, block)
                let loop = .outermostLoop(function, graph, inst, at, block, certain)
                if traitsOf(inst.op) & .Divides
                {
                    certain = false
                }

                if loop == NoValue or .isFreeTest(function, inst, block)
                {
                    continue
                }

                if .isForDevice and .staysInLoop(function, graph, inst, block, loop)
                {
                    continue
                }

                .move(graph, inst, loop)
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
    mtd prepare(function: *IrFunction, graph: *FlowGraph)
    {
        .definitions = graph.describeValues(function)
        reset(ref .firstWriter, function.values.count, NoValue)
        reset(ref .home, function.values.count, NoValue)
        reset(ref .firstMoved, graph.loops.count, NoValue)
        reset(ref .lastMoved, graph.loops.count, NoValue)
        .writers.clear()
        .moved.clear()
        .reads.clear()
        if .isForDevice
        {
            reset(ref .stayed, function.values.count, NoValue)
            .measureLoops(function, graph)
        }

        for ref block, i in function.blocks where graph.loopOf[i] != NoValue
        {
            let loop = graph.loopOf[i]
            for at in block.first until block.first + block.count
            {
                let inst = ref function.code[at]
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
    }

    mtd measureLoops(function: *IrFunction, graph: *const FlowGraph)
    {
        reset(ref .sizes, graph.loops.count, 0)
        for ref block, i in function.blocks where graph.loopOf[i] != NoValue
        {
            .sizes[graph.loopOf[i]] += block.count
        }

        // A loop comes after the ones that it contains.
        for ref loop, i in graph.loops where loop.parent != NoValue
        {
            .sizes[loop.parent] += .sizes[i]
        }
    }

    // Keeps in a long loop what `inst` computes, or takes out of it, before a load, what gives its address.
    //
    // `loop` is the outermost one that it can leave.
    mtd staysInLoop(function: *IrFunction, graph: *const FlowGraph, inst: *IrInst, block, loop: u32)->bool
    {
        let traits = traitsOf(inst.op)
        if not (traits & .LoadsMemory) and .sizes[loop] > LongLoop
        {
            // It can still leave the short ones that are inside.
            var short = NoValue
            var at    = graph.loopOf[block]
            while at != loop and .sizes[at] <= LongLoop
            {
                short = at
                at    = graph.loops[at].parent
            }

            .stayed[inst.dst] = loop
            if short != NoValue
            {
                .takeOperands(function, graph, inst, short)
                .move(graph, inst, short)
            }

            return true
        }

        .takeOperands(function, graph, inst, loop)
        return false
    }

    // Takes out of `loop` the operands of `inst` that stayed in it.
    mtd takeOperands(function: *IrFunction, graph: *const FlowGraph, inst: *IrInst, loop: u32)
    {
        visitReads(function, inst)
        {
            let value = deref operand
            if .stayed[value] != NoValue and isInside(graph, .home[value], loop)
            {
                let def = ref function.code[.definitions!.at[value]]
                if def.op == .Nop
                {
                    // Already queued outside a shorter inner loop. Restore the
                    // definition before visiting its operands: recursion can
                    // grow .moved, and the old landing must not emit it again.
                    swap(def, ref .moved[def.detail].inst)
                }

                .takeOperands(function, graph, def, loop)
                .move(graph, def, loop)
            }
        }
    }

    // Tells whether `value` holds the same thing during all the turns of `loop`.
    mtd isInvariant(graph: *const FlowGraph, value, loop: u32)->bool
    {
        if not .definitions!.isVariable[value]
        {
            return not isInside(graph, .home[value], loop) or
                   .isForDevice and
                   .stayed[value] != NoValue and
                   isInside(graph, loop, .stayed[value])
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

    // Returns the outermost loop that `inst` can leave, or `NoValue`. `at` is its place, or `NoValue` for a new one.
    mtd outermostLoop(function: *IrFunction, graph: *const FlowGraph, inst: *IrInst, at, block: u32, certain: bool)->u32
    {
        let traits = traitsOf(inst.op)
        if not (traits & .Writes) or traits & .Effect or .definitions!.isVariable[inst.dst]
        {
            return NoValue
        }

        let canTrap = traits & .Divides and not .hasSafeDivisor(function, inst)
        if canTrap
        {
            if .isForDevice or not certain or at == NoValue
            {
                return NoValue
            }

            // Do not change what is visible if the divisor is zero.
            for i in function.blocks[block].first until at
            {
                if traitsOf(function.code[i].op) & (.LoadsMemory | .Effect)
                {
                    return NoValue
                }
            }
        }

        let hasGuard = isOptional(inst)
        var best     = NoValue
        var loop     = graph.loopOf[block]
        while loop != NoValue
        {
            // What tells that the processor has the operation can be in the loop.
            if (hasGuard or canTrap) and graph.loops[loop].header != block
            {
                break
            }

            if traits & .LoadsMemory
            {
                // The first block of a loop runs whenever the loop is reached.
                let isRead = certain and graph.loops[loop].header == block or .isValidAddress(function, inst)
                if not isRead or at == NoValue or .stores.canChange(loop, at)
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

    // Makes `(x op a) op b` compute `a op b` before the loop, when only `x` changes in it.
    //
    // Sums and differences go together: `a - (b - x)` is `x + (a - b)`. Sums of addresses are the work of
    // [[Compiler.IndexSimplifier]].
    mtd groupInvariants(function: *IrFunction, graph: *const FlowGraph, inst: *IrInst, block: u32)
    {
        switch inst.op
        {
        case .Add, .Sub:
            if inst.type == .I64
            {
                return
            }

        case .Mul, .And, .Or, .Xor:
            break

        default:
            return
        }

        if not isInteger(inst.type) or .definitions!.isVariable[inst.dst]
        {
            return
        }

        let loop = graph.loopOf[block]
        if .isForDevice and .sizes[loop] > LongLoop
        {
            return
        }

        let isFirst = .isInvariant(graph, inst.a, loop)
        if isFirst == .isInvariant(graph, inst.b, loop)
        {
            return
        }

        let kept  = isFirst ? inst.a : inst.b
        let inner = isFirst ? inst.b : inst.a
        if .definitions!.isVariable[inner] or .home[inner] != loop or .definitions.at[inner] == NoValue
        {
            return
        }

        let def   = ref function.code[.definitions.at[inner]]
        let isSum = inst.op == .Add or inst.op == .Sub
        if def.type != inst.type or (isSum ? def.op != .Add and def.op != .Sub : def.op != inst.op)
        {
            return
        }

        let isOther = .isInvariant(graph, def.a, loop)
        let changed = isOther ? def.b : def.a
        let other   = isOther ? def.a : def.b
        if isOther == .isInvariant(graph, def.b, loop) or
           .definitions.isVariable[changed] or
           .countReads(function, inner) != 1
        {
            return
        }

        // Each term of a sum has its sign, and at least one of `kept` and `other` is added when `changed` is subtracted.
        let isInnerLess   = inst.op == .Sub and isFirst
        let isKeptLess    = inst.op == .Sub and not isFirst
        let isChangedLess = (def.op == .Sub and isOther) != isInnerLess
        let isOtherLess   = (def.op == .Sub and not isOther) != isInnerLess
        var group         = IrInst{op: inst.op, type: inst.type, a: other, b: kept, position: inst.position}
        if isSum
        {
            group.op = isKeptLess == isOtherLess ? .Add : .Sub
            if isOtherLess and not isKeptLess
            {
                swap(ref group.a, ref group.b)
            }
        }

        group.dst = .addValue(function, inst.type, block)
        if isChangedLess
        {
            inst.op = .Sub
            inst.a  = group.dst
            inst.b  = changed
        }
        else
        {
            if isSum
            {
                inst.op = isKeptLess and isOtherLess ? .Sub : .Add
            }

            inst.a = changed
            inst.b = group.dst
        }

        let target = .outermostLoop(function, graph, ref group, NoValue, block, false)
        if .isForDevice
        {
            .takeOperands(function, graph, ref group, target)
        }

        .move(graph, ref group, target)
    }

    // Makes `c ? 0 : x` clear the bits of `x`, when `c` does not change in the loop: the choice is made before it.
    mtd maskSelection(function: *IrFunction, graph: *const FlowGraph, inst: *IrInst, block: u32)
    {
        if .isForDevice or
           inst.op != .Select or
           not isInteger(inst.type) or
           inst.type == .I8 or
           .definitions!.isVariable[inst.dst]
        {
            return
        }

        let condition = cast(u32, inst.imm)
        let isFirst   = .isZero(function, inst.a)
        let loop      = graph.loopOf[block]
        if not isFirst and not .isZero(function, inst.b) or not .isInvariant(graph, condition, loop) or .isInvariant(graph, isFirst ? inst.b : inst.a, loop)
        {
            return
        }

        let ones = .addValue(function, inst.type, block)
        let zero = .addValue(function, inst.type, block)
        let mask = .addValue(function, inst.type, block)
        var it   = IrInst{op: .Select, type: inst.type, dst: mask, a: isFirst ? zero : ones, b: isFirst ? ones : zero, imm: condition, position: inst.position}

        let target = .outermostLoop(function, graph, ref it, NoValue, block, false)
        for value in [ones, zero]
        {
            var constant = IrInst{op: .Const, type: inst.type, dst: value, imm: value == ones ? maskOf(inst.type) : 0, position: inst.position}
            .move(graph, ref constant, target)
        }

        .move(graph, ref it, target)
        deref inst = IrInst{op: .And, type: inst.type, dst: inst.dst, a: isFirst ? inst.b : inst.a, b: mask, position: inst.position}
    }

    mtd isZero(function: *const IrFunction, value: u32)->bool
    {
        let at = .definitions!.at[value]
        return not .definitions.isVariable[value] and
               at != NoValue and
               function.code[at].op == .Const and
               (function.code[at].imm & maskOf(function.values[value])) == 0
    }

    // Returns a new value, which an instruction that leaves the loop of `block` writes and which is read once.
    mtd addValue(function: *IrFunction, type: IrType, block: u32)->u32
    {
        .home.add(NoValue)
        .firstWriter.add(NoValue)
        if .reads.count
        {
            .reads.add(1)
        }

        if .isForDevice
        {
            .stayed.add(NoValue)
        }

        .definitions!.isVariable.add(false)
        .definitions.writes.add(1)
        .definitions.at.add(NoValue)
        .definitions.block.add(block)
        .definitions.isConstant.add(false)
        return function.addValue(type)
    }

    // Tells whether `inst` is a comparison that only the end of its block reads.
    //
    // The machine compares and jumps in one operation, as it does for a truth value. Before the loop, the
    // comparison would hold one more register, unless its operands are of no other use.
    mtd isFreeTest(function: *IrFunction, inst: *const IrInst, block: u32)->bool
    {
        if not (traitsOf(inst.op) & .Compares)
        {
            return false
        }

        let last = function.terminatorOf(block)
        if last.op != .Branch or last.dst != inst.dst or .countReads(function, inst.dst) != 1
        {
            return false
        }

        let at = .definitions!.at[inst.b]
        if .definitions.writes[inst.b] == 1 and at != NoValue and function.code[at].op == .Const
        {
            return true
        }

        return .countReads(function, inst.a) > 1 and .countReads(function, inst.b) > 1
    }

    mtd countReads(function: *IrFunction, value: u32)->u32
    {
        if .reads.count == 0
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

        return .reads[value]
    }

    mtd hasSafeDivisor(function: *IrFunction, inst: *const IrInst)->bool
    {
        let at = .definitions!.at[inst.b]
        return .definitions.writes[inst.b] == 1 and
               at != NoValue and
               not trapsWithDivisor(inst, ref function.code[at])
    }

    // Tells whether a load reads inside of a stack variable, at an offset known now.
    mtd isValidAddress(function: *IrFunction, inst: *const IrInst)->bool
    {
        let at = .definitions!.at[inst.a]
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

        // A device may need this definition farther out than its first move.
        deref inst = {op: .Nop, dst: NoValue, detail: index}
    }

    // A definition moved farther out leaves an empty slot in the first list.
    mtd const skipMoved(at: u32)->u32
    {
        var next = at
        while next != NoValue and .moved[next].inst.op == .Nop
        {
            next = .moved[next].next
        }

        return next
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
            .firstMoved[i]       = .skipMoved(.firstMoved[i])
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
                    deref append(ref .code) = .moved[at].inst
                    at = .skipMoved(.moved[at].next)
                }

                .code.add(IrInst{op: .Jump, dst: NoValue, a: .newIndex[i]})
                .blocks.add(IrBlock{first, cast(u32, .code.count) - first})
                first = cast(u32, .code.count)
            }

            for at in block.first until block.first + block.count where function.code[at].op != .Nop
            {
                deref append(ref .code) = function.code[at]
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
    where never writes
{
    // A loop comes after the ones it contains, so the search can stop early.
    var at = inner
    while at != NoValue and at < loop
    {
        at = graph.loops[at].parent
    }

    return at == loop
}
