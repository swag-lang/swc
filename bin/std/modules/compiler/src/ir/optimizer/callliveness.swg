#global internal

using Core

// Counts the values that a function still needs after the calls it makes to itself.
struct CallLiveness
{
    private
    {
        bit:     Array!{u32}     // Bit of each value, or `NoValue`
        isCheap: Array!{bool}    // Values that only hold constants, computed again rather than kept
        starts:  Array!{u64}     // Values needed at the start of each block
    }
}

private const MaxLiveValues = 64_u32

impl CallLiveness
{
    // Returns how many values the call to `index` that keeps the most of them does, and more than any
    // processor can keep when `function` has too many values. `graph` must be built.
    mtd countKept(function: *IrFunction, index: u32, graph: *const FlowGraph)->u32
    {
        reset(ref .bit, function.values.count, NoValue)
        reset(ref .isCheap, function.values.count, true)
        for i in function.paramCount
        {
            .isCheap[i] = false
        }

        for ref inst in function.code where writesValue(inst) and not isRecomputed(inst.op)
        {
            .isCheap[inst.dst] = false
        }

        var count = 0_u32
        for ref inst in function.code
        {
            visitReads(function, inst)
            {
                if .bit[deref operand] == NoValue and not .isCheap[deref operand]
                {
                    .bit[deref operand] = count
                    count += 1
                }
            }
        }

        if count > MaxLiveValues
        {
            return MaxLiveValues
        }

        reset(ref .starts, function.blocks.count, 0)
        var kept    = 0_u32
        var changed = true
        while changed
        {
            // The blocks are in the order of the control flow, so one turn is enough without a loop.
            changed = false
            for i in graph.order.count
            {
                let block = graph.order[graph.order.count - 1 - i]
                let start = .walkBlock(function, index, block, ref kept)
                if start != .starts[block]
                {
                    .starts[block] = start
                    changed        = true
                }
            }
        }

        return kept
    }

    private mtd walkBlock(function: *IrFunction, index, block: u32, kept: *u32)->u64
    {
        let range = function.blocks[block]
        let last  = ref function.code[range.first + range.count - 1]
        var live  = 0_u64
        if last.op == .Jump or last.op == .Branch
        {
            live = .starts[last.a]
        }

        if last.op == .Branch
        {
            live |= .starts[last.b]
        }

        for i in range.count
        {
            let inst = ref function.code[range.first + range.count - 1 - i]
            if writesValue(inst) and .bit[inst.dst] != NoValue
            {
                live &= ~(1_u64 << .bit[inst.dst])
            }

            if inst.op == .Call and inst.a == index
            {
                deref kept = Swag.max(deref kept, cast(u32, Math.countOnes(live)))
            }

            visitReads(function, inst)
            {
                if .bit[deref operand] != NoValue
                {
                    live |= 1_u64 << .bit[deref operand]
                }
            }
        }

        return live
    }
}

private func isRecomputed(op: IrOp)->bool => op == .Const or op >= .SlotAddress and op <= .HostAddress
