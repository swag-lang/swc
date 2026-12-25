#global public

using Core

// Writes the end of a turn a second time before the loop, for the turns that stop early.
//
// ```text
// for cell in cells where cell == 0 { ... }
// ```
//
// A turn without work jumps to the test of the loop, then back to its start. With a copy of this test just before the
// start, it takes one jump instead of two.
//
// The passes that copy the turns of a loop want a single test, so call it after the optimizer, before [[Compiler.shareSlots]].
// At most `workers` threads take part, or one per processor when it is zero, and the result does not depend on their number.
func copyLatches(module: *IrModule, workers = 0_u32)
{
    forEachGroup(module.functions.count, workersFor(module, workers), func|module|(start, end: u64)
    {
        var copier: LatchCopier
        var cfg:    CfgSimplifier
        var graph:  FlowGraph
        for i in start until end
        {
            let function = ref module.functions[i]
            if canStopEarly(function)
            {
                // The steps before can have left blocks that nothing reaches.
                discard cfg.run(function)
                graph.forgetValues()
                graph.build(function)
                graph.findLoops()
                if copier.run(function, ref graph)
                {
                    function.fit()
                }
            }
        }
    })
}

private struct LatchCopier
{
    copied:   Array!{u32}     // Latch of each loop to copy, by header, or `NoValue`
    newIndex: Array!{u32}
    uses:     Array!{u32}     // Reads and definitions of each value
    code:     Array!{IrInst}
    blocks:   Array!{IrBlock}
}

private const MaxLatchSize = 8_u32     // Instructions, some of them constants

private impl LatchCopier
{
    // Copies the latches of `function`, and tells whether there was one. `graph` must know the loops.
    mtd run(function: *IrFunction, graph: *const FlowGraph)->bool
    {
        var hasFound = false
        .copied.clear()
        for ref loop in graph.loops
        {
            let latch = .latchOf(function, graph, loop.header)
            if latch == NoValue
            {
                continue
            }

            if not hasFound
            {
                reset(ref .copied, function.blocks.count, NoValue)
                hasFound = true
            }

            .copied[loop.header] = latch
        }

        if hasFound
        {
            .rebuild(function)
        }

        return hasFound
    }

    // Returns the only block that jumps back to `header` when a turn can jump to it, or `NoValue`.
    mtd latchOf(function: *IrFunction, graph: *const FlowGraph, header: u32)->u32
    {
        var latch = NoValue
        for from in graph.predecessorsOf(header) where graph.dominates(header, from)
        {
            if latch != NoValue
            {
                return NoValue
            }

            latch = from
        }

        if latch == NoValue or latch <= header or header == 0
        {
            return NoValue
        }

        let block = function.blocks[latch]
        let last  = function.terminatorOf(latch)
        if block.count > MaxLatchSize or last.op != .Branch or last.a == last.b
        {
            return NoValue
        }

        for ref inst in function.code.toSlice()[block.first until block.first + block.count - 1] where traitsOf(inst.op) & (.Effect | .LoadsMemory)
        {
            return NoValue
        }

        for from in graph.predecessorsOf(latch) where isEarlyEnd(function, from, latch)
        {
            return latch
        }

        return NoValue
    }

    mtd rebuild(function: *IrFunction)
    {
        reset(ref .newIndex, function.blocks.count, 0)
        var count = 0_u32
        for i in cast(u32, function.blocks.count)
        {
            count        += .copied[i] != NoValue ? 1 : 0
            .newIndex[i] = count
            count        += 1
        }

        reset(ref .uses, function.values.count, 0)
        for ref inst in function.code
        {
            .count(function, inst, 1)
        }

        .code.clear()
        .blocks.clear()
        for i in cast(u32, function.blocks.count)
        {
            if .copied[i] != NoValue
            {
                .write(function, .copied[i], isCopy: true)
            }

            .write(function, i, isCopy: false)
        }

        swap(ref function.code, ref .code)
        swap(ref function.blocks, ref .blocks)
    }

    mtd write(function: *IrFunction, index: u32, isCopy: bool)
    {
        let block = function.blocks[index]
        .blocks.add(IrBlock{cast(u32, .code.count), block.count})
        for ref inst in function.code.toSlice()[block.first until block.first + block.count]
        {
            .code.add(inst)
        }

        if isCopy
        {
            .renameValues(function, .code.toSlice()[.blocks.back().first until .code.count])
        }

        let last = .code.backPtr()
        if last.op != .Jump and last.op != .Branch
        {
            return
        }

        if last.op == .Branch
        {
            last.b = .targetOf(function, index, last.b, isCopy)
        }

        last.a = .targetOf(function, index, last.a, isCopy)
    }

    // Adds `change` to the uses of what `inst` reads and writes. The new names of the copies are not counted.
    mtd count(function: *IrFunction, inst: *IrInst, change: s32)
    {
        visitReads(function, inst)
        {
            .countValue(deref operand, change)
        }

        if writesValue(inst)
        {
            .countValue(inst.dst, change)
        }
    }

    mtd countValue(value: u32, change: s32)
    {
        if value < .uses.count
        {
            .uses[value] = cast(u32, cast(s32, .uses[value]) + change)
        }
    }

    // Gives new names in the copy `code` to the values that only the latch uses, such as the result of its test.
    mtd renameValues(function: *IrFunction, code: [..] IrInst)
    {
        for ref inst in code
        {
            .count(function, inst, -1)
        }

        for ref inst, i in code where writesValue(inst) and .uses[inst.dst] == 0
        {
            let old     = inst.dst
            let renamed = function.addValue(function.values[old])
            inst.dst = renamed
            for ref reader in code[i + 1 until code.count]
            {
                visitReads(function, reader)
                {
                    if deref operand == old
                    {
                        deref operand = renamed
                    }
                }
            }
        }

        for ref inst in code
        {
            .count(function, inst, 1)
        }
    }

    // Returns where a jump from the old block `from` to the old block `target` goes now.
    mtd targetOf(function: *IrFunction, from, target: u32, isCopy: bool)->u32
    {
        if not isCopy and isEarlyEnd(function, from, target)
        {
            for latch, header in .copied where latch == target
            {
                return .newIndex[header] - 1
            }
        }

        return .newIndex[target]
    }
}

// Tells whether a block of `function` that jumps back can be reached before the end of a turn.
private func canStopEarly(function: *IrFunction)->bool
{
    for ref block, i in function.blocks where block.count <= MaxLatchSize
    {
        let last = function.terminatorOf(cast(u32, i))
        if last.op != .Branch or (last.a >= i and last.b >= i)
        {
            continue
        }

        for from in Math.min(last.a, last.b) until cast(u32, i) where isEarlyEnd(function, from, cast(u32, i))
        {
            return true
        }
    }

    return false
}

// Tells whether `from` jumps over the rest of a turn to reach `latch`.
private func isEarlyEnd(function: *IrFunction, from, latch: u32)->bool
{
    let last = function.terminatorOf(from)
    return last.op == .Branch and
           from + 1 < latch and
           (last.a == from + 1 and last.b == latch or last.b == from + 1 and last.a == latch)
}
