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
    isForDevice: bool     // Two jumps to one test stay: a device wants each choice whole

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
        where ends .appended
        where ends .following
        where ends .predecessorCount
        where ends .stack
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
            if not .isForDevice and .isLoneTerminator(function, target)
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

    #[Swag.Inline]
    mtd const isLoneTerminator(function: *IrFunction, block: u32)->bool
    {
        let it = ref function.blocks[block]
        var at = function.code.storage() + it.first
        for _ in it.count - 1
        {
            if at.op != .Nop
            {
                return false
            }

            at += 1
        }

        return true
    }

    // Follows the blocks that only jump. An endless loop of them stays as it is.
    mtd const destinationOf(function: *IrFunction, block: u32)->u32
    {
        const MaxSteps = 16
        var at = block
        for _ in MaxSteps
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
        let counts  = .predecessorCount.storage()
        let pending = emplace(ref .stack, function.blocks.count)
        var size    = 1_u32
        counts[0]  = 1
        pending[0] = 0
        while size != 0
        {
            size -= 1
            let next = successorsOf(function.terminatorOf(pending[size]))
            for i in next.count
            {
                let block = i == 0 ? next.first : next.second
                if counts[block] == 0
                {
                    pending[size] = block
                    size += 1
                }

                counts[block] += 1
            }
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
        var next     = 0_u32
        var isSorted = true
        for ref block in function.blocks
        {
            isSorted = isSorted and block.first >= next
            next     = block.first + block.count
        }

        if isSorted
        {
            let order = emplace(ref .order, function.blocks.count)
            for i in function.blocks.count
            {
                order[i] = cast(u32, i)
            }

            return
        }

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

        // No instruction is there twice, and only the new entry adds one.
        let code = emplace(ref .code, function.code.count + 1)
        var size = 0_u32
        .blocks.clear()
        if needsEntry
        {
            .blocks.add(IrBlock{0, 1})
            code[0] = IrInst{op: .Jump, dst: NoValue, a: 1}
            size    = 1
        }

        // The code of blocks that follow each other is copied at once: from `start` until `end`.
        let source     = function.code.storage()
        var start, end = 0_u32
        for i in .order where .newIndex[i] != NoValue
        {
            let first = size
            var at    = i
            for
            {
                let block     = function.blocks[at]
                let following = .following[at]
                let kept      = following == NoValue ? block.count : block.count - 1
                if block.first != end
                {
                    Memory.copy(code + size - (end - start), source + start, (end - start) * #sizeof(IrInst))
                    start = block.first
                    end   = start
                }

                end  += kept
                size += kept
                if following == NoValue
                {
                    break
                }

                at = following
            }

            deref append(ref .blocks) = IrBlock{first, size - first}
        }

        Memory.copy(code + size - (end - start), source + start, (end - start) * #sizeof(IrInst))
        for i in (needsEntry ? 1_u64 : 0) until .blocks.count
        {
            let block = .blocks[i]
            let last  = code + block.first + block.count - 1
            if last.op == .Jump or last.op == .Branch
            {
                last.a = .newIndex[last.a]
            }

            if last.op == .Branch
            {
                last.b = .newIndex[last.b]
            }
        }

        .code.resize(size)
        swap(ref function.code, ref .code)
        swap(ref function.blocks, ref .blocks)
    }
}

// Exchanges two arrays without copying their elements.
#[Swag.Inline]
func swap!{T}(first, second: *Array!{T})
    where first keeps second
    where second keeps first
{
    let saved = #move deref first
    deref first  = #move deref second
    deref second = #move saved
}
