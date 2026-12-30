#global internal

using Core

// Describes a loop that stays after the faster one that a pass writes before it, and makes the turns that are left.
struct OldLoop
{
    head:    u32
    tail:    u32     // The block that goes back to `head`
    counter: u32
    next:    u32     // Another value that gets the sum of the counter, or `NoValue`
    added:   u32     // Number of blocks written before `head`
}

impl OldLoop
{
    // Adds to `code` and `blocks` a copy of the block `index` of `function`.
    //
    // Outside of `tail`, `next` holds what `counter` does, and the new loop only writes the second one.
    mtd const copyBlock(function: *IrFunction, code: *Array!{IrInst}, blocks: *Array!{IrBlock}, index: u32)
        where ends blocks
        where ends code
    {
        let old   = function.blocks[index]
        let first = cast(u32, code.count)
        code.add(function.code[old.first until old.first + old.count])
        blocks.add(IrBlock{first, old.count})
        for ref inst in code[first until code.count] where .next != NoValue and index != .tail
        {
            visitReads(function, inst)
            {
                deref operand = deref operand == .next ? .counter : deref operand
            }
        }

        let last = code.backPtr()
        if last.op == .Jump or last.op == .Branch
        {
            last.a = .targetOf(index, last.a)
        }

        if last.op == .Branch
        {
            last.b = .targetOf(index, last.b)
        }
    }

    // Returns the new index of `target`, a block that the old block `from` goes to.
    mtd const targetOf(from, target: u32)->u32
    {
        return target < .head or (target == .head and from != .tail) ? target : target + .added
    }
}
