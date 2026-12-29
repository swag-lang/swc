#global internal

using Core

// Replaces the branches inside of a loop by selections, when each turn does without the others.
//
// ```text
// for x in 1 until width                          for x in 1 until width
// {                                               {
//     n = [a + x]                                     n = [a + x]
//     if n == 3 or n == 2 and [b + x] != 0            t = [b + x]
//     {                                               r = n == 3 ? 1 : n == 2 ? (t != 0 ? 1 : 0) : 0
//         r = 1                                       [c + x] = r
//     }                                           }
//     else
//     {
//         r = 0
//     }
//
//     [c + x] = r
// }
// ```
//
// A loop of one block can work on vectors. [[Compiler.IfConverter]] does it for one test at a time, and never reads
// memory that the program could leave alone. Here, the whole turn is known: a place that is between two others that it
// always reads can be read too, as pages are larger than the distance between them.
struct BranchFlattener
{
    private
    {
        definitions: maybe *Definitions
        blocks:      Array!{u32}     // Blocks of the loop, each one after those that lead to it
        latch:       u32
        variables:   Array!{u32}        // Those that only some of the ways write
        names:       Array!{u32}        // What each block leaves in each of them, or `NoValue` for a value of the turn before
        rows:        Array!{u32}        // Row of `names` for each block of the function
        code:        Array!{IrInst}     // The whole turn
        all:         Array!{IrInst}
        known:       Array!{FlatAddress}     // What every turn reads or writes
    }
}

// Holds the sum of a few values and of a constant, and the bytes that an instruction reads or writes there.
private struct FlatAddress
{
    terms:  [4] u32
    count:  u32
    offset: s64
    size:   u32
}

private const MaxBlocks    = 12_u64
private const MaxVariables = 4_u64
private const MaxExtra     = 12_u32     // Instructions that a turn could do without
private const PageSize     = 4096_s64

impl BranchFlattener
{
    // Changes `function`, and tells whether it did. `graph` must know the loops. The blocks that nothing reaches any more
    // stay.
    mtd run(function: *IrFunction, graph: *FlowGraph)->bool
        where .definitions keeps graph
        where ends .all
        where ends .blocks
        where ends .code
        where ends .known
        where ends .names
        where ends .rows
        where ends .variables
        where ends function.values
        where function.code keeps me
        where .all keeps function
    {
        var isChanged = false
        for ref it, i in graph.loops
        {
            // The blocks of the other loops stay the same, but not the places of their instructions.
            if isChanged
            {
                graph.forgetValues()
            }

            if .findBlocks(function, graph, cast(u32, i), it.header)
            {
                .definitions = graph.describeValues(function)
                if .findVariables(function, graph) and .write(function, graph)
                {
                    .rebuild(function)
                    isChanged = true
                }
            }
        }

        return isChanged
    }
}

// Shape of the loop.
private impl BranchFlattener
{
    // Lists the blocks of `loop`, and tells whether all the ways of a turn meet in the last one, which alone ends the loop.
    mtd findBlocks(function: *IrFunction, graph: *const FlowGraph, loop, header: u32)->bool
    {
        .blocks.clear()
        .latch = NoValue
        for before in graph.predecessorsOf(header) where graph.isInLoop(before, loop)
        {
            if .latch != NoValue or before == header
            {
                return false
            }

            .latch = before
        }

        let last = function.terminatorOf(.latch)
        if last.op != .Branch or last.a == last.b
        {
            return false
        }

        // This order puts a block after all those that lead to it, without the way back.
        for block in graph.order where graph.isInLoop(block, loop)
        {
            if graph.loopOf[block] != loop or .blocks.count == MaxBlocks
            {
                return false
            }

            .blocks.add(block)
        }

        for block in .blocks where block != .latch
        {
            let end = function.terminatorOf(block)
            if (end.op != .Jump and end.op != .Branch) or
               graph.loopOf[end.a] != loop or
               end.op == .Branch and
               graph.loopOf[end.b] != loop
            {
                return false
            }
        }

        return .blocks[.blocks.count - 1] == .latch
    }

    mtd const isAlways(graph: *const FlowGraph, block: u32)->bool => graph.dominates(block, .latch)

    // Lists the variables that need a selection, and tells whether every instruction can run at each turn.
    mtd findVariables(function: *IrFunction, graph: *const FlowGraph)->bool
    {
        .variables.clear()
        var extra    = 0_u32
        var isStored = false
        for block in .blocks
        {
            let range    = function.blocks[block]
            let isAlways = .isAlways(graph, block)
            for at in range.first until range.first + range.count - 1
            {
                let inst   = ref function.code[at]
                let traits = traitsOf(inst.op)
                if isAlways
                {
                    isStored = isStored or inst.op == .Store
                    continue
                }

                if traits & (.Effect | .Divides | .ReadsList | .ReadsDst) or
                   traits & .LoadsMemory and
                   inst.op != .Load or
                   inst.op == .SqrtF or
                   inst.op == .DivF or
                   isOptional(inst)
                {
                    return false
                }

                extra += inst.op == .Nop or inst.op == .Copy or inst.op == .Const ? 0 : 1
                if writesValue(inst) and
                   .definitions!.isVariable[inst.dst] and
                   .indexOf(inst.dst) == NoValue
                {
                    if .variables.count == MaxVariables or isVector(function.values[inst.dst])
                    {
                        return false
                    }

                    .variables.add(inst.dst)
                }
            }
        }

        // Without a store, a turn gives something to the next one.
        return isStored and extra <= MaxExtra and not .variables.isEmpty() and .areLocal(function, graph)
    }

    mtd const indexOf(variable: u32)->u32
    {
        for it, i in .variables where it == variable
        {
            return cast(u32, i)
        }

        return NoValue
    }

    // Tells whether nothing reads the variables out of the loop.
    mtd areLocal(function: *IrFunction, graph: *const FlowGraph)->bool
    {
        let loop = graph.loopOf[.latch]
        for block in graph.order where graph.loopOf[block] != loop
        {
            let range = function.blocks[block]
            for at in range.first until range.first + range.count
            {
                var isRead = false
                visitReads(function, ref function.code[at])
                {
                    isRead = isRead or .indexOf(deref operand) != NoValue
                }

                if isRead
                {
                    return false
                }
            }
        }

        return true
    }
}

// Addresses.
private impl BranchFlattener
{
    // Returns the only instruction that writes `value`, or `NoValue`, as for those that the new code adds.
    mtd homeOf(value: u32)->u32
    {
        return value >= .definitions!.isVariable.count or .definitions.isVariable[value] ? NoValue : .definitions.at[value]
    }

    // Finds the terms of the address of the load or of the store `inst`, and tells whether this could be done.
    mtd addressOf(function: *IrFunction, inst: *const IrInst)->struct {isKnown: bool, address: FlatAddress}
    {
        const MaxSteps  = 8
        const MaxOffset = 1_s64 << 40

        var result: FlatAddress
        result.size     = sizeOf(inst.type)
        result.offset   = cast #bit(s64, inst.imm)
        result.terms[0] = inst.a
        result.count    = 1
        var i = 0_u32
        for _ in MaxSteps
        {
            if i == result.count
            {
                break
            }

            let value = result.terms[i]
            let home  = .homeOf(value)
            let sum   = home == NoValue ? IrInst{} : function.code[home]
            if sum.op != .Add
            {
                i += 1
                continue
            }

            let other = .homeOf(sum.b)
            if other != NoValue and function.code[other].op == .Const
            {
                result.offset   = result.offset + #wrap cast #bit(s64, function.code[other].imm)
                result.terms[i] = sum.a
                continue
            }

            if result.count == 4
            {
                return {false, result}
            }

            result.terms[i] = sum.a
            result.terms[result.count] = sum.b
            result.count    += 1
        }

        return {i == result.count and result.offset < MaxOffset and result.offset > -MaxOffset, result}
    }

    // Remembers the place that `inst`, which every turn runs, reads or writes.
    mtd remember(function: *IrFunction, inst: *const IrInst)
    {
        const MaxKnown = 24

        let found = .addressOf(function, inst)
        if found.isKnown and .known.count < MaxKnown
        {
            .known.add(found.address)
        }
    }

    // Tells whether `inst` reads bytes that are between those that the turn reads or writes before.
    mtd isSafe(function: *IrFunction, inst: *const IrInst)->bool
    {
        let found = .addressOf(function, inst)
        if not found.isKnown
        {
            return false
        }

        let at     = found.address
        var before = Swag.S64.Min
        var after  = Swag.S64.Max
        for ref it in .known where haveSameTerms(it, ref at)
        {
            if it.offset <= at.offset
            {
                before = Swag.max(before, it.offset)
            }

            if it.offset + it.size >= at.offset + at.size
            {
                after = Swag.min(after, it.offset + it.size)
            }
        }

        return before != Swag.S64.Min and after != Swag.S64.Max and after - before <= PageSize
    }
}

private func haveSameTerms(a, b: *const FlatAddress)->bool
{
    if a.count != b.count
    {
        return false
    }

    var used = 0_u32
    for i in a.count
    {
        var isFound = false
        for k in b.count where not isFound and (used & 1_u32 << k) == 0 and a.terms[i] == b.terms[k]
        {
            used    |= 1_u32 << k
            isFound = true
        }

        if not isFound
        {
            return false
        }
    }

    return true
}

// New code.
private impl BranchFlattener
{
    mtd nameOf(block, variable: u32)->*u32 => ref .names[.rows[block] * cast(u32, .variables.count) + variable]

    // Writes the whole turn in `code`, and tells whether it could.
    mtd write(function: *IrFunction, graph: *const FlowGraph)->bool
    {
        reset(ref .names, .blocks.count * .variables.count, NoValue)
        reset(ref .rows, function.blocks.count, NoValue)
        .code.clear()
        .known.clear()
        let count  = function.values.count
        let listed = function.arguments.count
        for block, i in .blocks
        {
            .rows[block] = cast(u32, i)
            if not .enter(function, graph, block) or not .copy(function, graph, block)
            {
                function.values.resize(count)
                function.arguments.resize(listed)
                return false
            }
        }

        return true
    }

    // Finds what the variables hold when `block` starts, from the blocks that lead to it.
    mtd enter(function: *IrFunction, graph: *const FlowGraph, block: u32)->bool
    {
        if block == .blocks[0]
        {
            return true
        }

        let before = graph.predecessorsOf(block)
        for it in before where .rows[it] == NoValue
        {
            // Blocks that lead to each other are not a loop when a turn can start by any of them.
            return false
        }

        for i in cast(u32, .variables.count)
        {
            if before.count == 1
            {
                deref .nameOf(block, i) = deref .nameOf(before[0], i)
                continue
            }

            // They are the same when nothing writes the variable since the ways parted.
            var isSame = true
            for it in before
            {
                isSame = isSame and deref .nameOf(it, i) == deref .nameOf(before[0], i)
            }

            var steps = 0_u32
            let value = isSame ? deref .nameOf(before[0], i) : .choose(function, graph.dominator[block], block, i, ref steps)
            if steps > MaxBlocks
            {
                return false
            }

            deref .nameOf(block, i) = value
        }

        return true
    }

    // Returns what the variable of index `variable` holds in `end` after the ways from `block`, or `NoValue` when it can be
    // the value of the turn before.
    mtd choose(function: *IrFunction, block, end, variable: u32, steps: *u32)->u32
    {
        deref steps += 1
        if deref steps > MaxBlocks
        {
            return NoValue
        }

        let last  = deref function.terminatorOf(block)
        let left  = last.a == end ? deref .nameOf(block, variable) : .choose(function, last.a, end, variable, steps)
        let right = last.op == .Jump ? left : last.b == end ? deref .nameOf(block, variable) : .choose(function, last.b, end, variable, steps)
        if left == right
        {
            return left
        }

        if left == NoValue or right == NoValue
        {
            return NoValue
        }

        // The condition must still be there.
        let index = .indexOf(last.dst)
        if index == NoValue and .definitions!.isVariable[last.dst]
        {
            return NoValue
        }

        let test = index == NoValue ? last.dst : deref .nameOf(block, index)
        if test == NoValue
        {
            return NoValue
        }

        let type   = function.values[.variables[variable]]
        let result = function.addValue(type)
        .code.add(IrInst{op: .Select, type: type, dst: result, a: left, b: right, position: last.position, imm: test})
        return result
    }

    // Copies the instructions of `block`, and tells whether they can all run at each turn.
    mtd copy(function: *IrFunction, graph: *const FlowGraph, block: u32)->bool
    {
        let isAlways = .isAlways(graph, block)
        let range    = function.blocks[block]
        for at in range.first until range.first + range.count
        {
            var inst    = function.code[at]
            var isKnown = true
            if inst.op == .Nop or at == range.first + range.count - 1 and block != .latch
            {
                continue
            }

            // The turn can still be refused: the call that is there must keep its own arguments.
            if traitsOf(inst.op) & .ReadsList
            {
                let from = inst.b
                inst.b = cast(u32, function.arguments.count)
                for i in inst.imm
                {
                    let value = function.arguments[from + i]
                    function.arguments.add(value)
                }
            }

            visitReads(function, ref inst)
            {
                let index = .indexOf(deref operand)
                if index != NoValue
                {
                    deref operand = deref .nameOf(block, index)
                    isKnown       = isKnown and deref operand != NoValue
                }
            }

            if not isKnown or not isAlways and inst.op == .Load and not .isSafe(function, ref inst)
            {
                return false
            }

            if isAlways and (inst.op == .Load or inst.op == .Store)
            {
                .remember(function, ref inst)
            }

            let index = writesValue(ref inst) ? .indexOf(inst.dst) : NoValue
            if index != NoValue
            {
                inst.dst = function.addValue(function.values[.variables[index]])
                deref .nameOf(block, index) = inst.dst
            }
            else if writesValue(ref inst) and .definitions!.isVariable[inst.dst]
            {
                // What the turn writes later is not what an address read before.
                .forget(inst.dst)
            }

            .code.add(inst)
        }

        return true
    }

    // Removes the places that `variable`, which changes, was a part of.
    mtd forget(variable: u32)
    {
        var i = 0_u64
        while i < .known.count
        {
            var isRead = false
            for k in .known[i].count
            {
                isRead = isRead or .known[i].terms[k] == variable
            }

            if isRead
            {
                .known.removeAt(i)
            }
            else
            {
                i += 1
            }
        }
    }

    mtd const isInTurn(block: u32)->bool
    {
        for it in .blocks where it == block
        {
            return true
        }

        return false
    }

    // Puts the turn in the first block of the loop.
    mtd rebuild(function: *IrFunction)
    {
        .all.clear()
        for ref block, i in function.blocks
        {
            let first = cast(u32, .all.count)
            if i == .blocks[0]
            {
                .all.add(.code.toSlice())
            }
            else if .isInTurn(cast(u32, i))
            {
                // Nothing leads here any more.
                .all.add(IrInst{op: .Jump, dst: NoValue, a: .blocks[0]})
            }
            else
            {
                .all.add(rangeOf(ref function.code, block.first, block.count))
            }

            deref block = IrBlock{first, cast(u32, .all.count) - first}
        }

        swap(ref function.code, ref .all)
    }
}
