#global #[Swag.StrictSafety]
#global internal

using Core

// Reads the memory of a loop from an address that the loop needs anyway.
//
// ```text
// next = item + 1                         next = item + 1
// loop { if item[1] == 0 { ... }     =>   loop { if next[0] == 0 { ... }
//        walk(next) }                            walk(next) }
// ```
//
// The simplest place of an address comes from the start of the object, which then takes a register of its own through the
// loop, or a place on the stack when the loop makes calls.
//
// Numbering the values gives back the first form, so this comes after it.
struct BaseMerger
{
    private
    {
        isRead:     Array!{bool}     // A loop that does not write the value reads it
        candidates: Array!{u32}
    }
}

private const MaxCandidates = 16_u64     // For one function

impl BaseMerger
{
    // Changes `function`, and tells whether it did. `graph` must know the loops.
    mtd run(function: *IrFunction, graph: *FlowGraph)->bool
        where ends .candidates
        where ends .isRead
    {
        if graph.loops.isEmpty()
        {
            return false
        }

        let definitions = graph.describeValues(function)
        .findCandidates(function, graph, definitions)
        var hasChanged = false
        for at in .candidates
        {
            let sum = function.code[at]
            let add = function.code[definitions.at[sum.b]].imm
            for loop, i in graph.loops
            {
                if not graph.isInLoop(definitions.block[sum.dst], cast(u32, i)) and
                   graph.dominates(definitions.block[sum.dst], loop.header) and
                   canMerge(function, graph, cast(u32, i), sum)
                {
                    hasChanged = true
                    merge(function, graph, cast(u32, i), sum, add)
                }
            }
        }

        return hasChanged
    }
}

private impl BaseMerger
{
    // Finds the sums of an address and a constant that loops read with this address.
    mtd findCandidates(function: *IrFunction, graph: *const FlowGraph, definitions: *const Definitions)
    {
        reset(ref .isRead, function.values.count, false)
        .candidates.clear()
        for ref block, i in function.blocks where graph.loopOf[i] != NoValue
        {
            for ref inst in function.code.toSlice()[block.first until block.first + block.count]
            {
                visitReads(function, inst)
                {
                    let home = definitions.block[deref operand]
                    if home != NoValue and not graph.isInLoop(home, graph.loopOf[i])
                    {
                        .isRead[deref operand] = true
                    }
                }
            }
        }

        for ref inst, i in function.code where inst.op == .Add and inst.type == .I64 and .isRead[inst.dst] and .isRead[inst.a]
        {
            if .candidates.count < MaxCandidates and
               definitions.isConstant[inst.b] and
               not definitions.isVariable[inst.dst] and
               not definitions.isVariable[inst.a]
            {
                .candidates.add(cast(u32, i))
            }
        }
    }
}

// Tells whether `loop` reads `sum`, and its first operand for the address of loads and stores only.
private func canMerge(function: *IrFunction, graph: *const FlowGraph, loop: u32, sum: IrInst)->bool
{
    var isSumRead, isBaseRead: bool
    for ref block, i in function.blocks where graph.isInLoop(cast(u32, i), loop)
    {
        for ref inst in function.code.toSlice()[block.first until block.first + block.count]
        {
            var count = 0_u32
            visitReads(function, inst)
            {
                isSumRead = isSumRead or deref operand == sum.dst
                count     += deref operand == sum.a ? 1 : 0
            }

            if count == 0
            {
                continue
            }

            if count != 1 or (inst.op != .Load and inst.op != .Store) or inst.a != sum.a
            {
                return false
            }

            isBaseRead = true
        }
    }

    return isSumRead and isBaseRead
}

private func merge(function: *IrFunction, graph: *const FlowGraph, loop: u32, sum: IrInst, add: u64)
{
    for ref block, i in function.blocks where graph.isInLoop(cast(u32, i), loop)
    {
        for ref inst in function.code.toSlice()[block.first until block.first + block.count] where (inst.op == .Load or inst.op == .Store) and inst.a == sum.a
        {
            inst.a   = sum.dst
            inst.imm -= #wrap add
        }
    }
}
