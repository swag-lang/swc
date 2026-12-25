#global internal

using Core

// Reads earlier what the next test needs.
//
// ```text
// v = a[i]                                v = a[i]
// while v < p { i += 1; v = a[i] }        w = a[j]
// w = a[j]                                while v < p { i += 1; v = a[i] }
// while w > p { ... }                     while w > p { ... }
// ```
//
// When the processor did not guess the first branch, it only starts what follows once it knows its result. The load is then
// done already, and the second branch waits less.
//
// The load moves to the end of the block that every path to it goes through, when all the paths from there lead to it and
// none writes in memory: the program does the same work in another order.
struct EarlyLoader
{
    private
    {
        definitions: maybe *Definitions
        region:      Array!{u32}        // Blocks between the two places
        slice:       Array!{u32}        // Instructions that compute what the test reads
        targets:     Array!{u32}        // Block that each instruction moves to, or `NoValue`
        names:       Array!{u32}        // New value that each one writes, if any
        moves:       Array!{IrInst}     // Those instructions, in order for each block
        places:      Array!{u32}        // Block that each of `moves` goes to
        code:        Array!{IrInst}
    }
}

private const MaxRegion = 4_u64
private const MaxSlice  = 8_u64

impl EarlyLoader
{
    // Changes `function`, and tells whether something moved. `graph` must be built.
    mtd run(function: *IrFunction, graph: *FlowGraph)->bool
        where .definitions keeps graph
        where ends .code
        where ends .moves
        where ends .names
        where ends .places
        where ends function.values
        where ends .region
        where ends .slice
        where ends .targets
        where function.code keeps me
        where .code keeps function
    {
        .definitions = graph.describeValues(function)
        .moves.clear()
        .places.clear()
        reset(ref .targets, function.code.count, NoValue)
        reset(ref .names, function.code.count, NoValue)
        for block in graph.order
        {
            let last = function.terminatorOf(block)
            if last.op != .Branch or graph.predecessorsOf(block).count < 2
            {
                continue
            }

            let above = graph.dominator[block]
            if above == block or
               not .findRegion(function, graph, above, block) or
               not .findSlice(function, graph, above, block)
            {
                continue
            }

            .move(function, above)
        }

        if .moves.isEmpty()
        {
            return false
        }

        .rebuild(function)
        return true
    }
}

private impl EarlyLoader
{
    // Lists the blocks between `above` and `block`, and tells whether they all lead there and write nothing.
    //
    // Only `above` leads to them: the turns of a loop that starts among them would read again.
    mtd findRegion(function: *IrFunction, graph: *const FlowGraph, above, block: u32)->bool
    {
        .region.clear()
        if function.terminatorOf(above).op != .Branch or not .follow(function, above, above, block)
        {
            return false
        }

        // The list grows while it is read.
        var next = 0_u64
        while next < .region.count
        {
            let index = .region[next]
            next += 1
            let range = function.blocks[index]
            for at in range.first until range.first + range.count - 1
            {
                if traitsOf(function.code[at].op) & .Effect
                {
                    return false
                }
            }

            if not .follow(function, index, above, block)
            {
                return false
            }
        }

        for index in .region
        {
            if not .isClosed(graph, index, above)
            {
                return false
            }
        }

        return .isClosed(graph, block, above)
    }

    // Tells whether only `above` and the blocks of the region lead to `block`.
    mtd const isClosed(graph: *const FlowGraph, block, above: u32)->bool
    {
        for before in graph.predecessorsOf(block) where before != above
        {
            var isInside = false
            for it in .region where it == before
            {
                isInside = true
                break
            }

            if not isInside
            {
                return false
            }
        }

        return true
    }

    // Adds the blocks that `from` goes to, except the end.
    mtd follow(function: *IrFunction, from, above, block: u32)->bool
    {
        let last = function.terminatorOf(from)
        if last.op != .Jump and last.op != .Branch
        {
            return false
        }

        for target in [last.a, last.op == .Branch ? last.b : last.a]
        {
            var isKnown = target == block
            for it in .region where it == target
            {
                isKnown = true
            }

            if isKnown
            {
                continue
            }

            if target == above or .region.count == MaxRegion
            {
                return false
            }

            .region.add(target)
        }

        return true
    }

    // Lists what computes the operands of the last test of `block` up to its loads, and tells whether it can all move.
    mtd findSlice(function: *IrFunction, graph: *const FlowGraph, above, block: u32)->bool
    {
        .slice.clear()
        let end  = function.blocks[block].first + function.blocks[block].count - 1
        let test = .homeIn(function, function.terminatorOf(block).dst, block, end)
        return test != NoValue and
               .findLoads(function, graph, test, above, block, 0) and
               not .slice.isEmpty()
    }

    // Returns the instruction of `block` that writes what `value` holds at `at`, or `NoValue`.
    mtd homeIn(function: *IrFunction, value, block, at: u32)->u32
    {
        let first = function.blocks[block].first
        var home  = at
        while home > first
        {
            home -= 1
            if writesValue(ref function.code[home]) and
               function.code[home].dst == value and
               .targets[home] == NoValue
            {
                return home
            }
        }

        return NoValue
    }

    // Follows the operands of the instruction at `at` up to loads, and adds these.
    mtd findLoads(function: *IrFunction, graph: *const FlowGraph, at, above, block, depth: u32)->bool
    {
        const MaxDepth = 4_u32

        let inst = function.code[at]
        if inst.op == .Load
        {
            return .addLoad(function, graph, at, above, block)
        }

        let kind = traitsOf(inst.op)
        if depth == MaxDepth or kind & (.Effect | .LoadsMemory | .ReadsList)
        {
            return true
        }

        visitReads(function, ref function.code[at])
        {
            let home = .homeIn(function, deref operand, block, at)
            if home != NoValue and not .findLoads(function, graph, home, above, block, depth + 1)
            {
                return false
            }
        }

        return true
    }

    // Adds the load at `at` with what its address needs.
    mtd addLoad(function: *IrFunction, graph: *const FlowGraph, at, above, block: u32)->bool
    {
        for i in function.blocks[block].first until at
        {
            if traitsOf(function.code[i].op) & .Effect
            {
                return false
            }
        }

        return .add(function, graph, at, above, block)
    }

    mtd add(function: *IrFunction, graph: *const FlowGraph, at, above, block: u32)->bool
    {
        for it in .slice where it == at
        {
            return true
        }

        let inst = ref function.code[at]
        let kind = traitsOf(inst.op)
        if not (kind & .Writes) or
           inst.op == .LoadThread or
           kind & (.ReadsDst | .ReadsList | .Effect | .Divides) or
           (inst.op != .Load and kind & .LoadsMemory) or
           isOptional(inst)
        {
            return false
        }

        visitReads(function, inst)
        {
            let value = deref operand
            let home  = .homeIn(function, value, block, at)
            if home != NoValue
            {
                if not .add(function, graph, home, above, block)
                {
                    return false
                }
            }
            else if not .isHeld(function, graph, value, above, block, at)
            {
                return false
            }
        }

        if .slice.count == MaxSlice or .placeOf(function, inst.dst) != NoValue
        {
            return false
        }

        .slice.add(at)
        return true
    }

    // Tells whether `value` is the same at the end of `above` and at `at`, in `block`.
    mtd isHeld(function: *IrFunction, graph: *const FlowGraph, value, above, block, at: u32)->bool
    {
        if not .definitions!.isVariable[value]
        {
            let home = .definitions.at[value]
            return home == NoValue or graph.dominates(.definitions.block[value], above) or .targets[home] != NoValue and graph.dominates(.targets[home], above)
        }

        for index in .region
        {
            let range = function.blocks[index]
            for i in range.first until range.first + range.count
            {
                if writesValue(ref function.code[i]) and function.code[i].dst == value
                {
                    return false
                }
            }
        }

        for i in function.blocks[block].first until at
        {
            if writesValue(ref function.code[i]) and function.code[i].dst == value
            {
                return false
            }
        }

        return true
    }

    // Returns the instruction of the list that writes `value`, or `NoValue`.
    mtd placeOf(function: *IrFunction, value: u32)->u32
    {
        for at in .slice where function.code[at].dst == value
        {
            return at
        }

        return NoValue
    }

    // Moves the list to the end of `above`.
    mtd move(function: *IrFunction, above: u32)
    {
        for at in .slice
        {
            var inst = function.code[at]
            visitReads(function, ref inst)
            {
                let home = .placeOf(function, deref operand)
                if home != NoValue and home < at and .names[home] != NoValue
                {
                    deref operand = .names[home]
                }
            }

            // A variable changes where it did.
            if .definitions!.isVariable[inst.dst]
            {
                .names[at] = function.addValue(function.values[inst.dst])
                inst.dst   = .names[at]
            }

            .targets[at] = above
            .moves.add(inst)
            .places.add(above)
        }
    }

    mtd rebuild(function: *IrFunction)
    {
        .code.clear()
        for ref block, i in function.blocks
        {
            let first = cast(u32, .code.count)
            for at in block.first until block.first + block.count - 1
            {
                let inst = function.code[at]
                if .targets[at] == NoValue
                {
                    .code.add(inst)
                }
                else if .names[at] != NoValue
                {
                    .code.add(IrInst{op: .Copy, type: function.values[inst.dst], dst: inst.dst, a: .names[at], position: inst.position})
                }
            }

            for inst, k in .moves where .places[k] == i
            {
                .code.add(inst)
            }

            .code.add(function.code[block.first + block.count - 1])
            deref block = IrBlock{first, cast(u32, .code.count) - first}
        }

        swap(ref function.code, ref .code)
    }
}
