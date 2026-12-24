#global internal
#global namespace X64

using Core

// Leaves out the blocks that only jump to another one.
//
// Many blocks only hold copies between values that have the same place once the registers are known. A branch then
// goes straight to where such a block leads, and falls into what follows it.
impl Emitter
{
    // Gives their last target to the branches of the function that was prepared.
    mtd skipEmptyBlocks()
    {
        const MaxSteps = 8

        .isSkipped.clear()

        // A value moves between two places at the start or at the end of a block.
        if not .allocator.regions.isEmpty() or not .allocator.leavings.isEmpty() or not .allocator.transfers.isEmpty()
        {
            return
        }

        let blocks  = ref .body.blocks
        var hasSome = false
        for i in 1 until blocks.count where .isEmptyBlock(cast(u32, i))
        {
            if not hasSome
            {
                hasSome = true
                .isSkipped.resize(blocks.count)
            }

            .isSkipped[i] = true
        }

        if not hasSome
        {
            return
        }

        // A loop of such blocks is a program that waits for ever: one of them stays.
        for i in 1 until blocks.count where .isSkipped[i]
        {
            var target = cast(u32, i)
            for MaxSteps where .isSkipped[target]
            {
                target = .body.insts[blocks[target].end - 1].a
            }

            .isSkipped[i] = not .isSkipped[target]
        }

        for ref block in blocks
        {
            let last = ref .body.insts[block.end - 1]
            if last.op == .Branch
            {
                last.a = .wayOf(last.a)
                last.b = .wayOf(last.b)
            }
            else if last.op == .Jump
            {
                // One through a table leads there for the other values.
                last.a = .wayOf(last.a)
            }
        }

        for ref entry in .body.tableEntries
        {
            deref entry = .wayOf(deref entry)
        }
    }

    // Returns how many blocks of the function that was prepared are left out.
    mtd const skippedCount()->u32
    {
        var count = 0_u32
        for isSkipped in .isSkipped where isSkipped
        {
            count += 1
        }

        return count
    }

    // Returns the block that is written after the current one.
    mtd const following()->u32
    {
        var next = .block + #wrap 1
        while next < .isSkipped.count and .isSkipped[next]
        {
            next += 1
        }

        return next
    }

    private mtd const wayOf(block: u32)->u32
    {
        var target = block
        while .isSkipped[target]
        {
            target = .body.insts[.body.blocks[target].end - 1].a
        }

        return target
    }

    // Tells whether a block writes no code before its jump.
    private mtd const isEmptyBlock(index: u32)->bool
    {
        let block = .body.blocks[index]
        let last  = ref .body.insts[block.end - 1]
        if last.op != .Jump or last.form == .Table or last.a == index
        {
            return false
        }

        for i in block.first until block.end - 1
        {
            let inst = ref .body.insts[i]
            if inst.op == .Nop ? inst.flags & .Vector != .Zero
               : inst.op != .Copy or
                 .body.values[inst.a].remat or
                 .allocator.places[inst.dst] != .allocator.places[inst.a]
            {
                return false
            }
        }

        return true
    }
}
