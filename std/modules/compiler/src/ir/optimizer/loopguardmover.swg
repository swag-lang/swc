#global internal

using Core

// Tests before a loop what the tests in it need to pass at each turn, and then runs a copy of the loop without them.
//
// `for i in n { total += cells[i] }` needs `n <= cells.count`. When it holds, no index is out of range, and the loop can be
// computed with vectors. When it does not, the loop runs as it is written: its first turns do what they did, and the
// program stops at the same place.
//
// A test on a number that grows with the turns, as `4 * i + 3 < cells.count`, only has to pass in the first and the last one.
//
// The checks of the writes, which ask the runtime whether a call holds what they change, go with them. The bytes that all the
// turns can write are one range, or a few of them: when no call holds any of it before the loop, none does during it, since the
// loop has no operation after which a call can hold something else.
//
// Only small, innermost loops without other calls are copied. A single remaining test can stay inside the
// copy when at least three other tests move out. The original loop still handles every failed precondition.
struct LoopGuardMover
{
    private
    {
        prover:  GuardProver
        found:   Array!{SafeLoop}
        needs:   Array!{Need}
        ranges:  Array!{LoopRange}
        near:    Array!{LoopRange}     // Those of the loop being looked at, the ones near each other in one
        parts:   Array!{LoopRange}     // Those of one test
        removed: Array!{bool}
        code:    Array!{IrInst}
        renamed: Array!{u32}     // Copy of each block of a loop, or itself
    }
}

// Describes a loop to copy.
private struct SafeLoop
{
    loop:       u32
    entry:      u32     // The only block that goes to it
    firstNeed:  u32     // Its needs in `needs`, up to those of the next one
    firstRange: u32     // The same in `ranges`
}

private const MaxSize   = 96_u32          // Instructions of a loop
private const MaxNeeds  = 6_u64           // Tests before a loop
private const MaxRanges = 6_u64           // Ranges that a loop writes, and numbers that it tests
private const FewTurns  = 3_u64           // Turns that cost less than the tests before the loop
private const MaxTurns  = 1_u64 << 40     // Turns of a loop, for its ranges to be computed without wrapping
private const MaxGrowth = 1024_u32        // Instructions added to a function

impl LoopGuardMover
{
    // Copies loops of `function`, and tells whether there were some. `graph` must know the loops.
    //
    // The copies write the same values as the loops did. [[Compiler.WebRenamer]] separates them.
    mtd run(function: *IrFunction, graph: *FlowGraph)->bool
    {
        if graph.loops.count == 0 or
           not GuardProver.hasStop(function) and
           not hasGuard(function) or
           graph.predecessorsOf(0).count != 0
        {
            return false
        }

        reset(ref .removed, function.blocks.count, false)
        .found.clear()
        .needs.clear()
        .ranges.clear()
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
                .found.add(SafeLoop{loop, entry, cast(u32, .needs.count), cast(u32, .ranges.count)})
                .needs.add(.prover.needs.toSlice())
                .ranges.add(.near.toSlice())
            }
        }

        for ref it, i in .found
        {
            let last = i + 1 < .found.count ? .found[i + 1].firstNeed : cast(u32, .needs.count)
            let end  = i + 1 < .found.count ? .found[i + 1].firstRange : cast(u32, .ranges.count)
            .copyLoop(function, graph, it, .needs.toSlice()[it.firstNeed until last], .ranges.toSlice()[it.firstRange until end])
        }

        return .found.count != 0
    }
}

private func hasGuard(function: *const IrFunction)->bool
{
    for ref inst in function.code where inst.op == .Call and inst.detail == GuardCall
    {
        return true
    }

    return false
}

// Returns the number of instructions of an innermost loop with a test, or zero for a loop that is not copied.
private func sizeOfLoop(function: *IrFunction, graph: *FlowGraph, loop: u32)->u32
{
    for ref it in graph.loops where it.parent == loop
    {
        return 0
    }

    var size: u32
    var hasStop, isGuarded, canWait: bool
    for block in graph.order where graph.loopOf[block] == loop
    {
        let place = function.blocks[block]
        size += place.count
        if size > MaxSize
        {
            return 0
        }

        for at in place.first until place.first + place.count
        {
            let inst = ref function.code[at]
            canWait = canWait or isAtomic(inst.op)
            if traitsOf(inst.op) & .ReadsList
            {
                if inst.op != .Call or inst.detail != GuardCall
                {
                    return 0
                }

                isGuarded = true
            }
        }

        let last = function.terminatorOf(block)
        hasStop = hasStop or last.op == .Branch and isStop(function, last.a) != isStop(function, last.b)
    }

    // Another thread can hold a value once it has seen what an atomic operation writes.
    return isGuarded ? (canWait ? 0_u32 : size) : hasStop ? size : 0_u32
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
        .near.clear()
        var moved, kept: u32
        for block in graph.order where graph.loopOf[block] == loop
        {
            let place = function.blocks[block]
            for at in place.first until place.first + place.count where function.code[at].op == .Call
            {
                var write: LoopRange
                if not .prover.findLoopWrite(function, ref function.code[at], block, loop, ref write)
                {
                    return false
                }

                moved += 1
                .addRange(ref write)
                if .near.count > MaxRanges
                {
                    return false
                }
            }

            let last = function.terminatorOf(block)
            if last.op != .Branch or isStop(function, last.a) == isStop(function, last.b)
            {
                continue
            }

            .parts.clear()
            if .prover.passesInLoop(function, block, loop)
            {
                .removed[block] = true
                moved += 1
            }
            else if .prover.findTestRanges(function, block, loop, ref .parts)
            {
                for ref part in .parts
                {
                    .addRange(part)
                }

                .removed[block] = true
                moved += 1
            }
            else
            {
                kept += 1
            }

            if .prover.needs.count > MaxNeeds or .near.count > MaxRanges or kept > 1
            {
                return false
            }
        }

        return kept == 0 or moved >= 3 and not (.prover.needs.isEmpty() and .near.isEmpty())
    }

    // Adds a range to another one near it, such as the write of another field of the same element.
    mtd addRange(range: *const LoopRange)
    {
        const MaxGap = 64_u64

        for ref it in .near where isParallel(it, range)
        {
            let isAfter = range.offset - #wrap it.offset <= MaxGap
            if not isAfter and it.offset - #wrap range.offset > MaxGap
            {
                continue
            }

            let gap  = isAfter ? range.offset - #wrap it.offset : it.offset - #wrap range.offset
            let size = isAfter ? Math.max(it.size, gap + range.size) : Math.max(range.size, gap + it.size)
            it.offset = isAfter ? it.offset : range.offset
            it.size   = size
            return
        }

        .near.add(deref range)
    }

    // Adds the copy of a loop, and the block that chooses between both.
    mtd copyLoop(function: *IrFunction, graph: *FlowGraph, it: SafeLoop, needs: [..] const Need, ranges: [..] const LoopRange)
    {
        let header = graph.loops[it.loop].header
        let enter  = function.addBlock()
        var counter: maybe *const LoopCounter
        var writes:  bool
        for ref range in ranges
        {
            writes  = writes or range.guard != NoValue
            counter = not counter and range.counter.name != NoValue ? ref range.counter : counter
        }

        // A block for the number of turns, one for the tests and one for the questions to the runtime.
        let test = counter ? function.addBlock() : enter
        let ask  = writes ? function.addBlock() : NoValue
        reset(ref .renamed, function.blocks.count, NoValue)
        var next = cast(u32, function.blocks.count)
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
        if counter
        {
            // The other loop does less work than all the tests when it is short.
            let distance = .writeDistance(function, counter, position)
            let few      = .emit(function, .LtU, .I64, distance, .constant(function, .I64, FewTurns * counter.step, position), position)
            .code.add(IrInst{op: .Branch, dst: few, a: header, b: test, position: position})
            .endBlock(function, enter)
            .code.clear()
        }

        var holds = .writeNeeds(function, needs, position)
        for ref range in ranges
        {
            if range.counter.name != NoValue
            {
                holds = .emit(function, .And, .I8, holds, .writeReach(function, ref range.counter, position), position)
            }

            if range.guard == NoValue
            {
                holds = .emit(function, .And, .I8, holds, .writeTest(function, range, position), position)
            }
        }

        .code.add(IrInst{op: .Branch, dst: holds, a: ask != NoValue ? ask : .renamed[header], b: header, position: position})
        .endBlock(function, test)
        if ask != NoValue
        {
            .code.clear()
            var free = NoValue
            for ref range in ranges where range.guard != NoValue
            {
                let isFree = .writeQuery(function, range, position)
                free = free == NoValue ? isFree : .emit(function, .And, .I8, free, isFree, position)
            }

            .code.add(IrInst{op: .Branch, dst: free, a: .renamed[header], b: header, position: position})
            .endBlock(function, ask)
        }

        for block in graph.order where graph.loopOf[block] == it.loop
        {
            let place = function.blocks[block]
            .code.clear()
            for at in place.first until place.first + place.count
            {
                let inst = ref function.code[at]
                if inst.op != .Call
                {
                    .code.add(deref inst)
                    continue
                }

                // The other loop is not copied again.
                inst.detail = LoopGuardCall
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

    // Returns a number of a counter in 64 bits.
    mtd readWide(function: *IrFunction, counter: *const LoopCounter, name, position: u32)->u32
    {
        let value = .read(function, name, position)
        return .prover.typeOf(name) == .I64 ? value : .emit(function, counter.isSigned ? .ExtendS : .ExtendU, .I64, value, NoValue, position)
    }

    // Returns the largest distance of a counter from its first number.
    mtd writeDistance(function: *IrFunction, counter: *const LoopCounter, position: u32)->u32
    {
        let seed  = .readWide(function, counter, counter.seed, position)
        let limit = .readWide(function, counter, counter.limit, position)
        let last  = .emit(function, .Add, .I64, limit, .constant(function, .I64, cast #bit (u64, counter.reach), position), position)
        return .emit(function, .Sub, .I64, counter.isDown ? seed : last, counter.isDown ? last : seed, position)
    }

    // Writes a value that is true when a counter stays where [[Compiler.LoopCounter]] tells.
    mtd writeReach(function: *IrFunction, counter: *const LoopCounter, position: u32)->u32
    {
        let type    = .prover.typeOf(counter.seed)
        let seed    = .read(function, counter.seed, position)
        let limit   = .read(function, counter.limit, position)
        let compare = counter.isStrict ? (counter.isSigned ? IrOp.LtS : IrOp.LtU) : (counter.isSigned ? IrOp.LeS : IrOp.LeU)
        var holds   = .emit(function, compare, type, counter.isDown ? limit : seed, counter.isDown ? seed : limit, position)
        let extra   = counter.step - (counter.isStrict ? 1_u64 : 0_u64)
        if extra != 0
        {
            // The step after the last number does not wrap.
            let largest = counter.isSigned ? maskOf(type) >> 1 : maskOf(type)
            let least   = counter.isSigned ? largest + 1 : 0_u64
            let most    = .constant(function, type, counter.isDown ? least + extra : largest - extra, position)
            holds = .emit(function, .And, .I8, holds, .atMost(function, type, counter.isSigned, counter.isDown, limit, most, position), position)
        }

        let turns = .writeDistance(function, counter, position)
        return .emit(function, .And, .I8, holds, .emit(function, .LeU, .I64, turns, .constant(function, .I64, MaxTurns, position), position), position)
    }

    // Asks the runtime whether all that a write can change in the loop is free.
    mtd writeQuery(function: *IrFunction, range: *const LoopRange, position: u32)->u32
    {
        let ends  = .writeEnds(function, range, position)
        let first = cast(u32, function.arguments.count)
        let none  = .constant(function, .I64, 0, position)
        function.arguments.add(ends.least)
        function.arguments.add(ends.size)
        function.arguments.add(none)
        return function.compute(ref .code, IrInst{op: .Call, type: .I8, dst: NoValue, a: range.guard, b: first, position: position, detail: GuardQuery, imm: 3})
    }

    // Writes a value that is true when a number stays small in the loop, and under its limit. The turns are few enough for the
    // distance between its ends not to wrap.
    mtd writeTest(function: *IrFunction, range: *const LoopRange, position: u32)->u32
    {
        let ends  = .writeEnds(function, range, position)
        let holds = .emit(function, .LeU, .I64, ends.least, .constant(function, .I64, SmallNumber / 2, position), position)
        if range.limit == NoValue
        {
            return holds
        }

        let most = .emit(function, .Add, .I64, ends.least, ends.size, position)
        return .emit(function, .And, .I8, holds, .emit(function, .LeU, .I64, most, .read(function, range.limit, position), position), position)
    }

    // Writes the lowest number of a range, and the distance from it to the end of the range.
    mtd writeEnds(function: *IrFunction, range: *const LoopRange, position: u32)->struct {least, size: u32}
    {
        var least = .constant(function, .I64, range.offset, position)
        for i in range.baseCount
        {
            let base = ref range.bases[i]
            least = .emit(function, .Add, .I64, least, .scale(function, .read(function, base.name, position), base.factor, position), position)
        }

        let size    = .constant(function, .I64, range.size, position)
        let counter = ref range.counter
        if range.factor == 0
        {
            return {least, size}
        }

        // The first turn has the lowest number, or the last one.
        let isBack   = range.factor > cast(u64, Swag.S64.Max)
        let distance = .scale(function, .writeDistance(function, counter, position), isBack ? 0 - #wrap range.factor : range.factor, position)
        let seed     = .readWide(function, counter, counter.seed, position)
        least = .emit(function, .Add, .I64, least, .scale(function, seed, range.factor, position), position)
        least = isBack != counter.isDown ? .emit(function, .Sub, .I64, least, distance, position) : least
        return {least, .emit(function, .Add, .I64, size, distance, position)}
    }

    mtd scale(function: *IrFunction, value: u32, factor: u64, position: u32)->u32
    {
        return factor == 1 ? value : .emit(function, .Mul, .I64, value, .constant(function, .I64, factor, position), position)
    }

    mtd emit(function: *IrFunction, op: IrOp, type: IrType, a, b: u32, position: u32)->u32
    {
        return function.compute(ref .code, IrInst{op: op, type: type, dst: NoValue, a: a, b: b, position: position})
    }

    mtd constant(function: *IrFunction, type: IrType, bits: u64, position: u32)->u32
    {
        return function.constant(ref .code, type, bits & maskOf(type), position)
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

// Returns whether two numbers with the same purpose stay at the same distance during the loop.
private func isParallel(a, b: *const LoopRange)->bool
{
    if a.baseCount != b.baseCount or
       a.factor != b.factor or
       a.counter != b.counter or
       a.guard != b.guard or
       a.limit != b.limit
    {
        return false
    }

    for i in a.baseCount where a.bases[i] != b.bases[i]
    {
        return false
    }

    return true
}
