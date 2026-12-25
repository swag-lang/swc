#global internal

using Core

// Gives the loops that call nothing their own copy of the floats and vectors they update.
//
// A call can destroy every float register, so a float needed after one call anywhere in a function lives
// in memory, and a loop that adds to it waits for that memory at each turn. The loop works on another
// value instead: copied before the loop, copied back where the loop ends, it lives across no call.
struct RangeSplitter
{
    private
    {
        liveness:   CallLiveness
        isCalling:  Array!{bool}     // Loops that contain a call
        splits:     Array!{SplitLoop}
        splitOf:    Array!{u32}     // Index in `splits` of the one around each loop, or `NoValue`
        homeOf:     Array!{u32}     // The same for each block
        firstOf:    Array!{u32}     // Loop that starts at each block, or `NoValue`
        lastOf:     Array!{u32}
        copies:     Array!{ValueCopy}
        exits:      Array!{LoopExit}
        newIndex:   Array!{u32}
        blockCount: u32
        code:       Array!{IrInst}
        blocks:     Array!{IrBlock}
    }
}

// Holds a loop without calls that is in no other one.
private struct SplitLoop
{
    header:    u32
    first:     u32     // The loop is between these blocks
    last:      u32
    entry:     u32     // New block before the loop
    values:    u64     // Values that it updates and that live across a call, as bits of `liveness`
    firstCopy: u32
    firstExit: u32 = NoValue
}

private struct LoopExit
{
    target: u32
    block:  u32     // New block that leads to `target`
    next:   u32     // Next exit of the same loop, or `NoValue`
}

private struct ValueCopy
{
    value: u32
    copy:  u32
}

impl RangeSplitter
{
    // Rewrites `function`, and tells whether a loop was changed. `graph` must know the loops.
    mtd run(function: *IrFunction, graph: *const FlowGraph)->bool
    {
        .findLoops(function, graph)
        let kept = .liveness.findKeptFloats(function, graph)
        if kept == 0 or not .findUpdates(function, kept)
        {
            return false
        }

        .addCopies(function)
        .rename(function)
        .placeBlocks(function)
        .rebuild(function)
        return true
    }
}

// Tells whether `function` can have a float or a vector to copy, before anything is built.
func hasFloatAcrossCall(function: *IrFunction)->bool
{
    var isCalling  = false
    var isUpdating = false
    for ref inst in function.code
    {
        isCalling  = isCalling or isCall(inst.op)
        isUpdating = isUpdating or writesValue(inst) and not isInteger(function.values[inst.dst])
    }

    return isCalling and isUpdating
}

private impl RangeSplitter
{
    mtd findLoops(function: *IrFunction, graph: *const FlowGraph)
    {
        reset(ref .isCalling, graph.loops.count, false)
        for ref block, i in function.blocks where graph.loopOf[i] != NoValue
        {
            for ref inst in rangeOf(ref function.code, block.first, block.count) where isCall(inst.op)
            {
                .isCalling[graph.loopOf[i]] = true
            }
        }

        // The loops come after the ones they contain.
        for ref loop, i in graph.loops where .isCalling[i] and loop.parent != NoValue
        {
            .isCalling[loop.parent] = true
        }

        reset(ref .splitOf, graph.loops.count, NoValue)
        .splits.clear()
        for ref loop, i in graph.loops
        {
            if not .isCalling[i] and (loop.parent == NoValue or .isCalling[loop.parent])
            {
                .splitOf[i] = cast(u32, .splits.count)
                .splits.add(SplitLoop{header: loop.header, first: NoValue})
            }
        }

        // The other loops without calls are inside one of these.
        var i = graph.loops.count
        while i != 0
        {
            i -= 1
            if not .isCalling[i] and .splitOf[i] == NoValue
            {
                .splitOf[i] = .splitOf[graph.loops[i].parent]
            }
        }

        reset(ref .homeOf, function.blocks.count, NoValue)
        for block in cast(u32, function.blocks.count) where graph.loopOf[block] != NoValue
        {
            let split = .splitOf[graph.loopOf[block]]
            .homeOf[block] = split
            if split != NoValue
            {
                .splits[split].first = Swag.min(.splits[split].first, block)
                .splits[split].last  = block
            }
        }
    }

    // Finds which of the values in `kept` each loop writes.
    mtd findUpdates(function: *IrFunction, kept: u64)->bool
    {
        var found = false
        for ref block, i in function.blocks where .homeOf[i] != NoValue
        {
            let split = ref .splits[.homeOf[i]]
            for ref inst in rangeOf(ref function.code, block.first, block.count) where writesValue(inst)
            {
                split.values |= .liveness.maskOf(inst.dst) & kept
            }

            found = found or split.values != 0
        }

        return found
    }

    // Adds the copies of the values of each loop.
    mtd addCopies(function: *IrFunction)
    {
        .copies.clear()
        for ref split in .splits
        {
            split.firstCopy = cast(u32, .copies.count)
            var left = split.values
            while left != 0
            {
                let value = .liveness.valueOf(cast(u32, Math.trailingZeros(left)))
                .copies.add({value, function.addValue(function.values[value])})
                left &= left - 1
            }
        }
    }

    // Returns the copy of the value at the only bit of `bit` that the loop has.
    mtd copyOf(split: *const SplitLoop, bit: u64)->ValueCopy
    {
        return .copies[split.firstCopy + cast(u32, Math.countOnes(split.values & (bit - 1)))]
    }

    // Uses the copies in the loops.
    mtd rename(function: *IrFunction)
    {
        for ref block, i in function.blocks where .homeOf[i] != NoValue
        {
            let split = .splits[.homeOf[i]]
            if split.values == 0
            {
                continue
            }

            for at in block.first until block.first + block.count
            {
                let inst = ref function.code[at]
                visitReads(function, inst)
                {
                    let bit = .liveness.maskOf(deref operand) & split.values
                    if bit != 0
                    {
                        deref operand = .copyOf(ref split, bit).copy
                    }
                }

                if writesValue(inst)
                {
                    let bit = .liveness.maskOf(inst.dst) & split.values
                    if bit != 0
                    {
                        inst.dst = .copyOf(ref split, bit).copy
                    }
                }
            }
        }
    }

    // Lists the blocks with the new ones, and gives them their new index.
    mtd placeBlocks(function: *IrFunction)
    {
        reset(ref .firstOf, function.blocks.count, NoValue)
        reset(ref .lastOf, function.blocks.count, NoValue)
        for ref split, i in .splits where split.values != 0
        {
            .firstOf[split.first] = cast(u32, i)
            .lastOf[split.last]   = cast(u32, i)
        }

        .exits.clear()
        .newIndex.clear()
        .blockCount = 0
        for i in cast(u32, function.blocks.count)
        {
            if .firstOf[i] != NoValue
            {
                .splits[.firstOf[i]].entry = .blockCount
                .blockCount += 1
            }

            .newIndex.add(.blockCount)
            .blockCount += 1
            if .homeOf[i] != NoValue
            {
                .addExits(function, i)
            }

            if .lastOf[i] != NoValue
            {
                var exit = .splits[.lastOf[i]].firstExit
                while exit != NoValue
                {
                    .exits[exit].block = .blockCount
                    .blockCount        += 1
                    exit               = .exits[exit].next
                }
            }
        }
    }

    // Adds the ways out of a loop from `block` that need a value of the loop.
    mtd addExits(function: *IrFunction, block: u32)
    {
        let split = ref .splits[.homeOf[block]]
        let next  = successorsOf(function.terminatorOf(block))
        for target, i in [next.first, next.second] where i < next.count
        {
            if .homeOf[target] != .homeOf[block] and
               .liveness.neededAt(target) & split.values != 0 and
               .exitTo(split, target) == NoValue
            {
                .exits.add({target: target, next: split.firstExit})
                split.firstExit = cast(u32, .exits.count - 1)
            }
        }
    }

    // Returns the new block between the loop and `target`, or `NoValue`.
    mtd exitTo(split: *const SplitLoop, target: u32)->u32
    {
        var exit = split.firstExit
        while exit != NoValue and .exits[exit].target != target
        {
            exit = .exits[exit].next
        }

        return exit
    }

    mtd rebuild(function: *IrFunction)
    {
        .code.clear()
        .blocks.clear()
        for ref block, i in function.blocks
        {
            if .firstOf[i] != NoValue
            {
                let split = .splits[.firstOf[i]]
                .addBlock(ref split, function, .liveness.neededAt(split.header), .newIndex[split.header], isEntry: true)
            }

            let first = cast(u32, .code.count)
            .code.add(rangeOf(ref function.code, block.first, block.count))
            .blocks.add({first, block.count})
            let last = .code.backPtr()
            if last.op == .Jump or last.op == .Branch
            {
                last.a = .targetOf(cast(u32, i), last.a)
            }

            if last.op == .Branch
            {
                last.b = .targetOf(cast(u32, i), last.b)
            }

            if .lastOf[i] != NoValue
            {
                let split = .splits[.lastOf[i]]
                var exit  = split.firstExit
                while exit != NoValue
                {
                    let target = .exits[exit].target
                    .addBlock(ref split, function, .liveness.neededAt(target), .newIndex[target], isEntry: false)
                    exit = .exits[exit].next
                }
            }
        }

        swap(ref function.code, ref .code)
        swap(ref function.blocks, ref .blocks)
    }

    // Writes a block that copies the values in `needed` to or from the ones of a loop.
    mtd addBlock(split: *const SplitLoop, function: *IrFunction, needed: u64, target: u32, isEntry: bool)
    {
        let first = cast(u32, .code.count)
        var left  = needed & split.values
        while left != 0
        {
            let it = .copyOf(split, left & (~left + #wrap 1))
            .code.add(IrInst{op: .Copy,
                             type: function.values[it.value],
                             dst: isEntry ? it.copy : it.value,
                             a: isEntry ? it.value : it.copy})
            left &= left - 1
        }

        .code.add(IrInst{op: .Jump, dst: NoValue, a: target})
        .blocks.add({first, cast(u32, .code.count) - first})
    }

    // Returns where a jump from the old block `from` to the old block `target` goes now.
    mtd targetOf(from, target: u32)->u32
    {
        let home = .homeOf[from]
        if home != .homeOf[target]
        {
            let exit = home == NoValue ? NoValue : .exitTo(ref .splits[home], target)
            if exit != NoValue
            {
                return .exits[exit].block
            }
        }

        // Every other way into a loop goes through its header.
        let next = .homeOf[target]
        return next != NoValue and next != home and .splits[next].values != 0 ? .splits[next].entry : .newIndex[target]
    }
}
