#global internal

using Core

// Tests before a loop what the tests in it need to pass at each turn, and then runs a copy of the loop without them.
//
// `for i in n { total += cells[i] }` needs `n <= cells.count`. When it holds, no index is out of range, and the loop can be
// computed with vectors. When it does not, the loop runs as it is written: its first turns do what they did, and the
// program stops at the same place.
//
// Only small, innermost loops without calls are copied. A single remaining test can stay inside the
// copy when at least three other tests move out. The original loop still handles every failed precondition.
struct LoopGuardMover
{
    private
    {
        prover:  GuardProver
        found:   Array!{SafeLoop}
        needs:   Array!{Need}
        removed: Array!{bool}
        code:    Array!{IrInst}
        renamed: Array!{u32}     // Copy of each block of a loop, or itself
    }
}

// Describes a loop to copy.
private struct SafeLoop
{
    loop:      u32
    entry:     u32     // The only block that goes to it
    firstNeed: u32     // Its needs in `needs`, up to those of the next one
}

private const MaxSize   = 96_u32       // Instructions of a loop
private const MaxNeeds  = 6_u64        // Tests before a loop
private const MaxGrowth = 1024_u32     // Instructions added to a function

impl LoopGuardMover
{
    // Copies loops of `function`, and tells whether there were some. `graph` must know the loops.
    //
    // The copies write the same values as the loops did. [[Compiler.WebRenamer]] separates them.
    mtd run(function: *IrFunction, graph: *FlowGraph)->bool
    {
        if graph.loops.count == 0 or
           not GuardProver.hasStop(function) or
           graph.predecessorsOf(0).count != 0
        {
            return false
        }

        reset(ref .removed, function.blocks.count, false)
        .found.clear()
        .needs.clear()
        var isRead: bool
        var growth: u32
        for loop in cast(u32, graph.loops.count)
        {
            let size  = sizeOfLoop(function, graph, loop)
            let entry = entryOf(graph, loop)
            if size == 0 or size > MaxSize or growth + size > MaxGrowth or entry == NoValue
            {
                continue
            }

            if not isRead
            {
                .prover.start(function, graph)
                isRead = true
            }

            if .canBeSafe(function, graph, loop)
            {
                growth += size
                .found.add(SafeLoop{loop, entry, cast(u32, .needs.count)})
                .needs.add(.prover.needs.toSlice())
            }
        }

        for ref it, i in .found
        {
            let last = i + 1 < .found.count ? .found[i + 1].firstNeed : cast(u32, .needs.count)
            .copyLoop(function, graph, it, .needs.toSlice()[it.firstNeed until last])
        }

        return .found.count != 0
    }
}

// Returns the number of instructions of an innermost loop with a test, or zero for a loop that is not copied.
private func sizeOfLoop(function: *IrFunction, graph: *FlowGraph, loop: u32)->u32
{
    for ref it in graph.loops where it.parent == loop
    {
        return 0
    }

    var size:    u32
    var hasStop: bool
    for block in graph.order where graph.loopOf[block] == loop
    {
        let place = function.blocks[block]
        size += place.count
        if size > MaxSize
        {
            return 0
        }

        for at in place.first until place.first + place.count where traitsOf(function.code[at].op) & .ReadsList
        {
            return 0
        }

        let last = function.terminatorOf(block)
        hasStop = hasStop or last.op == .Branch and isStop(function, last.a) != isStop(function, last.b)
    }

    return hasStop ? size : 0
}

// Returns the only block outside of `loop` that goes to it, or [[Compiler.NoValue]].
private func entryOf(graph: *FlowGraph, loop: u32)->u32
{
    var entry = NoValue
    for source in graph.predecessorsOf(graph.loops[loop].header) where graph.loopOf[source] != loop
    {
        if entry != NoValue
        {
            return NoValue
        }

        entry = source
    }

    return entry
}

private impl LoopGuardMover
{
    // Records the tests that can go once the listed conditions hold before the loop.
    mtd canBeSafe(function: *IrFunction, graph: *FlowGraph, loop: u32)->bool
    {
        .prover.needs.clear()
        var moved, kept: u32
        for block in graph.order where graph.loopOf[block] == loop
        {
            let last = function.terminatorOf(block)
            if last.op != .Branch or isStop(function, last.a) == isStop(function, last.b)
            {
                continue
            }

            if .prover.passesInLoop(function, block, loop)
            {
                .removed[block] = true
                moved += 1
            }
            else
            {
                kept += 1
            }

            if .prover.needs.count > MaxNeeds or kept > 1
            {
                return false
            }
        }

        return kept == 0 or moved >= 3 and not .prover.needs.isEmpty()
    }

    // Adds the copy of a loop, and the block that chooses between both.
    mtd copyLoop(function: *IrFunction, graph: *FlowGraph, it: SafeLoop, needs: [..] const Need)
    {
        let header = graph.loops[it.loop].header
        let enter  = function.addBlock()
        reset(ref .renamed, function.blocks.count, NoValue)
        var next = enter + 1
        for block in graph.order where graph.loopOf[block] == it.loop
        {
            .renamed[block] = next
            next += 1
        }

        // The tests take the place of the jump that enters the loop.
        let source   = function.terminatorOf(it.entry)
        let position = source.position
        if source.a == header
        {
            source.a = enter
        }

        if source.op == .Branch and source.b == header
        {
            source.b = enter
        }

        .code.clear()
        let holds = .writeNeeds(function, needs, position)
        .code.add(IrInst{op: .Branch, dst: holds, a: .renamed[header], b: header, position: position})
        .endBlock(function, enter)
        for block in graph.order where graph.loopOf[block] == it.loop
        {
            let place = function.blocks[block]
            .code.clear()
            for at in place.first until place.first + place.count
            {
                .code.add(function.code[at])
            }

            let last = .code.backPtr()
            if .removed[block]
            {
                let kept = isStop(function, last.a) ? last.b : last.a
                deref last = {op: .Jump, dst: NoValue, a: kept, b: NoValue, position: last.position}
            }

            last.a = .copyOf(last.a)
            if last.op == .Branch
            {
                last.b = .copyOf(last.b)
            }

            .endBlock(function, function.addBlock())
        }
    }

    #[Swag.Inline]
    mtd copyOf(block: u32)->u32 => .renamed[block] == NoValue ? block : .renamed[block]

    // Gives the instructions of `code` to a block at the end of the function.
    mtd endBlock(function: *IrFunction, block: u32)
    {
        function.blocks[block] = IrBlock{cast(u32, function.code.count), cast(u32, .code.count)}
        function.code.add(.code.toSlice())
    }
}

// Needs.
private impl LoopGuardMover
{
    // Writes a value that is true when all of `needs` hold.
    mtd writeNeeds(function: *IrFunction, needs: [..] const Need, position: u32)->u32
    {
        var all = NoValue
        for ref need in needs
        {
            let holds = need.op == .Const ? .writeOrder(function, need.question, position) : .writeComparison(function, need, position)
            all = all == NoValue ? holds : .emit(function, .And, .I8, all, holds, position)
        }

        return all == NoValue ? .constant(function, .I8, 1, position) : all
    }

    mtd emit(function: *IrFunction, op: IrOp, type: IrType, a, b: u32, position: u32)->u32
    {
        let result = function.addValue(traitsOf(op) & .Compares ? .I8 : type)
        .code.add(IrInst{op: op, type: type, dst: result, a: a, b: b, position: position})
        return result
    }

    mtd constant(function: *IrFunction, type: IrType, bits: u64, position: u32)->u32
    {
        let result = function.addValue(type)
        .code.add(IrInst{op: .Const, type: type, dst: result, a: NoValue, b: NoValue, position: position, imm: bits & maskOf(type)})
        return result
    }

    // Returns the value that holds a name before the loop. A constant can be written in the loop itself.
    mtd read(function: *IrFunction, name: u32, position: u32)->u32
    {
        let bits = .prover.constantOf(name)
        return bits.isKnown ? .constant(function, .prover.typeOf(name), bits.bits, position) : .prover.valueOf(name)
    }

    mtd writeComparison(function: *IrFunction, need: *const Need, position: u32)->u32
    {
        let type  = .prover.typeOf(need.question.value)
        let first = .read(function, need.question.value, position)
        let holds = .emit(function, need.op, type, first, .read(function, need.question.base, position), position)
        return need.holds ? holds : .emit(function, .Eq, .I8, holds, .constant(function, .I8, 0, position), position)
    }

    // Writes `value <= base + offset`, or `value >= base + offset`, on the numbers themselves: nothing wraps.
    //
    // The result can be false when the question is true, for operands with different signs.
    mtd writeOrder(function: *IrFunction, question: *const Question, position: u32)->u32
    {
        let type  = .prover.typeOf(question.value)
        var value = .read(function, question.value, position)
        if question.base == NoValue
        {
            return .atMost(function, type, question.isSigned, question.isLeast, value, .constant(function, type, question.offset.low, position), position)
        }

        // Numbers of 32 bits or less are signed ones of 64 bits.
        let other      = .prover.typeOf(question.base)
        var base       = .read(function, question.base, position)
        let isWide     = type == .I64
        let isBaseWide = other == .I64
        var isSigned   = isWide and question.isSigned or isBaseWide and question.isBaseSigned or not isWide and not isBaseWide
        var guard      = NoValue
        if isSigned and (isWide and not question.isSigned or isBaseWide and not question.isBaseSigned)
        {
            // One is signed and the other is not: they are compared when the signed one is not negative.
            isSigned = false
            guard    = isWide and question.isSigned ? value : base
        }
        else if not isSigned and (not isWide and question.isSigned or not isBaseWide and question.isBaseSigned)
        {
            guard = NoValue - 1
        }

        if not isWide
        {
            value = .emit(function, question.isSigned ? .ExtendS : .ExtendU, .I64, value, NoValue, position)
            guard = guard == NoValue - 1 and question.isSigned ? value : guard
        }

        if not isBaseWide
        {
            base  = .emit(function, question.isBaseSigned ? .ExtendS : .ExtendU, .I64, base, NoValue, position)
            guard = guard == NoValue - 1 ? base : guard
        }

        var result = .writeWideOrder(function, value, base, question, isSigned, not isWide and not isBaseWide, position)
        if guard != NoValue
        {
            let zero = .constant(function, .I64, 0, position)
            result = .emit(function, .And, .I8, result, .emit(function, .LeS, .I64, zero, guard, position), position)
        }

        return result
    }

    // Does it for numbers of 64 bits. The sum of the base and the offset cannot wrap when `isShort` is set.
    mtd writeWideOrder(function: *IrFunction, value, base: u32, question: *const Question, isSigned, isShort: bool, position: u32)->u32
    {
        let isLeast = question.isLeast
        if question.offset.isZero()
        {
            return .atMost(function, .I64, isSigned, isLeast, value, base, position)
        }

        let isDown = question.offset.isNegative()
        let sum    = .emit(function, .Add, .I64, base, .constant(function, .I64, question.offset.low, position), position)
        let holds  = .atMost(function, .I64, isSigned, isLeast, value, sum, position)
        if isShort
        {
            return holds
        }

        // A sum that wraps is on the other side of the base. Its number is then out of reach of the value, or past all of them.
        let less = isDown ? sum : base
        let more = isDown ? base : sum
        return isDown == isLeast
               ? .emit(function, .Or, .I8, holds, .emit(function, isSigned ? .LtS : .LtU, .I64, more, less, position), position)
               : .emit(function, .And, .I8, holds, .emit(function, isSigned ? .LeS : .LeU, .I64, less, more, position), position)
    }

    // Writes `value <= limit`, or `value >= limit`.
    mtd atMost(function: *IrFunction, type: IrType, isSigned, isLeast: bool, value, limit, position: u32)->u32
    {
        return .emit(function, isSigned ? .LeS : .LeU, type, isLeast ? limit : value, isLeast ? value : limit, position)
    }
}
