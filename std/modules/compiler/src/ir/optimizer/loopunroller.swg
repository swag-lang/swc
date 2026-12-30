#global internal

using Core

// Writes one after the other the turns of the loops that make few of them.
//
// A loop whose counter starts with a constant, grows by a constant and is compared with a constant makes a
// number of turns that running these three instructions gives. Its copies need neither the counter nor its
// tests, and the addresses they use become constants. The number of turns of a loop inside can depend on
// the counter of the loop around: both disappear when all these turns are few enough. A loop inside that makes many
// turns, or any number of them, stays in each copy: this is only worth it when it computes something else than an address
// from the counter, such as a shift, which then has a constant.
//
// The copies write the same values as the loop did. [[Compiler.WebRenamer]] separates them.
struct LoopUnroller
{
    isForDevice: bool     // Its turns are not the lanes of a vector, and their tests cost more: the invocations rarely answer alike

    private
    {
        definitions: maybe *Definitions
        counters:    Array!{Counter}     // One for each loop
        vanishes:    Array!{bool}        // The value is a constant in the copies
        sizes:       Array!{u32}         // Instructions each loop leaves in a copy, without the loops inside
        hasCalls:    Array!{bool}
        limits:      Array!{u32}      // Budget left by the branches inside each loop
        isSearch:    Array!{bool}     // One of them leaves it: most turns may never run
        firstInner:  Array!{u32}      // Loops directly inside each one, as linked lists
        nextInner:   Array!{u32}
        isOpen:      bool              // The loops inside stay
        known:       Array!{Known}     // Counters of the loops being run, the innermost one last
        turns:       Array!{u32}       // Copies to write of each loop, zero, or `NoValue` inside an unrolled one
        loopOf:      Array!{u32}       // Unrolled loop each block belongs to, or `NoValue`
        firstBlock:  Array!{u32}       // First new block of each unrolled loop
        length:      Array!{u32}       // Number of blocks of each one
        rank:        Array!{u32}       // Position of each block in its unrolled loop, or its new index
        code:        Array!{IrInst}
        blocks:      Array!{IrBlock}
    }
}

private const MaxTurns        = 16_u32
private const MaxSkippedTurns = 32_u32
private const MaxSize         = 384_u32      // Instructions that replace a loop
private const MaxCheckedSize  = 144_u32      // An overflow branch stays in every copy and can prevent inlining
private const MaxBranchedSize = 96_u32       // The same, when the loop has tests of its own
private const MaxNestSize     = 768_u32      // The same, for a loop that contains other ones
private const MaxOpenSize     = 160_u32      // The same, when these stay in the copies
private const MaxGrowth       = 4096_u32     // Instructions added to a function
private const MinVectorTurns  = 9_u32        // From here on, vectors can do better for a simple loop
private const MaxDeviceSize   = 512_u32      // Instead of the first three, for a device, whose own compiler repeats larger ones when it has the registers
private const MaxDeviceGrowth = 16384_u32
private const MaxSearchSize   = 256_u32     // The same, for a loop that a device can leave from inside a turn
private const TotalTurns      = 8_u32       // As many turns as lanes of 32 bits
private const TooLarge        = Swag.U32.Max
private const UnknownStep     = Swag.U64.Max

// Describes the instructions that count the turns of a loop.
private struct Counter
{
    value:      u32 = NoValue     // Counter, or `NoValue` when the turns cannot be counted
    start:      u32     // Instruction that gives its first value
    startBlock: u32
    sum:        u32      // The one that adds
    test:       u32      // The one that compares
    latch:      u32      // Block that ends each turn
    stays:      bool     // The loop goes on when the test holds
    isSwapped:  bool     // The test compares the limit with the counter
}

private struct Known
{
    value: u32
    loop:  u32
    bits:  u64
}

impl LoopUnroller
{
    // Unrolls loops, and tells whether there was one. `graph` must know the loops.
    //
    // A loop inside of an unrolled one stays in each copy. Its turns are constant there, for another run.
    mtd run(function: *IrFunction, graph: *FlowGraph)->bool
        where ends .known
        where ends .turns
    {
        if graph.loops.count == 0
        {
            return false
        }

        .prepare(function, graph)
        reset(ref .turns, graph.loops.count, 0)
        .known.clear()
        var growth: u32
        var found:  bool
        for i in graph.loops.count
        {
            // The loops around come first.
            let loop   = cast(u32, graph.loops.count - 1 - i)
            let parent = graph.loops[loop].parent
            if parent != NoValue and .turns[parent] != 0
            {
                .turns[loop] = NoValue
                continue
            }

            var turns: u32
            var size  = .measure(function, graph, loop, ref turns)
            var limit = .firstInner[loop] != NoValue ? .maxNestSize() : .isForDevice ? (.isSearch[loop] ? MaxSearchSize : MaxDeviceSize) : .limits[loop]
            if .hasCalls[loop]
            {
                // Skipping the call leaves a short path in every copy.
                limit = MaxSize
            }

            if size > limit and .firstInner[loop] != NoValue and not .isForDevice
            {
                let splitsBits = .testsBit(function, graph, loop)
                if splitsBits or .helpsInside(function, graph, loop)
                {
                    .isOpen = true
                    size    = .measure(function, graph, loop, ref turns)
                    limit   = splitsBits ? MaxNestSize : MaxOpenSize
                    .isOpen = false
                }
            }

            if size > limit or growth + size > (.isForDevice ? MaxDeviceGrowth : MaxGrowth) or not .isForDevice and .isForVectors(function, graph, loop, turns)
            {
                continue
            }

            .turns[loop] = turns
            growth       += size
            found        = true
        }

        if found
        {
            .rebuild(function, graph)
        }

        return found
    }
}

private func branchLimit(function: *IrFunction, block: u32)->u32
{
    if function.blocks[block].count != 1 or not isStop(function, block)
    {
        return MaxBranchedSize
    }

    let reason = function.terminatorOf(block).imm

    // A chain of checked lengths can share a single test of its inputs.
    if reason == cast(u8, IrTrap.Bounds) or reason == cast(u8, IrTrap.Domain)
    {
        return MaxSize
    }

    return reason == cast(u8, IrTrap.Overflow) ? MaxCheckedSize : MaxBranchedSize
}

// Turns.
private impl LoopUnroller
{
    mtd prepare(function: *IrFunction, graph: *FlowGraph)
    {
        let count = graph.loops.count
        .definitions = graph.describeValues(function)
        reset(ref .counters, count, Counter{})
        reset(ref .sizes, count, 0)
        reset(ref .limits, count, MaxSize)
        reset(ref .isSearch, count, false)
        reset(ref .hasCalls, count, false)
        reset(ref .firstInner, count, NoValue)
        reset(ref .nextInner, count, NoValue)
        for ref loop, i in graph.loops
        {
            if loop.parent != NoValue
            {
                .nextInner[i] = .firstInner[loop.parent]
                .firstInner[loop.parent] = cast(u32, i)
            }

            .counters[i] = .findCounter(function, graph, cast(u32, i))
        }

        reset(ref .vanishes, function.values.count, false)
        for counter in .counters where counter.value != NoValue
        {
            .vanishes[counter.value] = true
        }

        for i in graph.order
        {
            let block = function.blocks[i]
            let loop  = graph.loopOf[i]
            for at in block.first until block.first + block.count
            {
                let inst    = ref function.code[at]
                let remains = .remains(function, inst)
                if loop == NoValue or not remains
                {
                    continue
                }

                // A turn that makes a call costs more than its test. A turn that skips it can cost just the test.
                .sizes[loop] += 1
                if not .isForDevice and traitsOf(inst.op) & .ReadsList
                {
                    if .hasCalls[loop] or inst.op != .Call or not .skipsEmpty(function, graph, loop, i)
                    {
                        .counters[loop].value = NoValue
                    }

                    .hasCalls[loop] = true
                }

                if inst.op == .Branch and .counters[loop].latch != i
                {
                    // A trap has no second path through a turn. Repeated index checks can also disappear.
                    let limit = Math.max(branchLimit(function, inst.a), branchLimit(function, inst.b))
                    .limits[loop]   = Math.min(.limits[loop], limit)
                    .isSearch[loop] = .isSearch[loop] or
                                      not graph.isInLoop(inst.a, loop) or
                                      not graph.isInLoop(inst.b, loop)
                }
            }
        }
    }

    // A zero element skips the only call and goes straight to the counter test.
    mtd skipsEmpty(f: *IrFunction, graph: *FlowGraph, loop, block: u32)->bool
    {
        let header = graph.loops[loop].header
        let latch  = .counters[loop].latch
        let branch = f.terminatorOf(header)
        if .firstInner[loop] != NoValue or
           .counters[loop].value == NoValue or
           branch.op != .Branch or
           block == header or
           block == latch
        {
            return false
        }

        let test = .definitions!.instructionOf(f, branch.dst)
        if not test or
           not (test.op == .Ne or test.op == .Eq) or
           .definitions.numberOf(f, test.b, 1) != 0
        {
            return false
        }

        // The nonzero arm can still contain guards before and after the call.
        if (test.op == .Ne ? branch.b : branch.a) != latch
        {
            return false
        }

        let load = .definitions.instructionOf(f, test.a)
        return load != null and load.op == .Load and .definitions.block[test.a] == header
    }

    // Tells whether `value` is an address in bytes that never change, which [[Compiler.markConstants]] finds.
    mtd isInConstant(function: *IrFunction, value, depth: u32)->bool
    {
        const MaxDepth = 4_u32

        let inst = .definitions!.instructionOf(function, value)
        if not inst or depth > MaxDepth
        {
            return false
        }

        return inst.op == .GlobalAddress and inst.detail != 0 or inst.op == .Add and (.isInConstant(function, inst.a, depth + 1) or .isInConstant(function, inst.b, depth + 1))
    }

    // Returns whether `inst` is still there once the counters are constants, and records what it computes.
    mtd remains(function: *IrFunction, inst: *const IrInst)->bool
    {
        switch inst.op
        {
        case .Nop, .Jump:
            return false

        case .Branch:
            return not .vanishes[inst.dst]

        case .Const, .SlotAddress, .GlobalAddress:
            .vanishes[inst.dst] = not .definitions!.isVariable[inst.dst]
            return false

        case .Copy, .ExtendU, .ExtendS, .Truncate:
            .vanishes[inst.dst] = .vanishes[inst.dst] or .vanishes[inst.a] and not .definitions!.isVariable[inst.dst]
            return not .vanishes[inst.dst] and inst.op != .Copy

        case .Add, .Sub, .Mul, .And, .Or, .Xor, .Shl,
             .ShrU, .ShrS, .Eq, .Ne, .LtS, .LeS, .LtU, .LeU:
            let isKnown = .vanishes[inst.a] and .vanishes[inst.b]
            .vanishes[inst.dst] = .vanishes[inst.dst] or isKnown and not .definitions!.isVariable[inst.dst]

            // An access adds a constant to its address by itself.
            let isOffset = inst.op == .Add and inst.type == .I64 and (.vanishes[inst.a] or .vanishes[inst.b])
            return not .vanishes[inst.dst] and not isOffset

        case .Load:

            // The numbers of a table that never changes are known in the copies.
            .vanishes[inst.dst] = .vanishes[inst.dst] or
                                  .vanishes[inst.a] and
                                  not .definitions!.isVariable[inst.dst] and
                                  .isInConstant(function, inst.a, 0)
            return not .vanishes[inst.dst]

        default:
            return true
        }
    }

    // Finds what counts the turns of `loop`, which only one block must end.
    mtd findCounter(function: *IrFunction, graph: *const FlowGraph, loop: u32)->Counter
    {
        let header = graph.loops[loop].header
        var latch  = NoValue
        for block in graph.predecessorsOf(header) where graph.isInLoop(block, loop)
        {
            if latch != NoValue
            {
                return Counter{}
            }

            latch = block
        }

        // A loop can prepare the next turn after the test. Only the block that tests the counter may enter it.
        if function.terminatorOf(latch).op == .Jump
        {
            let from = graph.predecessorsOf(latch)
            if from.count != 1 or latch == header or graph.loopOf[latch] != loop
            {
                return Counter{}
            }

            latch = from[0]
        }

        let last = function.terminatorOf(latch)
        if last.op != .Branch or
           graph.loopOf[latch] != loop or
           graph.isInLoop(last.a, loop) == graph.isInLoop(last.b, loop)
        {
            return Counter{}
        }

        // The test can be in another block that each turn goes through once.
        let test = .definitions!.at[last.dst]
        if .definitions.isVariable[last.dst] or
           test == NoValue or
           graph.loopOf[.definitions.block[last.dst]] != loop or
           not (traitsOf(function.code[test].op) & .Compares)
        {
            return Counter{}
        }

        // The limit can be on either side, and also be a sum. Only one side is a counter.
        var result = .findSum(function, graph, loop, latch, test, false)
        if result.value == NoValue
        {
            result = .findSum(function, graph, loop, latch, test, true)
        }

        return result
    }

    // Finds the counter whose next value is one side of the comparison at `test`: its second one if `isSwapped`.
    mtd findSum(function: *IrFunction, graph: *const FlowGraph, loop, latch, test: u32, isSwapped: bool)->Counter
    {
        let last     = function.terminatorOf(latch)
        let compared = isSwapped ? function.code[test].b : function.code[test].a
        let range    = function.blocks[latch]
        for at in range.first until range.first + range.count
        {
            // Another name can hold the sum, before the counter gets it.
            let inst = ref function.code[at]
            var sum  = at
            if inst.op == .Copy and
               not .definitions!.isVariable[inst.a] and
               .definitions!.at[inst.a] != NoValue
            {
                sum = .definitions!.at[inst.a]
            }

            let add = ref function.code[sum]
            if not writesValue(inst) or
               add.op != .Add or
               add.a != inst.dst or
               not .definitions!.constantOf(function, add.b) or
               sum != at and
               graph.loopOf[.definitions!.block[inst.a]] != loop
            {
                continue
            }

            // The test reads the sum, or the counter once it has grown.
            let isSum = sum != at and inst.a == compared
            if isSum or inst.dst == compared and at < test and .definitions!.block[last.dst] == latch
            {
                var result = Counter{value: inst.dst, sum: sum, test: test, latch: latch, stays: graph.isInLoop(last.a, loop), isSwapped: isSwapped}
                return .findStart(function, graph, ref result, loop) ? result : Counter{}
            }
        }

        return Counter{}
    }

    // Finds the only other instruction that writes the counter. It must run each time the loop is reached.
    mtd findStart(function: *IrFunction, graph: *const FlowGraph, counter: *Counter, loop: u32)->bool
    {
        const MaxDistance = 8

        if .definitions!.writes[counter.value] != 2 or counter.value < function.paramCount
        {
            return false
        }

        var block = graph.loops[loop].header
        for _ in MaxDistance
        {
            if block == 0
            {
                return false
            }

            block = graph.dominator[block]
            let range = function.blocks[block]
            for at in range.first until range.first + range.count
            {
                let inst = ref function.code[at]
                if writesValue(inst) and inst.dst == counter.value
                {
                    // In a loop further out, it would not run again.
                    counter.start      = at
                    counter.startBlock = block
                    return graph.loopOf[block] == graph.loops[loop].parent
                }
            }
        }

        return false
    }

    // Runs the counters of `loop` and of the loops inside. Returns how many instructions all their turns have,
    // or `TooLarge`, and gives the number of turns of `loop`.
    mtd measure(function: *IrFunction, graph: *const FlowGraph, loop: u32, turns: *u32)->u32
    {
        let counter = .counters[loop]

        // An outer loop must not multiply the copies of a call.
        if counter.value == NoValue or .hasCalls[loop] and .known.count != 0
        {
            return TooLarge
        }

        // The limit is the same at each turn: it cannot depend on the counter.
        let sum    = function.code[counter.sum]
        let test   = function.code[counter.test]
        let growth = function.code[.definitions!.at[sum.b]].imm
        let start  = .evaluate(function, graph, counter.start, counter.startBlock, 0)
        let end    = .valueOf(function, graph, counter.isSwapped ? test.a : test.b, counter.latch, 0)
        if not start.isKnown or not end.isKnown
        {
            return TooLarge
        }

        let index = .known.count
        var size  = 0_u32
        .known.add(Known{counter.value, loop, start.bits})
        for turn in (.hasCalls[loop] ? MaxSkippedTurns : MaxTurns)
        {
            size += .sizes[loop]
            var inner = .firstInner[loop]
            while inner != NoValue and size <= .maxNestSize()
            {
                var ignored: u32
                let more = .isOpen ? .sizeOfNest(inner) : .measure(function, graph, inner, ref ignored)
                size  = more == TooLarge ? TooLarge : size + more
                inner = .nextInner[inner]
            }

            if size > .maxNestSize()
            {
                break
            }

            let next   = foldBinary(.Add, sum.type, .known[index].bits, growth)
            let left   = counter.isSwapped ? end.bits : next.bits
            let right  = counter.isSwapped ? next.bits : end.bits
            let result = foldBinary(test.op, test.type, left, right)
            if not next.isKnown or not result.isKnown
            {
                break
            }

            if (result.bits != 0) != counter.stays
            {
                .known.resize(index)
                deref turns = turn + 1
                return size
            }

            .known[index].bits = next.bits
        }

        .known.resize(index)
        return TooLarge
    }

    // Returns how many instructions one turn of `loop` has, with one of each loop inside, or `TooLarge`.
    mtd const sizeOfNest(loop: u32)->u32
    {
        var size  = .hasCalls[loop] ? TooLarge : .sizes[loop]
        var inner = .firstInner[loop]
        while inner != NoValue and size <= .maxNestSize()
        {
            let more = .sizeOfNest(inner)
            size  = more == TooLarge ? TooLarge : size + more
            inner = .nextInner[inner]
        }

        return size
    }

    // Each copy tests one fixed bit. Separate branches can learn that different bits
    // take different paths, even when both paths run loops of unknown length.
    mtd testsBit(function: *IrFunction, graph: *const FlowGraph, loop: u32)->bool
    {
        let counter = .counters[loop].value
        var block   = graph.loops[loop].header
        if counter == NoValue
        {
            return false
        }

        // Follow the successful path through any guards before the bit test.
        for _ in function.blocks.count
        {
            let branch = function.terminatorOf(block)
            if branch.op != .Branch
            {
                return false
            }

            if not isStop(function, branch.a) and not isStop(function, branch.b)
            {
                return .testsShift(function, branch.dst, counter)
            }

            block = isStop(function, branch.a) ? branch.b : branch.a
            if graph.loopOf[block] != loop or block == graph.loops[loop].header
            {
                return false
            }
        }

        return false
    }

    mtd testsShift(function: *IrFunction, flag, counter: u32)->bool
    {
        let test = .definitions!.instructionOf(function, flag)
        if not test or
           (test.op != .Eq and test.op != .Ne) or
           .definitions.numberOf(function, test.b, 1) != 0
        {
            return false
        }

        let mask = .definitions.instructionOf(function, test.a)
        if not mask or mask.op != .And or .definitions.numberOf(function, mask.b, 0) != 1
        {
            return false
        }

        let shift = .definitions.instructionOf(function, mask.a)
        return shift and shift.op == .ShrU and .dependsOn(function, shift.b, counter, 0)
    }

    // Tells whether a loop inside `loop` computes something from its counter that is not only an address.
    mtd helpsInside(function: * IrFunction, graph: *const FlowGraph, loop: u32)->bool
    {
        let counter = .counters[loop].value
        if counter == NoValue
        {
            return false
        }

        for ref block, i in function.blocks where graph.loopOf[i] != loop and graph.isInLoop(cast(u32, i), loop)
        {
            for ref inst in function.code.toSlice()[block.first until block.first + block.count]
            {
                switch inst.op
                {
                case .Shl, .ShrS, .ShrU:
                    if .dependsOn(function, inst.b, counter, 0)
                    {
                        return true
                    }

                case .Eq, .Ne:
                    if .dependsOn(function, inst.a, counter, 0) or .dependsOn(function, inst.b, counter, 0)
                    {
                        return true
                    }

                default:
                    break
                }
            }
        }

        return false
    }

    // Tells whether `value` is only made from `counter` and from constants.
    mtd dependsOn(function: * IrFunction, value, counter, depth: u32)->bool
    {
        const MaxDepth = 8_u32

        if value == counter
        {
            return true
        }

        let at = .definitions!.homeOf(value)
        if not .vanishes[value] or at == NoValue or depth > MaxDepth
        {
            return false
        }

        var result = false
        visitReads(function, ref function.code[at])
        {
            result = result or .dependsOn(function, deref operand, counter, depth + 1)
        }

        return result
    }

    // Returns what `value` holds where `block` reads it, given the counters of the loops being run.
    //
    // A counter only changes at the end of a turn, after everything that this looks at.
    mtd valueOf(function: *IrFunction, graph: *const FlowGraph, value, block, depth: u32)->Folded
    {
        const MaxDepth = 4

        for it in .known where it.value == value
        {
            // Before the loop, the counter has another value.
            return graph.isInLoop(block, it.loop) ? Folded{true, it.bits} : Folded{}
        }

        let at = .definitions!.homeOf(value)
        if at == NoValue or depth > MaxDepth
        {
            return Folded{}
        }

        return .evaluate(function, graph, at, .definitions.block[value], depth)
    }

    // Returns the result of the instruction `at` of `block`, given the counters of the loops being run.
    mtd evaluate(function: *IrFunction, graph: *const FlowGraph, at, block, depth: u32)->Folded
    {
        let inst = function.code[at]
        switch inst.op
        {
        case .Const:
            return Folded{true, inst.imm & maskOf(inst.type)}

        case .Copy:
            return .valueOf(function, graph, inst.a, block, depth + 1)

        case .Add, .Sub, .Mul, .Shl:

            // The latch of a loop around reads its counter after changing it.
            for it in .known where .counters[it.loop].latch == block
            {
                return Folded{}
            }

            let a = .valueOf(function, graph, inst.a, block, depth + 1)
            let b = .valueOf(function, graph, inst.b, block, depth + 1)
            return a.isKnown and b.isKnown ? foldBinary(inst.op, inst.type, a.bits, b.bits) : Folded{}

        default:
            return Folded{}
        }
    }

    mtd const maxNestSize()->u32 => .isForDevice ? MaxDeviceSize : MaxNestSize

    // Returns whether vectors do better than copies of the turns of `loop`.
    mtd isForVectors(function: *IrFunction, graph: *const FlowGraph, loop, turns: u32)->bool
    {
        return .suitsVectors(function, graph, loop, turns) or turns == TotalTurns and .writesLanes(function, graph, loop)
    }

    // Returns whether the backend may run several turns of `loop` at once, which copies would prevent.
    mtd suitsVectors(function: *IrFunction, graph: *const FlowGraph, loop, turns: u32)->bool
    {
        if .counters[loop].latch != graph.loops[loop].header
        {
            return false
        }

        return turns >= MinVectorTurns or turns == TotalTurns and .addsProducts(function, graph, loop)
    }

    // Returns whether `loop` only adds up products of neighbor numbers, which are the lanes of one vector.
    mtd addsProducts(function: *IrFunction, graph: *const FlowGraph, loop: u32)->bool
    {
        let block = function.blocks[graph.loops[loop].header]
        var hasTotal:   bool
        var hasProduct: bool
        for at in block.first until block.first + block.count
        {
            let inst = ref function.code[at]
            if traitsOf(inst.op) & .Effect and not (traitsOf(inst.op) & .Ends)
            {
                return false
            }

            if inst.op == .Load
            {
                let step = .stepOf(function, graph, inst.a, loop, 0)
                if step != 0 and step != sizeOf(inst.type)
                {
                    return false
                }
            }

            hasProduct = hasProduct or inst.op == .Mul and inst.type == .I32 and .stepOf(function, graph, inst.dst, loop, 0) == UnknownStep
            if writesValue(inst) and
               .definitions!.isVariable[inst.dst] and
               inst.dst != .counters[loop].value
            {
                if hasTotal or inst.type != .I32
                {
                    return false
                }

                hasTotal = true
            }
        }

        return hasTotal and hasProduct
    }

    // Returns whether each turn of `loop` computes the next element of the arrays it writes, from the next one of those
    // it reads: one vector holds them all. The loops inside have a constant number of turns, and disappear.
    mtd writesLanes(function: *IrFunction, graph: *const FlowGraph, loop: u32)->bool
    {
        var hasStore:   bool
        var hasProduct: bool
        for ref block, i in function.blocks where graph.isInLoop(cast(u32, i), loop)
        {
            for at in block.first until block.first + block.count
            {
                let inst = ref function.code[at]
                switch inst.op
                {
                case .Load, .Store:
                    let isStore = inst.op == .Store
                    let step    = .stepOf(function, graph, inst.a, loop, 0)
                    if step != sizeOf(inst.type) and (isStore or step != 0)
                    {
                        return false
                    }

                    hasStore = hasStore or isStore

                case .Branch:
                    let inner = graph.loopOf[i]
                    if .counters[inner].latch != i
                    {
                        return false
                    }

                case .Mul:
                    hasProduct = hasProduct or inst.type == .I32 and .stepOf(function, graph, inst.dst, loop, 0) == UnknownStep

                case .MulF:
                    hasProduct = true

                default:
                    let traits = traitsOf(inst.op)
                    if (traits & .Divides) or (traits & .Effect and not (traits & .Ends))
                    {
                        return false
                    }
                }
            }
        }

        return hasStore and hasProduct
    }

    // Returns how much `value` grows at each turn of `loop`, or `UnknownStep`.
    mtd stepOf(function: *IrFunction, graph: *const FlowGraph, value, loop, depth: u32)->u64
    {
        const MaxDepth = 8

        if value == .counters[loop].value
        {
            return function.code[.definitions!.at[function.code[.counters[loop].sum].b]].imm
        }

        let at = .definitions!.at[value]
        if .definitions.isVariable[value]
        {
            // The turns of a loop inside are the same each time.
            for ref counter, i in .counters where counter.value == value and graph.loops[i].parent == loop
            {
                return 0
            }

            // The counters of the loops around stay the same.
            return isWrittenIn(function, graph, loop, value) ? UnknownStep : 0
        }

        if at == NoValue or not graph.isInLoop(.definitions.block[value], loop)
        {
            return 0
        }

        let inst = function.code[at]
        if depth == MaxDepth
        {
            return UnknownStep
        }

        switch inst.op
        {
        case .Const, .GlobalAddress, .SlotAddress:
            return 0

        case .Copy, .ExtendS, .ExtendU:
            return .stepOf(function, graph, inst.a, loop, depth + 1)

        case .Add, .Mul, .Shl:
            let left  = .stepOf(function, graph, inst.a, loop, depth + 1)
            let right = .stepOf(function, graph, inst.b, loop, depth + 1)
            if left == UnknownStep or right == UnknownStep
            {
                return UnknownStep
            }

            if inst.op == .Add
            {
                return left + #wrap right
            }

            if left == 0 and right == 0
            {
                return 0
            }

            let factor = .definitions.numberOf(function, inst.b, UnknownStep)
            if right != 0 or factor == UnknownStep
            {
                return UnknownStep
            }

            return inst.op == .Mul ? left * #wrap factor : left << cast(u32, factor & 63)

        default:
            return UnknownStep
        }
    }
}

// Copies.
private impl LoopUnroller
{
    // Finds the unrolled loop around each block, and gives the new blocks their index.
    mtd placeBlocks(graph: *const FlowGraph)
    {
        reset(ref .loopOf, graph.loopOf.count, NoValue)
        reset(ref .rank, graph.loopOf.count, 0)
        reset(ref .length, graph.loops.count, 0)
        reset(ref .firstBlock, graph.loops.count, NoValue)
        for i in graph.loopOf.count
        {
            var loop = graph.loopOf[i]
            while loop != NoValue and .turns[loop] == NoValue
            {
                loop = graph.loops[loop].parent
            }

            if loop != NoValue and .turns[loop] != 0
            {
                .loopOf[i]    = loop
                .rank[i]      = .length[loop]
                .length[loop] += 1
            }
        }

        var next = 0_u32
        for loop, i in .loopOf
        {
            if loop == NoValue
            {
                .rank[i] = next
                next     += 1
            }
            else if .firstBlock[loop] == NoValue
            {
                .firstBlock[loop] = next
                next += .length[loop] * .turns[loop]
            }
        }
    }

    // Writes the function again. The copies of a loop go where its first block was.
    mtd rebuild(function: *IrFunction, graph: *const FlowGraph)
    {
        .placeBlocks(graph)
        .code.clear()
        .blocks.clear()
        let count = cast(u32, function.blocks.count)
        for i in count
        {
            let loop = .loopOf[i]
            if loop == NoValue
            {
                .copyBlock(function, graph, i, NoValue, 0)
            }
            else if .rank[i] == 0
            {
                for turn in .turns[loop]
                {
                    var left = .length[loop]
                    var from = i
                    while left != 0
                    {
                        if .loopOf[from] == loop
                        {
                            .copyBlock(function, graph, from, loop, turn)
                            left -= 1
                        }

                        from += 1
                    }
                }
            }
        }

        function.exchangeBlocks(ref .code, ref .blocks)
    }

    mtd copyBlock(function: *IrFunction, graph: *const FlowGraph, block, loop, turn: u32)
    {
        let range = function.blocks[block]
        let first = cast(u32, .code.count)
        .code.add(function.code[range.first until range.first + range.count])
        .blocks.add(IrBlock{first, range.count})
        if turn != 0 and (.isForDevice or .hasCalls[loop])
        {
            .separateLists(function, first)
        }

        let last = .code.backPtr()
        if loop != NoValue and .counters[loop].latch == block
        {
            // The number of turns tells where the last instruction goes.
            let header = graph.loops[loop].header
            let isLast = turn + 1 == .turns[loop]
            let next   = isLast == .counters[loop].stays ? last.b : last.a
            let target = .targetOf(next, loop, next == header ? turn + 1 : turn)
            deref last = IrInst{op: .Jump, dst: NoValue, a: target, position: last.position}
            return
        }

        // The block after the test belongs to this turn, but jumps to the next. Its last copy is unreachable.
        if loop != NoValue and
           last.op == .Jump and
           last.a == graph.loops[loop].header and
           turn + 1 < .turns[loop]
        {
            last.a = .targetOf(last.a, loop, turn + 1)
            return
        }

        visitTargets(last)
        {
            deref target = .targetOf(deref target, loop, turn)
        }
    }

    // Gives arguments of their own to the copies from `first` on: their values get other names.
    mtd separateLists(function: *IrFunction, first: u32)
    {
        for at in first until cast(u32, .code.count)
        {
            separateArguments(function, ref .code[at])
        }
    }

    // Returns the new index of the block `target`, which turn `turn` of `loop` goes to.
    mtd targetOf(target, loop, turn: u32)->u32
    {
        let other = .loopOf[target]
        if other == NoValue
        {
            return .rank[target]
        }

        return .firstBlock[other] + .rank[target] + (other == loop ? turn * .length[loop] : 0)
    }
}
