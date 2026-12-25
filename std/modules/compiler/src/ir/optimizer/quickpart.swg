#global internal

using Core

// Keeps only the short way through a function that calls itself, for a call to do it before it is made.
//
// ```text
// func size(node)                    count += size(node.left)
// {
//     if not node                    left = node.left
//     {                              if left
//         return 0                   {
//     }                                  count += size(left)
//                                    }
//     ...
// }
// ```
//
// Half of the calls of a search end at once. Neither these calls nor the registers that they save are then needed. The
// other calls look twice at what the short way tests, which costs little and changes nothing.
struct QuickPart
{
    private
    {
        isQuick: Array!{bool}     // Blocks that lead to a return at once
        isWhole: Array!{bool}     // Those that lead to nothing else
        blocks:  Array!{u32}      // Blocks that can be made again, each one after those that lead to it
        places:  Array!{u32}      // New index of each block
    }
}

private const MaxQuickSize  = 16_u32     // Instructions
private const MaxSeenSize   = 32_u32     // The same, with the blocks that lead to no return
private const MaxSeenBlocks = 8_u64

impl QuickPart
{
    // Writes the short way of `function`, of index `index`, in `part`, which calls the function for the rest. Returns whether
    // there is one that calls often take. `graph` must know the loops.
    mtd run(function: *IrFunction, index: u32, graph: *FlowGraph, part: *IrFunction)->bool
        where ends .blocks
        where ends .isQuick
        where ends .isWhole
        where ends .places
        where ends part.arguments
        where ends part.blocks
        where ends part.code
        where ends part.slots
        where ends part.values
        where function.code keeps graph
    {
        .findBlocks(function, graph)
        var size = 0_u32
        for block in .blocks where .isQuick[block]
        {
            size += function.blocks[block].count
        }

        if size == 0 or
           size > MaxQuickSize or
           not .isQuick[0] or
           .isWhole[0] or
           not .isUseful(function, graph)
        {
            return false
        }

        .write(function, index, part)
        return true
    }
}

private impl QuickPart
{
    // Finds the blocks of the short way, among those that the start of the function leads to.
    mtd findBlocks(function: *IrFunction, graph: *const FlowGraph)
    {
        reset(ref .isQuick, function.blocks.count, false)
        reset(ref .isWhole, function.blocks.count, false)
        reset(ref .places, function.blocks.count, NoValue)
        .blocks.clear()
        var size = 0_u32
        for block in graph.order
        {
            var isReached = block == 0
            for before in graph.predecessorsOf(block)
            {
                isReached = isReached or .places[before] != NoValue
            }

            // The first test of a loop comes before all its turns.
            let count = function.blocks[block].count
            let loop  = graph.loopOf[block]
            if not isReached or
               size + count > MaxSeenSize or
               .blocks.count == MaxSeenBlocks or
               loop != NoValue and
               graph.loops[loop].header != block or
               not isRepeatable(function, block)
            {
                continue
            }

            size += count
            .places[block] = 0
            .blocks.add(block)
        }

        // A block that leads to no return has nothing to do here.
        var i = .blocks.count
        while i != 0
        {
            i -= 1
            let block = .blocks[i]
            let next  = successorsOf(function.terminatorOf(block))
            .isQuick[block] = next.count == 0 or .isQuick[next.first] or next.count == 2 and .isQuick[next.second]
            .isWhole[block] = next.count == 0 or .isWhole[next.first] and (next.count == 1 or .isWhole[next.second])
        }
    }

    // Tells whether a branch that often goes to a return does it. An equality with something else than zero is rare.
    mtd isUseful(function: *IrFunction, graph: *FlowGraph)->bool
    {
        let definitions = graph.describeValues(function)
        for block in .blocks where .isQuick[block]
        {
            let last = function.terminatorOf(block)
            if last.op != .Branch or .isWhole[last.a] == .isWhole[last.b]
            {
                continue
            }

            let at = definitions.isVariable[last.dst] ? NoValue : definitions.at[last.dst]
            if at == NoValue
            {
                continue
            }

            let test  = ref function.code[at]
            let other = test.op != .Eq and test.op != .Ne or definitions.isVariable[test.b] ? NoValue : definitions.at[test.b]
            if traitsOf(test.op) & .Compares and
               (test.op != .Eq and
                test.op != .Ne or
                other != NoValue and
                function.code[other].op == .Const and
                function.code[other].imm == 0)
            {
                return true
            }
        }

        return false
    }

    // Returns the new index of `target`, to which `block` leads, or `other` when the short way ends there.
    mtd placeAfter(block, target, other: u32)->u32
    {
        return .isQuick[target] and .places[target] > .places[block] ? .places[target] : other
    }

    mtd write(function: *IrFunction, index: u32, part: *IrFunction)
    {
        part.returnType = function.returnType
        part.paramCount = function.paramCount
        part.code.clear()
        part.blocks.clear()
        part.slots.clear()
        part.arguments.clear()
        part.values.clear()
        part.values.add(function.values.toSlice())
        var count = 0_u32
        for block in .blocks where .isQuick[block]
        {
            .places[block] = count
            count += 1
        }

        for block in .blocks where .isQuick[block]
        {
            let range = function.blocks[block]
            let first = cast(u32, part.code.count)
            part.code.add(function.code[range.first until range.first + range.count])
            let last = part.code.backPtr()
            if last.op != .Return
            {
                last.a = .placeAfter(block, last.a, count)
            }

            if last.op == .Branch
            {
                last.b = .placeAfter(block, last.b, count)
            }

            part.blocks.add(IrBlock{first, range.count})
        }

        // The call as it was, for everything else.
        let first    = cast(u32, part.code.count)
        let result   = part.returnType == .Void ? NoValue : part.addValue(part.returnType)
        let position = function.code[0].position
        for i in part.paramCount
        {
            part.arguments.add(i)
        }

        part.code.add(IrInst{op: .Call, type: part.returnType, dst: result, a: index, b: 0, position: position, imm: part.paramCount})
        part.code.add(IrInst{op: .Return, type: part.returnType, dst: NoValue, a: result, b: NoValue, position: position})
        part.blocks.add(IrBlock{first, 2})
    }
}

// Tells whether a block can run once more before the function does. The parameters must stay as they are.
private func isRepeatable(function: *IrFunction, block: u32)->bool
{
    let range = function.blocks[block]
    for at in range.first until range.first + range.count
    {
        let inst   = ref function.code[at]
        let traits = traitsOf(inst.op)
        if traits & (.Effect | .Divides | .ReadsList | .ReadsDst) and
           not (traits & .Ends) or
           inst.op == .SlotAddress or
           inst.op == .Trap or
           writesValue(inst) and
           inst.dst < function.paramCount
        {
            return false
        }
    }

    return true
}
