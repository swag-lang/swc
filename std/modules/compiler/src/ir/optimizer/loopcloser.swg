#global internal

using Core

// Moves the test of an inclusive loop after the step of its counter.
//
// The counter of `for i in first to last` must not go past `last`, which can be the greatest number, so the
// test comes before the step:
//
// ```text
// loop: ...                              limit = max(i, last) + 1
//       if last <= i { goto end }   =>   loop: ...
//       i = i + 1                              i = i + 1
//       goto loop                              if i != limit { goto loop }
// ```
//
// The counter is at most `last` at the test, unless it started after it, and then the loop ends at its first
// turn. So `i < last` is `i != max(first, last)`, and adding one to both sides changes nothing, even when
// they start again from zero. A loop of one block is what the other passes and the vectors need.
struct LoopCloser
{
    private
    {
        definitions: Definitions
        closings:    Array!{Closing}
        closingOf:   Array!{u32}     // For each counter, the item of `closings`, or `NoValue`
        additions:   Array!{Addition}
        code:        Array!{IrInst}
    }
}

// Holds a loop that can change.
private struct Closing
{
    loop:     u32
    counter:  u32
    last:     u32
    entry:    u32     // Block that leads to the loop
    test:     u32     // Block that ends with the test
    latch:    u32     // Block of the step
    step:     u32     // Instruction that writes the counter
    sum:      u32     // Value of the block of the step that holds the next number, or `NoValue`
    isSigned: bool
    isValid:  bool
}

// Holds an instruction to add before the one at `at`.
private struct Addition
{
    at:    u32
    order: u32
    inst:  IrInst
}

impl LoopCloser
{
    // Changes the loops of `function`, and tells whether there was one. `graph` must know the loops. The
    // block of the step stays, with only its jump.
    mtd run(function: *IrFunction, graph: *const FlowGraph)->bool
        where .code keeps function
        where function.code keeps me
        where ends .additions
        where ends .closingOf
        where ends .closings
        where ends .code
        where ends function.values
    {
        .closings.clear()
        for i in graph.loops.count
        {
            // Look at the shape first: few loops have it.
            let step = .stepOf(function, graph, cast(u32, i))
            if step != NoValue
            {
                if .closings.isEmpty()
                {
                    .definitions.build(function, graph)
                }

                .addClosing(function, graph, cast(u32, i), step)
            }
        }

        if .closings.isEmpty()
        {
            return false
        }

        .checkCounters(function, graph)
        return .rebuild(function)
    }
}

private impl LoopCloser
{
    // Returns the instruction that gives the counter of `loop` its next number, `i = i + 1` or `i = t`, when
    // the only block that goes back to the start does nothing else. Otherwise returns `NoValue`.
    mtd stepOf(function: *IrFunction, graph: *const FlowGraph, loop: u32)->u32
    {
        const MaxSize = 4_u32

        var latch = NoValue
        for block in graph.predecessorsOf(graph.loops[loop].header) where graph.loopOf[block] == loop
        {
            if latch != NoValue
            {
                return NoValue
            }

            latch = block
        }

        if latch == NoValue or
           function.terminatorOf(latch).op != .Jump or
           function.blocks[latch].count > MaxSize
        {
            return NoValue
        }

        let block = function.blocks[latch]
        var step  = NoValue
        for at in block.first until block.first + block.count - 1
        {
            // `t = i + 1` can come before the copy.
            let inst = ref function.code[at]
            if inst.op == .Nop or
               inst.op == .Const or
               (inst.op == .Add and inst.a != inst.dst and step == NoValue)
            {
                continue
            }

            if step != NoValue or not (inst.op == .Copy or inst.op == .Add)
            {
                return NoValue
            }

            step = at
        }

        return step
    }

    // Returns the value that `step` adds one to, when it is the one it writes, or `NoValue`.
    mtd counterOf(function: *IrFunction, step: u32)->u32
    {
        let inst = ref function.code[step]
        var add  = inst
        if inst.op == .Copy
        {
            let at = .definitions.at[inst.a]
            if at == NoValue or .definitions.isVariable[inst.a] or function.code[at].op != .Add
            {
                return NoValue
            }

            add = ref function.code[at]
        }

        let isFirst = add.a == inst.dst
        let one     = isFirst ? add.b : add.a
        let number  = .definitions.at[one]
        let isOne   = .definitions.writes[one] == 1 and
                      number != NoValue and
                      function.code[number].op == .Const and
                      (function.code[number].imm & maskOf(add.type)) == 1
        return isOne and (isFirst or add.b == inst.dst) and isInteger(add.type) ? inst.dst : NoValue
    }

    // Adds `loop` to `closings` if its test compares the counter, before `step`, to a limit that stays.
    mtd addClosing(function: *IrFunction, graph: *const FlowGraph, loop, step: u32)
    {
        let variable = .counterOf(function, step)
        if variable == NoValue
        {
            return
        }

        // One block leads to the step, and one to the loop.
        let header = graph.loops[loop].header
        var latch  = NoValue
        var entry  = NoValue
        for block in graph.predecessorsOf(header)
        {
            if graph.loopOf[block] == loop
            {
                latch = block
            }
            else if entry != NoValue
            {
                return
            }
            else
            {
                entry = block
            }
        }

        let before = graph.predecessorsOf(latch)
        if entry == NoValue or
           latch == header or
           before.count != 1 or
           not startsAgain(function, graph, entry, variable)
        {
            return
        }

        let test   = before[0]
        let branch = ref function.code[function.blocks[test].first + function.blocks[test].count - 1]
        if branch.op != .Branch or branch.a == branch.b
        {
            return
        }

        let isStaying = branch.a == latch
        let exit      = isStaying ? branch.b : branch.a
        let at        = .definitions.at[branch.dst]
        if graph.loopOf[test] != loop or
           isInside(graph, graph.loopOf[exit], loop) or
           .definitions.writes[branch.dst] != 1 or
           at == NoValue or
           .definitions.block[branch.dst] != test
        {
            return
        }

        // Read the condition as `counter < last` when the loop goes on.
        let compare  = ref function.code[at]
        let isLess   = compare.op == .LtS or compare.op == .LtU
        let isLessEq = compare.op == .LeS or compare.op == .LeU
        let counter  = isStaying ? compare.a : compare.b
        let last     = isStaying ? compare.b : compare.a
        if not (isStaying ? isLess : isLessEq) or
           counter != variable or
           last == counter or
           .definitions.isVariable[last]
        {
            return
        }

        let from = .definitions.at[last]
        if from != NoValue and
           isInside(graph, graph.loopOf[.definitions.block[last]], loop) and
           function.code[from].op != .Const
        {
            return
        }

        // The limit is computed at the end of `entry`.
        let isConstant = from != NoValue and function.code[from].op == .Const
        if from != NoValue and not isConstant and not graph.dominates(.definitions.block[last], entry)
        {
            return
        }

        // A sum computed before the test stays there, for what else reads it.
        let next      = function.code[step].op == .Copy ? function.code[step].a : NoValue
        let isInLatch = next != NoValue and .definitions.block[next] == latch
        .closings.add(Closing{loop, counter, last, entry, test, latch, step, isInLatch ? next : NoValue, compare.op == .LtS or compare.op == .LeS, true})
    }

    // Tells whether `counter` gets a number each time that `entry` leads to the loop. The loop would otherwise
    // go on from the number it left, which is not the same once the test comes after the step.
    func startsAgain(function: *IrFunction, graph: *const FlowGraph, entry, counter: u32)->bool
    {
        const MaxBlocks = 8

        var at = entry
        for _ in MaxBlocks
        {
            let block = function.blocks[at]
            for i in block.first until block.first + block.count
            {
                let inst = ref function.code[i]
                if writesValue(inst) and inst.dst == counter
                {
                    return true
                }
            }

            let before = graph.predecessorsOf(at)
            if at == 0 or before.count != 1
            {
                // The function starts once.
                return at == 0 and before.count == 0
            }

            at = before[0]
        }

        return false
    }

    // Leaves the counters that something else changes in the loop, or that are read after it.
    mtd checkCounters(function: *IrFunction, graph: *const FlowGraph)
    {
        reset(ref .closingOf, function.values.count, NoValue)
        for ref closing, i in .closings
        {
            // Two loops can share a variable.
            if .closingOf[closing.counter] != NoValue
            {
                closing.isValid = false
                .closings[.closingOf[closing.counter]].isValid = false
            }

            .closingOf[closing.counter] = cast(u32, i)
            if closing.sum != NoValue
            {
                .closingOf[closing.sum] = cast(u32, i)
            }
        }

        for ref block, i in function.blocks
        {
            for at in block.first until block.first + block.count
            {
                let inst = ref function.code[at]
                visitReads(function, inst)
                {
                    let index = .closingOf[deref operand]
                    if index != NoValue
                    {
                        let closing = ref .closings[index]
                        let isRight = deref operand == closing.sum ? at == closing.step : isInside(graph, graph.loopOf[i], closing.loop)
                        closing.isValid = closing.isValid and isRight
                    }
                }

                if writesValue(inst) and .closingOf[inst.dst] != NoValue
                {
                    let closing = ref .closings[.closingOf[inst.dst]]
                    if inst.dst == closing.counter and
                       at != closing.step and
                       isInside(graph, graph.loopOf[i], closing.loop)
                    {
                        closing.isValid = false
                    }
                }
            }
        }
    }

    mtd rebuild(function: *IrFunction)->bool
    {
        .additions.clear()
        for closing in .closings where closing.isValid
        {
            let step     = function.code[closing.step]
            let type     = function.values[closing.counter]
            let position = step.position
            let entry    = function.blocks[closing.entry]
            let test     = function.blocks[closing.test]
            let start    = entry.first + entry.count - 1
            let end      = test.first + test.count - 1

            // The numbers can be defined in the loop only.
            var last = closing.last
            let from = .definitions.at[last]
            if from != NoValue and function.code[from].op == .Const
            {
                last = .add(function, start, IrInst{op: .Const, type: type, position: position, imm: function.code[from].imm})
            }

            let one     = .add(function, start, IrInst{op: .Const, type: type, position: position, imm: 1})
            let isAfter = .add(function, start, IrInst{op: closing.isSigned ? .LtS : .LtU, type: type, a: last, b: closing.counter, position: position})
            let most    = .add(function, start, IrInst{op: .Select, type: type, a: closing.counter, b: last, position: position, imm: isAfter})
            let limit   = .add(function, start, IrInst{op: .Add, type: type, a: most, b: one, position: position})
            .insert(end, IrInst{op: .Add, type: type, dst: closing.counter, a: closing.counter, b: one, position: position})
            let isOther = .add(function, end, IrInst{op: .Ne, type: type, a: closing.counter, b: limit, position: position})

            let branch = ref function.code[end]
            let exit   = branch.a == closing.latch ? branch.b : branch.a
            branch.dst = isOther
            branch.a   = closing.latch
            branch.b   = exit
            function.code[closing.step] = IrInst{op: .Nop, dst: NoValue}
            if closing.sum != NoValue
            {
                function.code[.definitions.at[closing.sum]] = IrInst{op: .Nop, dst: NoValue}
            }
        }

        if .additions.isEmpty()
        {
            return false
        }

        .additions.sort(func(left, right)->s32 => left.at < right.at ? -1 : left.at > right.at ? 1 : left.order < right.order ? -1 : 1)
        .code.clear()
        var next = 0_u64
        for ref block in function.blocks
        {
            let first = cast(u32, .code.count)
            for at in block.first until block.first + block.count
            {
                while next < .additions.count and .additions[next].at == at
                {
                    .code.add(.additions[next].inst)
                    next += 1
                }

                .code.add(function.code[at])
            }

            deref block = IrBlock{first, cast(u32, .code.count) - first}
        }

        swap(ref function.code, ref .code)
        return true
    }

    // Adds `inst` before instruction `at`, and returns the value it writes.
    mtd add(function: *IrFunction, at: u32, inst: IrInst)->u32
    {
        var copy = inst
        copy.dst = function.addValue(traitsOf(inst.op) & .Compares ? .I8 : inst.type)
        .insert(at, copy)
        return copy.dst
    }

    mtd insert(at: u32, inst: IrInst) { .additions.add(Addition{at, cast(u32, .additions.count), inst}) }
}
