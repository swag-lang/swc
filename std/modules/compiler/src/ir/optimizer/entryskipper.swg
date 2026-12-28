#global internal

using Core

// Calls the rest of a function that [[Compiler.splitEntries]] cuts, instead of the function, where the short way is done already.
//
// [[Compiler.QuickPart]] puts the short way before the calls of a function to itself. When it goes on to one of them, the
// function would do the same tests again, with the same answers. The rest receives the values that these tests computed.
struct EntrySkipper
{
    private
    {
        at:     Array!{u32}      // Last instruction that writes each value
        before: Array!{u32}      // Last block that leads to each one
        chain:  Array!{u32}      // Instructions that run just before a call, from the last one
        facts:  Array!{Fact}     // What the branches before it tested
        known:  Array!{u32}      // What each value of the short way would be, or `NoValue`
    }

    private struct Fact
    {
        value:  u32
        isTrue: bool
    }
}

// What [[Compiler.EntrySkipper]] needs to know of the cut.
struct EntryCut
{
    index:    u32                     // Index of the function
    exit:     u32                     // First block of the rest
    entry:    [..] const u32 = []     // Blocks of the short way
    passed:   [..] const u32 = []     // Values that the rest receives
    arrivals: *const Array!{u32}      // Jumps to each block
    writes:   *const Array!{u32}      // Definitions of each value
    origins:  *const Array!{u32}      // Instruction of the short way that writes each value, or `NoValue`
    isPassed: *const Array!{bool}     // Values that the rest knows
    inRest:   *const Array!{bool}     // Blocks of the rest
}

impl EntrySkipper
{
    // Changes the calls of `function` to itself that `cut` lets skip the short way. They then call `NoValue`.
    mtd run(function: *IrFunction, cut: *const EntryCut)
        where ends .at
        where ends .before
        where ends .chain
        where ends .facts
        where ends .known
        where ends function.arguments
    {
        reset(ref .at, function.values.count, NoValue)
        reset(ref .before, function.blocks.count, NoValue)
        for i in function.paramCount where cut.writes[i]
        {
            return
        }

        for i in cast(u32, function.blocks.count)
        {
            let block = function.blocks[i]
            let next  = successorsOf(function.terminatorOf(i))
            for k in next.count
            {
                .before[k ? next.second : next.first] = i
            }

            for k in block.first until block.first + block.count where writesValue(ref function.code[k])
            {
                .at[function.code[k].dst] = k
            }
        }

        for i in cast(u32, function.blocks.count) where cut.inRest[i]
        {
            let block = function.blocks[i]
            for k in block.first until block.first + block.count
            {
                let inst = ref function.code[k]
                if inst.op != .Call or inst.a != cut.index
                {
                    continue
                }

                .findChain(function, cut, i, k)
                if not .facts.isEmpty() and .follow(function, cut, inst)
                {
                    let list = cast(u32, function.arguments.count)
                    for value in cut.passed
                    {
                        function.arguments.add(.known[value])
                    }

                    inst.a   = NoValue
                    inst.b   = list
                    inst.imm = cut.passed.count
                }
            }
        }
    }
}

private impl EntrySkipper
{
    // Finds what always runs just before the instruction `at` of `block`, as long as nothing changes the memory.
    mtd findChain(function: *IrFunction, cut: *const EntryCut, block, at: u32)
    {
        const MaxBlocks = 8
        .chain.clear()
        .facts.clear()
        var current = block
        var end     = at
        for _ in MaxBlocks
        {
            let first = function.blocks[current].first
            while end != first
            {
                end -= 1
                let traits = traitsOf(function.code[end].op)
                if traits & .Effect and not (traits & .Ends)
                {
                    return
                }

                .chain.add(end)
            }

            if cut.arrivals[current] != 1
            {
                return
            }

            let previous = .before[current]
            let last     = function.terminatorOf(previous)
            if last.op == .Branch and cut.writes[last.dst] <= 1
            {
                .facts.add(Fact{last.dst, last.a == current})
            }

            current = previous
            end     = function.blocks[current].first + function.blocks[current].count
        }
    }

    // Goes through the short way as the function would do for `call`. Returns whether what is known before the call is enough to
    // reach the rest, with all that it needs.
    mtd follow(function: *IrFunction, cut: *const EntryCut, call: *const IrInst)->bool
    {
        reset(ref .known, function.values.count, NoValue)
        for i in function.paramCount
        {
            .known[i] = function.arguments[call.b + i]
        }

        var current = 0_u32
        while current != cut.exit
        {
            if current and not Slice.contains(cut.entry, current)
            {
                return false
            }

            let block = function.blocks[current]
            for k in block.first until block.first + block.count
            {
                let inst = ref function.code[k]
                if writesValue(inst)
                {
                    .known[inst.dst] = inst.op == .Copy ? .known[inst.a] : inst.op == .Const ? inst.dst : .find(function, cut, inst)
                }
            }

            let last = function.terminatorOf(current)
            if last.op == .Jump
            {
                current = last.a
                continue
            }

            if last.op != .Branch
            {
                return false
            }

            let test = .answerOf(function, cut, last.dst)
            if not test.isKnown
            {
                return false
            }

            current = test.isTrue ? last.a : last.b
        }

        // The rest has no other value of the short way than the ones it receives or writes again.
        for value in cut.passed
        {
            let given = .known[value]
            if given == NoValue or (given < function.paramCount or cut.origins[given] != NoValue) and not cut.isPassed[given]
            {
                return false
            }
        }

        return true
    }

    // Finds the value that already holds what `inst` computes, or returns `NoValue`.
    mtd find(function: *IrFunction, cut: *const EntryCut, inst: *const IrInst)->u32
    {
        for at in .chain
        {
            let other = ref function.code[at]
            if other.op == inst.op and
               writesValue(other) and
               cut.writes[other.dst] == 1 and
               .isSame(function, cut, inst, other)
            {
                return other.dst
            }
        }

        return NoValue
    }

    // Tells whether two instructions with the same operation have the same operands, with what is known of those of `inst`.
    mtd isSame(function: *IrFunction, cut: *const EntryCut, inst, other: *const IrInst)->bool
    {
        let traits = traitsOf(inst.op)
        if inst.type != other.type or
           inst.detail != other.detail or
           traits & (.ReadsImm | .ReadsList | .Effect) or
           inst.imm != other.imm
        {
            return false
        }

        if not (traits & .ReadsA)
        {
            return inst.a == other.a and inst.b == other.b
        }

        let a = .known[inst.a]
        if not (traits & .ReadsB)
        {
            return .isEqual(function, cut, a, other.a)
        }

        let b = .known[inst.b]
        return .isEqual(function, cut, a, other.a) and
               .isEqual(function, cut, b, other.b) or
               traits & .Commutes and
               .isEqual(function, cut, a, other.b) and
               .isEqual(function, cut, b, other.a)
    }

    // Tells whether two values are the same one, or the same constant.
    mtd isEqual(function: *IrFunction, cut: *const EntryCut, a, b: u32)->bool
    {
        if a == NoValue or b == NoValue or cut.writes[a] > 1 or cut.writes[b] > 1
        {
            return false
        }

        if a == b
        {
            return true
        }

        if .at[a] == NoValue or .at[b] == NoValue
        {
            return false
        }

        let left  = ref function.code[.at[a]]
        let right = ref function.code[.at[b]]
        return left.op == .Const and
               right.op == .Const and
               left.type == right.type and
               left.imm == right.imm
    }

    // Returns what the branches before the call say of the test `value` of the short way.
    mtd answerOf(function: *IrFunction, cut: *const EntryCut, value: u32)->struct {isKnown, isTrue: bool}
    {
        if cut.writes[value] != 1
        {
            return {false, false}
        }

        let test = ref function.code[.at[value]]
        for fact in .facts
        {
            if .isEqual(function, cut, .known[value], fact.value)
            {
                return {true, fact.isTrue}
            }

            if .at[fact.value] == NoValue or not (traitsOf(test.op) & .Compares)
            {
                continue
            }

            // `a != b` is the opposite of `a == b`.
            let other = ref function.code[.at[fact.value]]
            if other.op == test.op and .isSame(function, cut, test, other)
            {
                return {true, fact.isTrue}
            }

            if (test.op == .Eq and other.op == .Ne or test.op == .Ne and other.op == .Eq) and .isSame(function, cut, test, other)
            {
                return {true, not fact.isTrue}
            }
        }

        return {false, false}
    }
}
