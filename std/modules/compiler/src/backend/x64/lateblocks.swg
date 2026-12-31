#global #[Swag.StrictSafety]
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
        for i in 2_u32 until count
        {
            let end = .rareSideEnd(i)
            if end == i or not .isInQuietLoop(end - 1)
            {
                continue
            }

            if .isLate.isEmpty()
            {
                .isLate.resize(count)
            }

            for k in i until end
            {
                .isLate[k] = true
            }
        }
    }

    // Tells whether the code of `block` is not where its index tells.
    mtd const isWrittenLate(block: u32)->bool => not .isLate.isEmpty() and .isLate[block]

    // Returns the end of the blocks from `index` that only run when a number is equal to another one, or `index` when
    // there are none.
    private mtd const rareSideEnd(index: u32)->u32
    {
        const MaxBlocks = 8_u32
        if not .isRareSide(index)
        {
            return index
        }

        if .body.insts[.body.blocks[index].end - 1].op == .Jump
        {
            return index + 1
        }

        // The other side comes after all of them, and some of them lead there. Nothing else enters among them.
        let branch  = ref .body.insts[.body.blocks[index - 1].end - 1]
        let other   = branch.a == index ? branch.b : branch.a
        var isJoint = false
        if other <= index or other - index > MaxBlocks
        {
            return index
        }

        var entries: [MaxBlocks] u32
        for i in index until other
        {
            let last = ref .body.insts[.body.blocks[i].end - 1]
            if last.op == .Return
            {
                continue
            }

            if last.op != .Jump and last.op != .Branch or last.form == .Table
            {
                return index
            }

            for target, side in [last.a, last.op == .Branch ? last.b : last.a]
            {
                isJoint = isJoint or target == other
                if target > i and target < other and (side == 0 or target != last.a)
                {
                    entries[target - index] += 1
                }
            }
        }

        for i in index + 1 until other where .body.blocks[i].predecessors != entries[i - index]
        {
            return index
        }

        return isJoint ? other : index
    }

    // Tells whether only the block before goes to `block`, when a number is equal to another one.
    private mtd const isRareSide(index: u32)->bool
    {
        let block = ref .body.blocks[index]
        if not block.depth or block.predecessors != 1
        {
            return false
        }

        let last = ref .body.insts[.body.blocks[index - 1].end - 1]
        if last.op != .Branch or not (last.flags & .Fused) or last.form != .None or last.a == last.b
        {
            return false
        }

        // A truth value or a few bits are as often equal as not.
        let test       = ref .body.insts[last.c]
        let isEquality = test.op == .Eq or test.op == .EqF
        if not isEquality and test.op != .Ne and test.op != .NeF or test.form != .None or test.type == .I8 and (not (test.flags & .ImmB) or test.imm < 2)
        {
            return false
        }

        let isYes = isEquality != (last.flags & .Invert != .Zero)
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
