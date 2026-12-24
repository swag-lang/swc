#global internal
#global namespace Vulkan.Shader.Glsl

using Core

const NoBlock = Swag.U32.Max

// A basic block of [[Optimizer.input]].
struct Block
{
    label:         Ref
    first:         u32     // Place of the instruction that follows the label.
    merge:         u32     // Place of the merge instruction, or of the terminator without one.
    terminator:    u32
    mergeBlock:    u32     // Of the construct the block heads, or [[NoBlock]].
    continueBlock: u32     // Of the loop the block heads, or [[NoBlock]].
    firstEdge:     u32
    edgeCount:     u32
    firstPred:     u32
    predCount:     u32
    dominator:     u32      // A block that every path to this one crosses: see [[Optimizer.findDominators]].
    frontier:      u32      // First link in [[Optimizer.frontier]], or zero: where the block stops dominating.
    firstPhi:      u32      // First of [[Optimizer.phis]], or zero.
    writtenBlock:  u32      // The block of the output that holds the end of this one, or [[NoBlock]].
    reached:       bool     // A path leads to the block from the entry.
    isFrontier:    bool     // The block is in the frontier of one that dominates it.
}

// A block of a dominance frontier.
struct FrontierLink
{
    block: u32
    next:  u32
}

impl Optimizer
{
    // Splits `input` in blocks and links those a path reaches. Fails when an edge goes back to
    // anything but the header of a loop.
    mtd readBlocks()->bool
    {
        .blocks.clear()
        let words = .input.storage()
        var last  = 0_u32
        for var at = 0_u32; at < .input.count; at += words[at] >> 16
        {
            switch cast(SpvOp, words[at] & 0xFFFF)
            {
            case .Label:
                .places[words[at + 1]] = cast(u32, .blocks.count)
                .blocks.add({
                    label: words[at + 1],
                    first: at + 2,
                    mergeBlock: NoBlock,
                    continueBlock: NoBlock,
                    dominator: NoBlock,
                    writtenBlock: NoBlock})
                last = cast(u32, .blocks.count) - 1

            case .SelectionMerge, .LoopMerge:
                .blocks[last].merge = at

            case .Branch, .BranchConditional, .Switch, .Return, .ReturnValue,
                 .Unreachable, .Kill, .TerminateInvocation, .EmitMeshTasksEXT:
                .blocks[last].terminator = at
                if not .blocks[last].merge
                {
                    .blocks[last].merge = at
                }

            default:
                break
            }
        }

        .edges.clear()
        .blocks[0].reached = true
        for index in cast(u32, .blocks.count) where .blocks[index].reached
        {
            if not .linkBlock(index)
            {
                return false
            }
        }

        .linkPredecessors()
        return true
    }

    // Adds the edges that leave a block, one per distinct target.
    private mtd linkBlock(index: u32)->bool
    {
        let block      = ref .blocks[index]
        let words      = .input.storage()
        let terminator = words + block.terminator
        let count      = terminator[0] >> 16
        block.firstEdge = cast(u32, .edges.count)
        if block.merge != block.terminator
        {
            let merge = words + block.merge
            block.mergeBlock = .places[merge[1]]
            if merge[0] & 0xFFFF == cast(u32, SpvOp.LoopMerge)
            {
                block.continueBlock = .places[merge[2]]
            }

            if block.mergeBlock <= index
            {
                return false
            }
        }

        switch cast(SpvOp, terminator[0] & 0xFFFF)
        {
        case .Branch:
            return .linkEdge(index, terminator[1])

        case .BranchConditional:
            return .linkEdge(index, terminator[2]) and .linkEdge(index, terminator[3])

        case .Switch:
            for var at = 2_u32; at < count; at += 2
            {
                if not .linkEdge(index, terminator[at])
                {
                    return false
                }
            }

        default:
            break
        }

        return true
    }

    private mtd linkEdge(from: u32, label: Ref)->bool
    {
        let next   = .places[label]
        let target = ref .blocks[next]
        let block  = ref .blocks[from]
        for index in block.edgeCount where .edges[block.firstEdge + index] == next
        {
            return true
        }

        if next <= from and (target.continueBlock == NoBlock or from < target.continueBlock)
        {
            return false
        }

        .edges.add(next)
        block.edgeCount  += 1
        target.predCount += 1
        target.reached   = true
        return true
    }

    // Groups the edges by target. The predecessors of a block follow the order of the words.
    private mtd linkPredecessors()
    {
        let count = .edges.count
        .preds.clear()
        .preds.resize(count)
        .edgeSlots.clear()
        .edgeSlots.resize(count)
        .predLive.clear()
        .predLive.resize(count)

        var total = 0_u32
        for ref block in .blocks
        {
            block.firstPred = total
            total += block.predCount
            block.predCount = 0
        }

        for index in cast(u32, .blocks.count)
        {
            let block = ref .blocks[index]
            for edge in block.firstEdge until block.firstEdge + block.edgeCount
            {
                let target = ref .blocks[.edges[edge]]
                let place  = target.firstPred + target.predCount
                target.predCount += 1
                .preds[place]    = index
                .edgeSlots[edge] = place
            }
        }
    }

    // Finds the dominator of each block and where its dominance ends.
    //
    // Every edge but those of the loops goes forward, so one pass in the order of the words is
    // enough. The walk of the blocks leaves the scope of a block for good, so the blocks a scope holds
    // must be contiguous. They are not when only one side of a selection comes back, as in
    // `if (a) { b; } else { return; } c;`: `b` dominates `c` but the other side is between the two.
    // Then the nearest dominator still open counts, here the one that holds `a`, and `c` is in the
    // frontier of `b`.
    mtd findDominators()
        where ends .frontier
        where ends .stack
    {
        .frontier.clear()
        .frontier.add({})
        .stack.clear()
        .stack.add(0)
        for index in 1_u32 until cast(u32, .blocks.count) where .blocks[index].reached
        {
            let block     = ref .blocks[index]
            var dominator = .preds[block.firstPred]
            for place in block.firstPred + 1 until block.firstPred + block.predCount where .preds[place] < index
            {
                dominator = .commonDominator(dominator, .preds[place])
            }

            block.isFrontier = block.predCount > 1
            while .stack.back() != dominator
            {
                if .stack.back() > dominator
                {
                    .stack.removeBack()
                }
                else
                {
                    dominator        = .blocks[dominator].dominator
                    block.isFrontier = true
                }
            }

            block.dominator = dominator
            .stack.add(index)
        }

        for index in 1_u32 until cast(u32, .blocks.count) where .blocks[index].isFrontier
        {
            let block = ref .blocks[index]
            for place in block.firstPred until block.firstPred + block.predCount
            {
                .addFrontier(.preds[place], block.dominator, index)
            }
        }
    }

    private mtd const commonDominator(first, second: u32)->u32
    {
        var a = first
        var b = second
        while a != b
        {
            while a > b
            {
                a = .blocks[a].dominator
            }

            while b > a
            {
                b = .blocks[b].dominator
            }
        }

        return a
    }

    // Adds `target` to the frontier of the blocks from `from` up to `dominator`, excluded.
    private mtd addFrontier(from, dominator, target: u32)
    {
        var block = from
        while block != dominator and block != NoBlock
        {
            let head = .blocks[block].frontier
            if head and .frontier[head].block == target
            {
                return
            }

            .blocks[block].frontier = cast(u32, .frontier.count)
            .frontier.add({block: target, next: head})
            block = .blocks[block].dominator
        }
    }
}
