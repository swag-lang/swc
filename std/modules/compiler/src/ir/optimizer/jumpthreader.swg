#global internal

using Core

// Goes straight to the block that a test leads to, from the paths that already know its result.
//
// ```text
// if c { x = load p } else { x = 0 }
// if x == 0 { a } else { b }
// ```
//
// The path where `c` is false always reaches `a`, so it goes there without the second test, after a
// copy of what it would have computed on its way. The other path is then alone in the join, and what
// it knows holds in everything that follows: reading `c` and `p` again costs nothing more.
//
// The same is done for what the path wrote in memory. A function that fails writes the address of its error, and the
// code that called it tests this place: once they are in one function, the failure goes straight to where it is handled.
struct JumpThreader
{
    private
    {
        definitions: maybe *Definitions
        known:       Array!{PathValue}     // What the path wrote, the last one winning
        isHeader:    Array!{bool}
        copied:      Array!{u32}        // Blocks of the path to copy
        code:        Array!{IrInst}     // The new code, after the one of the function
        blocks:      Array!{IrBlock}
        isShared:    Array!{bool}     // Values that several copies of one comparison compute
        budget:      u32
        join:        u32     // First block of the path
    }
}

// Holds a value that the path wrote, and its bits when they are known.
private struct PathValue
{
    value:     u32
    bits:      Folded
    isAddress: bool     // An address of the program, which is never zero
}

private const MaxPathBlocks  = 8_u64
private const MaxPathSize    = 16_u32       // Instructions copied for one path
private const MaxGrowth      = 2048_u32     // The same, for a function
private const MaxPredecessor = 16_u64       // Edges tried for one join
private const MaxDominators  = 12_u32       // Blocks visited to find a test that dominates the path

impl JumpThreader
{
    // Forgets the last function. What the next calls of [[run]] do is known by the ones that follow.
    mtd start()
        where ends .isShared
    {
        .isShared.clear()
    }

    // Threads the jumps of `function`, and tells whether there were some. `graph` must be built.
    // The blocks that nothing reaches any more stay.
    mtd run(function: *IrFunction, graph: *FlowGraph)->bool
        where .definitions keeps graph
        where ends .blocks
        where ends .code
        where ends .copied
        where ends .isHeader
        where ends .isShared
        where ends .known
        where ends function.blocks
        where ends function.code
    {
        if not hasDecidedJoin(function, graph)
        {
            return false
        }

        .definitions = graph.describeValues(function)
        .code.clear()
        .blocks.clear()
        while .isShared.count < function.values.count
        {
            .isShared.add(false)
        }

        .budget = Swag.min(MaxGrowth, cast(u32, function.code.count))
        reset(ref .isHeader, function.blocks.count, false)
        for block in graph.order
        {
            for before in graph.predecessorsOf(block) where graph.dominates(block, before)
            {
                .isHeader[block] = true
                break
            }
        }

        var found = false
        for block in graph.order where isJoin(function, graph, block) and not .isHeader[block]
        {
            let predecessors = graph.predecessorsOf(block)
            for i in predecessors.count
            {
                let before = predecessors[i]
                if .threadEdge(function, graph, before, block)
                {
                    found = true
                }
            }
        }

        if found
        {
            function.code.add(.code.toSlice())
            function.blocks.add(.blocks.toSlice())
        }

        return found
    }
}

private func isJoin(function: *IrFunction, graph: *const FlowGraph, block: u32)->bool
{
    let count = graph.predecessorsOf(block).count
    return count != 0 and count <= MaxPredecessor and function.blocks[block].count <= MaxPathSize
}

// Tells whether a join of `function` tests something.
private func hasDecidedJoin(function: *IrFunction, graph: *const FlowGraph)->bool
{
    for block in graph.order where function.terminatorOf(block).op == .Branch and isJoin(function, graph, block)
    {
        return true
    }

    return false
}

private impl JumpThreader
{
    // Makes the edge from `before` to `join` go where the tests lead, if they are decided.
    mtd threadEdge(function: *IrFunction, graph: *const FlowGraph, before, join: u32)->bool
    {
        let last = function.terminatorOf(before)
        if last.op == .Branch and last.a == last.b
        {
            return false
        }

        .known.clear()
        .copied.clear()
        .join = join
        var block  = join
        var size   = 0_u32
        var used   = 0_u64     // Blocks up to the last test decided
        var target = join
        while .copied.count < MaxPathBlocks and block < function.blocks.count and not .isHeader[block]
        {
            let it = function.blocks[block]
            size += it.count - 1
            if size > Swag.min(MaxPathSize, .budget) or not .follow(function, graph, before, block)
            {
                break
            }

            .copied.add(block)
            let end = function.terminatorOf(block)
            if end.op == .Jump
            {
                block = end.a
                continue
            }

            let test = end.op == .Branch ? .bitsOf(function, graph, before, end.dst) : Folded{}
            if not test.isKnown
            {
                break
            }

            block  = test.bits & 1 ? end.a : end.b
            target = block
            used   = .copied.count
        }

        if not used
        {
            return false
        }

        .copyPath(function, used, target)
        let entry = cast(u32, function.blocks.count + .blocks.count - 1)
        if last.a == join
        {
            last.a = entry
        }
        else
        {
            last.b = entry
        }

        return true
    }

    // Computes what is known after `block`, and tells whether its code can be copied.
    mtd follow(function: *IrFunction, graph: *const FlowGraph, before, block: u32)->bool
    {
        let it = function.blocks[block]
        for at in it.first until it.first + it.count - 1
        {
            let inst = ref function.code[at]
            if inst.op == .Nop
            {
                continue
            }

            if not writesValue(inst) or traitsOf(inst.op) & (.Effect | .Divides)
            {
                return false
            }

            let isLoad = inst.op == .Load and inst.type >= .I8 and inst.type <= .I64
            let stored = isLoad ? .storedAt(function, graph, before, inst) : NoValue
            if stored != NoValue
            {
                .known.add({inst.dst, .constantOf(function, stored), .isAddress(function, stored)})
                continue
            }

            .known.add({inst.dst, .resultOf(function, graph, before, inst), inst.op == .Copy and .isAddress(function, inst.a)})
        }

        return true
    }

    mtd resultOf(function: *IrFunction, graph: *const FlowGraph, before: u32, inst: *const IrInst)->Folded
    {
        let traits = traitsOf(inst.op)
        if inst.op == .Const
        {
            return {true, inst.imm}
        }

        if traits & .LoadsMemory or not (traits & .ReadsA)
        {
            return {}
        }

        if inst.op == .Select
        {
            let condition = .bitsOf(function, graph, before, cast(u32, inst.imm))
            return condition.isKnown ? .bitsOf(function, graph, before, condition.bits & 1 ? inst.a : inst.b) : {}
        }

        let from = function.values[inst.a]
        if not isInteger(from) or not isInteger(inst.type) or traits & .ReadsImm
        {
            return {}
        }

        if (inst.op == .Eq or inst.op == .Ne) and .isAddress(function, inst.a)
        {
            let other = .bitsOf(function, graph, before, inst.b)
            return other.isKnown and other.bits == 0 ? Folded{true, inst.op == .Ne ? 1 : 0} : {}
        }

        if inst.op == .Eq or inst.op == .Ne
        {
            let tested = .comparedBefore(function, graph, before, inst)
            if tested.isKnown
            {
                return tested
            }

            // The same comparison, or the opposite one. The path can go around a loop and change what it compares.
            if .isStable(inst.dst) and .isKept(function, inst.a) and .isKept(function, inst.b)
            {
                let decided = .testedBefore(function, graph, before, inst.dst, inst)
                if decided.isKnown
                {
                    return decided
                }
            }
        }

        let a = .bitsOf(function, graph, before, inst.a)
        if inst.op == .Copy or not a.isKnown
        {
            return a
        }

        if not (traits & .ReadsB)
        {
            return foldUnary(inst.op, inst.type, from, a.bits)
        }

        let b = .bitsOf(function, graph, before, inst.b)
        return b.isKnown ? foldBinary(inst.op, inst.type, a.bits, b.bits) : {}
    }

    // Tells whether `value` is an address of the program where the path is.
    mtd isAddress(function: *IrFunction, value: u32)->bool
    {
        var i = .known.count
        while i
        {
            i -= 1
            if .known[i].value == value
            {
                return .known[i].isAddress
            }
        }

        if .definitions!.isVariable[value] or .definitions.at[value] == NoValue
        {
            return false
        }

        let op = function.code[.definitions.at[value]].op
        return op == .GlobalAddress or op == .SlotAddress or op == .FuncAddress
    }

    // Returns the value, written once, that the last blocks before the join stored where `load` reads, or `NoValue`.
    mtd storedAt(function: *IrFunction, graph: *const FlowGraph, before: u32, load: *const IrInst)->u32
    {
        if .definitions!.isVariable[load.a]
        {
            return NoValue
        }

        const MaxSteps = 4
        var block = before
        for _ in MaxSteps
        {
            let it = function.blocks[block]
            var at = it.first + it.count
            while at != it.first
            {
                at -= 1
                let inst = ref function.code[at]
                if not (traitsOf(inst.op) & .Effect) or inst.op == .Jump or inst.op == .Branch
                {
                    continue
                }

                if inst.op != .Store or inst.a != load.a
                {
                    return NoValue
                }

                if inst.imm == load.imm and inst.type == load.type
                {
                    return .definitions.isVariable[inst.b] ? NoValue : inst.b
                }

                // An offset can be negative.
                let ahead = inst.imm - #wrap load.imm
                if ahead < sizeOf(load.type) or 0_u64 - #wrap ahead < sizeOf(inst.type)
                {
                    return NoValue
                }
            }

            let predecessors = graph.predecessorsOf(block)
            if predecessors.count != 1
            {
                break
            }

            block = predecessors[0]
        }

        return NoValue
    }

    // Returns the bits of `value` where the path is, when they are known.
    mtd bitsOf(function: *IrFunction, graph: *const FlowGraph, before, value: u32)->Folded
    {
        var i = .known.count
        while i
        {
            i -= 1
            if .known[i].value == value
            {
                return .known[i].bits
            }
        }

        if .isStable(value)
        {
            let constant = .constantOf(function, value)
            return constant.isKnown ? constant : .testedBefore(function, graph, before, value, .testOf(function, NoValue, value))
        }

        // The last blocks of the path, before the join, are the only ones that lead to it.
        const MaxSteps = 4
        var block = before
        for _ in MaxSteps
        {
            let it = function.blocks[block]
            var at = it.first + it.count
            while at != it.first
            {
                at -= 1
                let inst = ref function.code[at]
                if writesValue(inst) and inst.dst == value
                {
                    let isMove = inst.op == .Copy and not .definitions!.isVariable[inst.a]
                    return isMove ? .constantOf(function, inst.a) : inst.op == .Const ? Folded{true, inst.imm} : {}
                }
            }

            let predecessors = graph.predecessorsOf(block)
            if predecessors.count != 1
            {
                break
            }

            block = predecessors[0]
        }

        return {}
    }

    // Tells whether all the definitions of `value` give it the same result, for as long as what they read does not change.
    //
    // The copies of a path compute again, where they are, what the original computed: no way skips them.
    mtd const isStable(value: u32)->bool => .isFixed(value) or .isShared[value]

    // Tells whether `value` is written once, or always with one constant.
    mtd const isFixed(value: u32)->bool => not .definitions!.isVariable[value] or .definitions.isConstant[value]

    // Returns the bits of `value`, written once, when its definition is a constant.
    mtd const constantOf(function: *IrFunction, value: u32)->Folded
    {
        let at = .definitions!.at[value]
        return at != NoValue and function.code[at].op == .Const ? Folded{true, function.code[at].imm} : {}
    }

    // Finds the bits of `value`, written once, in the tests that lead to the join: the last one of it, or one that found it
    // equal to a constant. `test` is the comparison that computes it, if it is one.
    mtd testedBefore(function: *IrFunction, graph: *const FlowGraph, before, value: u32, test: maybe *const IrInst)->Folded
    {
        if not isInteger(function.values[value])
        {
            return {}
        }

        // The edge itself can be one of the ways of the test.
        let first = function.terminatorOf(before)
        if first.op == .Branch and first.a != first.b
        {
            let found = .decidedBy(function, before, first.a == .join, value, test)
            if found.isKnown
            {
                return found
            }
        }

        var block = before
        for _ in MaxDominators
        {
            let above = graph.dominator[block]
            if above == block
            {
                break
            }

            block = above
            let last = function.terminatorOf(above)
            if last.op != .Branch or last.a == last.b or not .isStable(last.dst)
            {
                continue
            }

            // A way that was threaded already leads to a new block, which dominates none of the old ones.
            for side, i in [last.a, last.b] where side < function.blocks.count
            {
                let found = .decidedBy(function, above, i == 0, value, test)
                if found.isKnown and
                   graph.predecessorsOf(side).count == 1 and
                   graph.dominates(side, before)
                {
                    return found
                }
            }

            if last.dst == value
            {
                break
            }
        }

        return {}
    }

    // Returns the comparison that computes `value`, read at the end of `block`, or `null`.
    mtd testOf(function: *IrFunction, block, value: u32)->maybe *const IrInst
    {
        var found = NoValue
        if block != NoValue
        {
            let it = function.blocks[block]
            for at in it.first until it.first + it.count where writesValue(ref function.code[at]) and function.code[at].dst == value
            {
                found = at
            }
        }

        // The other definitions of a shared value can have another form.
        if found == NoValue and not .definitions!.isVariable[value]
        {
            found = .definitions!.at[value]
        }

        if found == NoValue or function.code[found].op != .Eq and function.code[found].op != .Ne
        {
            return null
        }

        return ref function.code[found]
    }

    // Returns the bits of `value`, written once, that one way of the branch of `block` tells: `value` is its condition, what
    // it compares with a constant, or the result of `other`, a comparison of the same numbers.
    mtd decidedBy(function: *IrFunction, block: u32, isTaken: bool, value: u32, other: maybe *const IrInst)->Folded
    {
        let condition = function.terminatorOf(block).dst
        if condition == value
        {
            return {true, isTaken ? 1_u64 : 0}
        }

        let test = .isStable(condition) ? .testOf(function, block, condition) : null
        if not test or not .isFixed(test.a) or not .isFixed(test.b)
        {
            return {}
        }

        if test.a == value
        {
            return isTaken == (test.op == .Eq) ? .constantOf(function, test.b) : {}
        }

        if other and
           other.type == test.type and
           other.a == test.a and
           .isEqual(function, other.b, test.b)
        {
            return {true, isTaken == (test.op == other.op) ? 1_u64 : 0}
        }

        return {}
    }

    // Finds the result of the comparison `inst` of a variable, in the last blocks that lead to the join, when one of them
    // made the same one.
    //
    // A search that a function did has several places where it reads, and its caller tests again how it ended.
    mtd comparedBefore(function: *IrFunction, graph: *const FlowGraph, before: u32, inst: *const IrInst)->Folded
    {
        const MaxSteps = 4
        if not .definitions!.isVariable[inst.a] or
           .isWritten(inst.a) or
           .definitions.isVariable[inst.b] or
           .isWritten(inst.b)
        {
            return {}
        }

        let source   = .sourceOf(function, graph, before, inst.a)
        var isCopied = false     // The code being read comes before the copy
        var block    = before
        var next     = .join
        for _ in MaxSteps
        {
            let last = function.terminatorOf(block)
            if last.op == .Branch and last.a != next and last.b != next
            {
                // This way was threaded already, and leads to a new block.
                return {}
            }

            let it      = function.blocks[block]
            var at      = it.first + it.count - 1
            var isFound = last.op != .Branch or last.a == last.b
            while at != it.first
            {
                at -= 1
                let test = ref function.code[at]
                if not writesValue(test)
                {
                    continue
                }

                // What the test compared must still be there. The variable can be a copy of what an earlier one compared.
                if test.dst == inst.a
                {
                    if source == NoValue
                    {
                        return {}
                    }

                    isCopied = true
                }

                if isFound or test.dst != last.dst
                {
                    continue
                }

                isFound = true
                if (test.op == .Eq or test.op == .Ne) and
                   test.type == inst.type and
                   (test.a == source or test.a == inst.a and not isCopied) and
                   .isEqual(function, test.b, inst.b)
                {
                    return {true, (last.a == next) == (test.op == inst.op) ? 1_u64 : 0}
                }
            }

            let predecessors = graph.predecessorsOf(block)
            if predecessors.count != 1
            {
                break
            }

            next  = block
            block = predecessors[0]
        }

        return {}
    }

    // Returns the value, written once, that the variable `value` was last a copy of at the end of `before`, or `NoValue`.
    mtd sourceOf(function: *IrFunction, graph: *const FlowGraph, before, value: u32)->u32
    {
        const MaxSteps = 4
        var block = before
        for _ in MaxSteps
        {
            let it = function.blocks[block]
            var at = it.first + it.count
            while at != it.first
            {
                at -= 1
                let inst = ref function.code[at]
                if writesValue(inst) and inst.dst == value
                {
                    return inst.op == .Copy and not .definitions!.isVariable[inst.a] ? inst.a : NoValue
                }
            }

            let predecessors = graph.predecessorsOf(block)
            if predecessors.count != 1
            {
                break
            }

            block = predecessors[0]
        }

        return NoValue
    }

    // Tells whether `value` always holds the same number from the test that found it to the end of the path.
    mtd isKept(function: *IrFunction, value: u32)->bool
    {
        return .isFixed(value) and (not .isWritten(value) or .constantOf(function, value).isKnown)
    }

    mtd const isWritten(value: u32)->bool
    {
        for ref item in .known where item.value == value
        {
            return true
        }

        return false
    }

    // Tells whether two values, each one written once, are the same one or the same constant.
    mtd isEqual(function: *IrFunction, one, other: u32)->bool
    {
        if one == other
        {
            return true
        }

        if not .isFixed(one) or not .isFixed(other)
        {
            return false
        }

        let a = .constantOf(function, one)
        let b = .constantOf(function, other)
        return a.isKnown and b.isKnown and a.bits == b.bits
    }

    // Writes a block with the code of the first `count` blocks of the path, that goes to `target`.
    mtd copyPath(function: *IrFunction, count: u64, target: u32)
    {
        let first = cast(u32, function.code.count + .code.count)
        for i in count
        {
            let it = function.blocks[.copied[i]]
            for at in it.first until it.first + it.count - 1 where function.code[at].op != .Nop
            {
                let inst = ref function.code[at]
                .code.add(deref inst)
                if (inst.op == .Eq or inst.op == .Ne) and
                   .isStable(inst.dst) and
                   .isFixed(inst.a) and
                   .isFixed(inst.b)
                {
                    .isShared[inst.dst] = true
                }
            }
        }

        let position = function.terminatorOf(.copied[count - 1]).position
        .code.add(IrInst{op: .Jump, dst: NoValue, a: target, position: position})
        let size = cast(u32, function.code.count + .code.count) - first
        .blocks.add(IrBlock{first, size})
        .budget -= Swag.min(size, .budget)
    }
}
