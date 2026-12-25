#global internal

using Core

// Finds the values that a function still needs after some of its calls.
struct CallLiveness
{
    private
    {
        bit:     Array!{u32}      // Bit of each value, or `NoValue`
        values:  Array!{u32}      // Value of each bit
        isCheap: Array!{bool}     // Values that only hold constants, computed again rather than kept
        starts:  Array!{u64}      // Values needed at the start of each block
        callee:  u32              // Function whose calls count, or `NoValue` for every call
        kept:    u64              // Values needed after one of these calls
        most:    u32              // Most values needed after the same one
    }
}

private const MaxLiveValues = 64_u32

impl CallLiveness
{
    // Returns how many values the call to `index` that keeps the most of them does, and more than any
    // processor can keep when `function` has too many values. `graph` must be built.
    mtd countKept(function: *IrFunction, index: u32, graph: *const FlowGraph)->u32
        where ends .bit
        where ends .isCheap
        where ends .starts
        where ends .values
    {
        reset(ref .isCheap, function.values.count, true)
        for i in function.paramCount
        {
            .isCheap[i] = false
        }

        for ref inst in function.code where writesValue(inst) and not isRecomputed(inst.op)
        {
            .isCheap[inst.dst] = false
        }

        .callee = index
        .chooseBits(function)
        if .values.count > MaxLiveValues
        {
            return MaxLiveValues
        }

        .solve(function, graph)
        return .most
    }

    // Returns the floats and the vectors that have to stay somewhere during a call, as bits, among the
    // first ones of `function`.
    //
    // The registers are given for the whole range of instructions that a value covers, so a call between
    // two of its uses counts, even one on a path that does not need the value any more.
    mtd findKeptFloats(function: *IrFunction, graph: *const FlowGraph)->u64
        where ends .bit
        where ends .isCheap
        where ends .starts
        where ends .values
    {
        reset(ref .isCheap, function.values.count, true)
        for type, i in function.values
        {
            .isCheap[i] = isInteger(type)
        }

        .callee = NoValue
        .chooseBits(function)
        .solve(function, graph)
        return .kept | .findCovering(function)
    }

    // Returns the bit of `value`, or zero.
    #[Swag.Inline]
    mtd maskOf(value: u32)->u64
    {
        let bit = .bit[value]
        return bit < MaxLiveValues ? 1_u64 << bit : 0
    }

    mtd valueOf(bit: u32)->u32 => .values[bit]

    // Returns the values needed at the start of `block`, as bits.
    mtd neededAt(block: u32)->u64 => .starts[block]
}

private impl CallLiveness
{
    // Numbers the values that `isCheap` does not exclude. Only the first ones get a bit.
    mtd chooseBits(function: *IrFunction)
    {
        reset(ref .bit, function.values.count, NoValue)
        .values.clear()
        for ref inst in function.code
        {
            visitReads(function, inst)
            {
                let value = deref operand
                if .bit[value] == NoValue and not .isCheap[value]
                {
                    .bit[value] = cast(u32, .values.count)
                    .values.add(value)
                }
            }
        }
    }

    // Returns the values that a call comes between two uses of, in the order of the code.
    mtd findCovering(function: *IrFunction)->u64
    {
        var seen     = 0_u64
        var before   = 0_u64     // Values seen before the last call
        var covering = 0_u64
        for ref inst in function.code
        {
            var used = 0_u64
            visitReads(function, inst)
            {
                used |= .maskOf(deref operand)
            }

            covering |= used & before
            if isCall(inst.op)
            {
                before = seen | used
            }

            if writesValue(inst)
            {
                let written = .maskOf(inst.dst)
                covering |= written & before
                used     |= written
            }

            seen |= used
        }

        return covering
    }

    mtd solve(function: *IrFunction, graph: *const FlowGraph)
    {
        reset(ref .starts, function.blocks.count, 0)
        .kept = 0
        .most = 0
        var changed = true
        while changed
        {
            // The blocks are in the order of the control flow, so one turn is enough without a loop.
            changed = false
            for i in graph.order.count
            {
                let block = graph.order[graph.order.count - 1 - i]
                let start = .walkBlock(function, block)
                if start != .starts[block]
                {
                    .starts[block] = start
                    changed        = true
                }
            }
        }
    }

    mtd walkBlock(function: *IrFunction, block: u32)->u64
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
            if writesValue(inst)
            {
                live &= ~.maskOf(inst.dst)
            }

            if .callee == NoValue ? isCall(inst.op) : inst.op == .Call and inst.a == .callee
            {
                .kept |= live
                .most = Swag.max(.most, cast(u32, Math.countOnes(live)))
            }

            visitReads(function, inst)
            {
                live |= .maskOf(deref operand)
            }
        }

        return live
    }
}

private func isRecomputed(op: IrOp)->bool => op == .Const or op >= .SlotAddress and op <= .HostAddress
