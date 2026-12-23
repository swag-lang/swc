#global internal

using Core

// Removes the blocks and the jumps a function does not need.
//
// - A jump to a block that only jumps goes to the end of the chain.
// - A jump to a block made of one other terminator becomes that terminator.
// - Blocks that nothing reaches disappear.
// - A block whose only predecessor jumps to it is appended to that predecessor.
//
// The function is then rebuilt with its blocks in the order of their code, the entry first. Afterwards
// the entry has no predecessor and the code of each block follows the one of the previous block,
// which the analyses rely on.
struct CfgSimplifier
{
    private
    {
        predecessorCount: Array!{u32}
        following:        Array!{u32}     // Block appended to each block, or `NoValue`
        appended:         Array!{bool}
        newIndex:         Array!{u32}
        order:            Array!{u32}     // Blocks in the order of their code
        blockAt:          Array!{u32}
        stack:            Array!{u32}
        code:             Array!{IrInst}
        blocks:           Array!{IrBlock}
    }
}

impl CfgSimplifier
{
    // Simplifies `function`, and tells whether anything changed.
    mtd run(function: *IrFunction)->bool
    {
        if function.blocks.count == 1 and successorsOf(function.terminatorOf(0)).count == 0
        {
            return false
        }

        let threaded = .threadJumps(function)
        .countPredecessors(function)
        .findChains(function)
        let changed = .needsRebuild(function)
        if changed
        {
            .rebuild(function)
        }

        return threaded or changed
    }
}

private impl CfgSimplifier
{
    // Skips the blocks that only lead elsewhere.
    mtd threadJumps(function: *IrFunction)->bool
    {
        var changed = false
        for block in function.blocks.count
        {
            let last = function.terminatorOf(cast(u32, block))
            if last.op == .Branch
            {
                let yes = .destinationOf(function, last.a)
                let no  = .destinationOf(function, last.b)
                changed = changed or yes != last.a or no != last.b
                last.a  = yes
                last.b  = no
            }

            if last.op == .Branch and last.a == last.b
            {
                deref last = {op: .Jump, dst: NoValue, a: last.a, position: last.position}
                changed    = true
            }

            if last.op != .Jump
            {
                continue
            }

            let target = .destinationOf(function, last.a)
            changed = changed or target != last.a
            last.a  = target
            if .isLoneTerminator(function, target)
            {
                let copy = deref function.terminatorOf(target)
                if copy.op != .Jump
                {
                    deref last = copy
                    changed    = true
                }
            }
        }

        return changed
    }

    mtd const isLoneTerminator(function: *IrFunction, block: u32)->bool
    {
        let it = function.blocks[block]
        for at in it.first until it.first + it.count - 1 where function.code[at].op != .Nop
        {
            return false
        }

        return true
    }

    // Follows the blocks that only jump. An endless loop of them stays as it is.
    mtd const destinationOf(function: *IrFunction, block: u32)->u32
    {
        const MaxSteps = 16
        var at = block
        for MaxSteps
        {
            let last = function.terminatorOf(at)
            if last.op != .Jump or last.a == at or not .isLoneTerminator(function, at)
            {
                break
            }

            at = last.a
        }

        return at
    }

    // Counts the predecessors that can be reached; a block without any is unreachable.
    mtd countPredecessors(function: *IrFunction)
    {
        reset(ref .predecessorCount, function.blocks.count, 0)
        .stack.clear()
        .stack.add(0)
        .predecessorCount[0] = 1
        while .stack.count != 0
        {
            let next = successorsOf(function.terminatorOf(.stack.popBack()))
            if next.count > 0
            {
                .reach(next.first)
            }

            if next.count > 1
            {
                .reach(next.second)
            }
        }
    }

    mtd reach(block: u32)
    {
        .predecessorCount[block] += 1
        if .predecessorCount[block] == 1
        {
            deref append(ref .stack) = block
        }
    }

    // Finds the blocks to append to the one that jumps to them.
    mtd findChains(function: *IrFunction)
    {
        reset(ref .following, function.blocks.count, NoValue)
        reset(ref .appended, function.blocks.count, false)
        for i in function.blocks.count where .predecessorCount[i] != 0
        {
            let last = function.terminatorOf(cast(u32, i))
            if last.op == .Jump and last.a != i and .predecessorCount[last.a] == 1
            {
                .following[i]     = last.a
                .appended[last.a] = true
            }
        }
    }

    mtd const needsRebuild(function: *IrFunction)->bool
    {
        var next = 0_u32
        for ref block in function.blocks
        {
            if block.first != next
            {
                return true
            }

            next += block.count
        }

        // The entry counts as one predecessor of itself.
        if .predecessorCount[0] > 1
        {
            return true
        }

        for i in function.blocks.count where .predecessorCount[i] == 0 or .following[i] != NoValue
        {
            return true
        }

        return false
    }

    mtd findOrder(function: *IrFunction)
    {
        reset(ref .blockAt, function.code.count, NoValue)
        for ref block, i in function.blocks
        {
            .blockAt[block.first] = cast(u32, i)
        }

        .order.clear()
        .order.add(0)
        for block in .blockAt where block != NoValue and block != 0
        {
            deref append(ref .order) = block
        }
    }

    mtd rebuild(function: *IrFunction)
    {
        let needsEntry = .predecessorCount[0] > 1
        var count      = needsEntry ? 1_u32 : 0
        .findOrder(function)
        reset(ref .newIndex, function.blocks.count, NoValue)
        for i in .order where .predecessorCount[i] != 0 and not .appended[i]
        {
            .newIndex[i] = count
            count        += 1
        }

        .code.clear()
        .blocks.clear()
        if needsEntry
        {
            .blocks.add(IrBlock{0, 1})
            .code.add(IrInst{op: .Jump, dst: NoValue, a: 1})
        }

        for i in .order where .newIndex[i] != NoValue
        {
            let first = cast(u32, .code.count)
            var at    = i
            for
            {
                let block     = function.blocks[at]
                let following = .following[at]
                let kept      = following == NoValue ? block.count : block.count - 1
                .code.add(rangeOf(ref function.code, block.first, kept))
                if following == NoValue
                {
                    break
                }

                at = following
            }

            let last = .code.backPtr()
            if last.op == .Jump or last.op == .Branch
            {
                last.a = .newIndex[last.a]
            }

            if last.op == .Branch
            {
                last.b = .newIndex[last.b]
            }

            deref append(ref .blocks) = IrBlock{first, cast(u32, .code.count) - first}
        }

        swap(ref function.code, ref .code)
        swap(ref function.blocks, ref .blocks)
    }
}

// Exchanges two arrays without copying their elements.
#[Swag.Inline]
func swap!{T}(first, second: *Array!{T})
{
    let saved = #move deref first
    deref first  = #move deref second
    deref second = #move saved
}
