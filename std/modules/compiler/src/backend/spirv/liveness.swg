#global #[Swag.StrictSafety]
#global internal

using Core

// Tells the values that are read after the start of each block, before anything writes them.
struct BlockLiveness
{
    private
    {
        words: u64             // Number of words of a set
        sets:  Array!{u64}     // One set of values for each block
        row:   Array!{u64}
    }
}

impl BlockLiveness
{
    // Finds the sets of `function`, for which `graph` is built.
    mtd build(function: *IrFunction, graph: *const FlowGraph)
        where ends .sets
        where ends .row
    {
        .words = (function.values.count + 63) / 64
        reset(ref .sets, .words * function.blocks.count, 0)
        var hasChanged = true
        while hasChanged
        {
            hasChanged = false
            var i = graph.order.count
            while i != 0
            {
                i -= 1
                hasChanged = .visit(function, graph.order[i]) or hasChanged
            }
        }
    }

    mtd const isLive(block, value: u32)->bool => .sets[block * .words + value / 64] >> (value % 64) & 1 != 0
}

private impl BlockLiveness
{
    // Finds the set of a block again from those after it, and tells whether it changed.
    mtd visit(function: *IrFunction, index: u32)->bool
    {
        reset(ref .row, .words, 0)
        for way in successorsOf(function.terminatorOf(index))
        {
            for i in .words
            {
                .row[i] |= .sets[way * .words + i]
            }
        }

        let block = function.blocks[index]
        var at    = block.first + block.count
        while at != block.first
        {
            at -= 1
            let inst = ref function.code[at]
            if writesValue(inst)
            {
                .row[inst.dst / 64] &= ~(1_u64 << (inst.dst % 64))
            }

            visitReads(function, inst)
            {
                let value = deref operand
                .row[value / 64] |= 1_u64 << (value % 64)
            }
        }

        var hasChanged = false
        for i in .words
        {
            let set = ref .sets[index * .words + i]
            hasChanged = hasChanged or deref set != .row[i]
            deref set  = .row[i]
        }

        return hasChanged
    }
}
