#global internal
#global namespace X64

using Core

// Writes the short sides that a loop rarely takes after the rest of the function.
//
// ```text
// for c in text { if c == '\\' { i += 1 }; i += 1 }
// ```
//
// The way of nearly all the turns then has no jump taken before the end of the loop.
impl Emitter
{
    // Finds these sides in the function that was prepared, once its jumps have their last targets.
    mtd findLateBlocks()
        where ends .isLate
    {
        .isLate.clear()
        let count = cast(u32, .body.blocks.count)
        for i in 2_u32 until count where .isRareSide(i) and .isInQuietLoop(i)
        {
            if .isLate.isEmpty()
            {
                .isLate.resize(count)
            }

            .isLate[i] = true
        }
    }

    // Tells whether the code of `block` is not where its index tells.
    mtd const isWrittenLate(block: u32)->bool => not .isLate.isEmpty() and .isLate[block]

    // Tells whether only the block before goes to `block`, when an integer is equal to a constant.
    private mtd const isRareSide(index: u32)->bool
    {
        let block = ref .body.blocks[index]
        if not block.depth or block.predecessors != 1 or .body.insts[block.end - 1].op != .Jump
        {
            return false
        }

        let last = ref .body.insts[.body.blocks[index - 1].end - 1]
        if last.op != .Branch or not (last.flags & .Fused) or last.form != .None or last.a == last.b
        {
            return false
        }

        // A truth value or a few bits are as often equal as not.
        let test = ref .body.insts[last.c]
        if (test.op != .Eq and test.op != .Ne) or
           test.form != .None or
           not (test.flags & .ImmB) or
           (test.type == .I8 and test.imm < 2)
        {
            return false
        }

        let isYes = (test.op == .Eq) != (last.flags & .Invert != .Zero)
        return (isYes ? last.a : last.b) == index
    }

    // Tells whether the inner loop around `block` goes on after it and calls nothing.
    private mtd const isInQuietLoop(block: u32)->bool
    {
        for i in block + 1 until cast(u32, .body.blocks.count)
        {
            let last = ref .body.insts[.body.blocks[i].end - 1]
            if last.op != .Jump and last.op != .Branch
            {
                continue
            }

            let start = last.op == .Branch ? Math.min(last.a, last.b) : last.a
            if start < block
            {
                return not .body.hasCall(start, i)
            }
        }

        return false
    }
}
