#global internal

using Core

// Takes the tests that only matter at the ends of a loop out of its middle.
//
// ```text
// for x in width                          turns 0 to 2             the loop as it was
// {                                       turns 2 to width - 1     into[x] = from[x - 2] + from[x + 1]
//     let left  = max(x - 2, 0)           the last turn            the loop as it was
//     let right = min(x + 1, width - 1)
//     into[x] = from[left] + from[right]
// }
// ```
//
// The counter grows by one, so a comparison of it with a limit changes at one turn. When this turn is close to the first
// or the last one, three loops do the work of one, and the one in the middle knows the result. The backend can then
// give it vectors. A comparison that never changes needs a single loop.
struct EdgeSplitter
{
    private
    {
        definitions: maybe *Definitions
        tests:       Array!{EdgeTest}
        code:        Array!{IrInst}      // New instructions, after the ones of the function
        blocks:      Array!{IrBlock}     // New blocks, after the ones of the function
        opened:      u64     // Where the current one starts in `code`
        position:    u32
    }
}

// Holds what makes the turns of a loop: `value` starts, grows by one at `update`, and stays below a limit.
private struct EdgeLoop
{
    header:   u32
    value:    u32
    next:     u32     // The sum that the counter takes
    update:   u32     // Instruction that gives it to the counter
    test:     u32
    exit:     u32
    limit:    u32
    type:     IrType
    isSigned: bool
    start:    s64
    isKnown:  bool     // `end` is the limit
    end:      s64
    first:    s64     // Turns of the loop in the middle, `last` being the number of turns after it when the limit is not known
    last:     s64
}

// Holds a comparison that tells whether the counter is below a turn, or the opposite.
private struct EdgeTest
{
    at:        u32
    isFromEnd: bool     // `turn` counts from the limit
    isInverse: bool
    turn:      s64
    isBelow:   bool     // The result in the middle, before `isInverse`
}

// Holds an integer that is constant, or the limit of a loop and a constant.
private struct EdgeNumber
{
    isKnown:   bool
    isFromEnd: bool
    bits:      s64
}

private const MaxEdge     = 8_s64     // Turns outside the loop in the middle, at each end
private const MinMiddle   = 16_s64
private const MaxBody     = 256_u32
private const MaxSwapBody = 24_u32
private const MaxGrowth   = 1024_u64        // Instructions added to a function
private const MaxDistance = 1_s64 << 20     // Between the counter and what is compared
private const MaxTurn     = 1_s64 << 30

impl EdgeSplitter
{
    // Splits the loops of `function`, and tells whether it changed. `graph` must know the loops.
    mtd run(function: *IrFunction, graph: *FlowGraph)->bool
        where .definitions keeps graph
        where ends .blocks
        where ends .code
        where ends .tests
        where ends function.blocks
        where ends function.code
        where ends function.values
    {
        .code.clear()
        .blocks.clear()
        .opened      = 0
        .definitions = graph.describeValues(function)
        var changed = false
        for loop in graph.loops
        {
            let last = function.terminatorOf(loop.header)
            if last.op != .Branch or
               last.a != loop.header or
               last.b == loop.header or
               function.blocks[loop.header].count > MaxBody
            {
                continue
            }

            var isShared = false
            for before in graph.predecessorsOf(loop.header) where before != loop.header and graph.dominates(loop.header, before)
            {
                isShared = true
            }

            if isShared or hasCall(function, loop.header)
            {
                continue
            }

            var it = EdgeLoop{header: loop.header, exit: last.b}
            if .readLoop(function, graph, ref it) and .findTests(function, ref it)
            {
                changed = .rewrite(function, graph, ref it) or changed
            }
            else if .swapsEnds(function, loop.header)
            {
                let body  = function.blocks[loop.header]
                let first = cast(u32, function.blocks.count + .blocks.count)
                .position = last.position
                .code.add(function.code[body.first until body.first + body.count - 1])
                .endBlock(function, deref last)
                redirectEntries(function, graph, loop.header, first)
                changed = true
            }
        }

        if changed
        {
            function.code.add(.code.toSlice())
            function.blocks.add(.blocks.toSlice())
        }

        return changed
    }
}

// Tells whether `block` calls something: a copy would share the list of its arguments, and vectors do not call.
private func hasCall(function: *const IrFunction, block: u32)->bool
{
    let range = function.blocks[block]
    for ref inst in function.code[range.first until range.first + range.count] where traitsOf(inst.op) & .ReadsList
    {
        return true
    }

    return false
}

private impl EdgeSplitter
{
    // Returns the only instruction that writes `value`, or `NoValue`.
    mtd const homeOf(value: u32)->u32 => .definitions!.isVariable[value] ? NoValue : .definitions.at[value]

    mtd isConstant(function: *IrFunction, value: u32, bits: *s64)->bool
    {
        let at = .homeOf(value)
        if at == NoValue or function.code[at].op != .Const or not isInteger(function.values[value])
        {
            return false
        }

        deref bits = signedOf(function.code[at].imm, function.values[value])
        return true
    }

    mtd isInside(function: *IrFunction, block, at: u32)->bool
    {
        let range = function.blocks[block]
        return at >= range.first and at < range.first + range.count
    }

    // A short reversal often starts at a known element whose value is
    // already in a register. Give the first exchange its own block so
    // value numbering can reuse that read. A fixed bound can instead
    // be a swap of two whole rows, which should stay a vector loop.
    mtd swapsEnds(function: *IrFunction, header: u32)->bool
    {
        let block = function.blocks[header]
        if header == 0 or block.count > MaxSwapBody or .code.count + block.count > MaxGrowth
        {
            return false
        }

        let test = .homeOf(function.terminatorOf(header).dst)
        if test == NoValue or not .isInside(function, header, test)
        {
            return false
        }

        let cmp = ref function.code[test]
        if cmp.op != .LtS and cmp.op != .LtU
        {
            return false
        }

        var moves  = false
        var first  = NoValue
        var second = NoValue
        for at in block.first until test
        {
            let inst = ref function.code[at]
            if writesValue(inst) and inst.dst == cmp.b
            {
                moves = true
            }

            if inst.op == .Store
            {
                if second != NoValue
                {
                    return false
                }

                second = first
                first  = at
            }
        }

        return moves and
               second != NoValue and
               .readsFrom(function, header, first, second) and
               .readsFrom(function, header, second, first)
    }

    mtd readsFrom(function: *IrFunction, header, one, other: u32)->bool
    {
        let at = .homeOf(function.code[one].b)
        if at == NoValue or not .isInside(function, header, at)
        {
            return false
        }

        let load  = ref function.code[at]
        let store = ref function.code[other]
        return load.op == .Load and load.a == store.a and load.imm == store.imm and load.type == store.type
    }

    // Only the incoming edges change. The back edge still enters the original loop.
    func redirectEntries(function: *IrFunction, graph: *const FlowGraph, header, first: u32)
    {
        for before in graph.predecessorsOf(header) where before != header
        {
            let last = function.terminatorOf(before)
            if last.a == header
            {
                last.a = first
            }

            if last.op == .Branch and last.b == header
            {
                last.b = first
            }
        }
    }

    // Finds the counter of the loop of one block `it.header`.
    mtd readLoop(function: *IrFunction, graph: *const FlowGraph, it: *EdgeLoop)->bool
    {
        let last = function.terminatorOf(it.header)
        it.test = .homeOf(last.dst)
        if it.test == NoValue or not .isInside(function, it.header, it.test)
        {
            return false
        }

        let test = ref function.code[it.test]
        if (test.op != .LtS and test.op != .LtU) or (test.type != .I64 and test.type != .I32)
        {
            return false
        }

        it.type     = test.type
        it.isSigned = test.op == .LtS
        it.limit    = test.b
        let home = .homeOf(it.limit)
        if .definitions!.isVariable[it.limit] or home != NoValue and .isInside(function, it.header, home)
        {
            return false
        }

        // The counter takes a sum that has a name, or is the sum.
        let range = function.blocks[it.header]
        it.value = NoValue
        for at in range.first until range.first + range.count
        {
            let inst = ref function.code[at]
            if not writesValue(inst) or not .definitions.isVariable[inst.dst]
            {
                continue
            }

            let sum = inst.op == .Copy ? .homeOf(inst.a) : at
            if sum == NoValue or not .isInside(function, it.header, sum)
            {
                continue
            }

            let add        = ref function.code[sum]
            var step       = 0_s64
            let isCompared = inst.op == .Copy and inst.a == test.a or inst.dst == test.a and at < it.test
            if add.op == .Add and
               add.a == inst.dst and
               sum <= at and
               isCompared and
               .isConstant(function, add.b, ref step) and
               step == 1
            {
                it.value  = inst.dst
                it.next   = add.dst
                it.update = at
                break
            }
        }

        if it.value == NoValue or it.value < function.paramCount or .definitions.writes[it.value] != 2
        {
            return false
        }

        it.isKnown = .isConstant(function, it.limit, ref it.end)
        return .findStart(function, graph, it) and (not it.isKnown or it.start < it.end and it.end < MaxTurn)
    }

    // Finds the constant that the counter starts with, each time that the loop is reached.
    mtd findStart(function: *IrFunction, graph: *const FlowGraph, it: *EdgeLoop)->bool
    {
        const MaxBlocks = 8

        let around = graph.loops[graph.loopOf[it.header]].parent
        var block  = it.header
        for _ in MaxBlocks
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
                if not writesValue(inst) or inst.dst != it.value
                {
                    continue
                }

                if inst.op == .Const
                {
                    it.start = signedOf(inst.imm, inst.type)
                }
                else if inst.op != .Copy or not .isConstant(function, inst.a, ref it.start)
                {
                    return false
                }

                return graph.loopOf[block] == around and it.start >= 0 and it.start < MaxTurn
            }
        }

        return false
    }

    // Returns what `value`, which the loop does not write, holds.
    mtd numberOf(function: *IrFunction, it: *const EdgeLoop, value: u32)->EdgeNumber
    {
        var result = EdgeNumber{isKnown: true}
        if .isConstant(function, value, ref result.bits)
        {
            return result
        }

        if value == it.limit
        {
            return {isKnown: true, isFromEnd: true}
        }

        // Either one can be a sum of the other, or both be sums of the same number.
        var ours, theirs: s64
        let base   = .baseOf(function, value, ref ours)
        let isNear = base == .baseOf(function, it.limit, ref theirs) and ours <= theirs
        return isNear ? {isKnown: true, isFromEnd: true, bits: ours - theirs} : {}
    }

    // Returns the value that `value` is a sum of, with a constant that it gives.
    mtd baseOf(function: *IrFunction, value: u32, bits: *s64)->u32
    {
        deref bits = 0
        let at = .homeOf(value)
        if at == NoValue or
           function.code[at].op != .Add or
           .definitions!.isVariable[function.code[at].a]
        {
            return value
        }

        return .isConstant(function, function.code[at].b, bits) and Math.abs(deref bits) <= MaxDistance ? function.code[at].a : value
    }

    // Lists the comparisons whose result is known in the middle, and tells whether there is one.
    mtd findTests(function: *IrFunction, it: *EdgeLoop)->bool
    {
        .tests.clear()
        it.first = it.start
        it.last  = 0
        let range = function.blocks[it.header]
        for at in range.first until it.update
        {
            let inst     = ref function.code[at]
            let isSigned = inst.op == .LtS or inst.op == .LeS
            if at == it.test or
               inst.type != it.type or
               not (isSigned or inst.op == .LtU or inst.op == .LeU)
            {
                continue
            }

            // Written `counter + distance < number`, or as the opposite of that.
            for isSwapped in [false, true]
            {
                var distance: s64
                let moving = isSwapped ? inst.b : inst.a
                let fixed  = isSwapped ? inst.a : inst.b
                if moving != it.value and not .isMoving(function, it, moving, ref distance)
                {
                    continue
                }

                let number = .numberOf(function, it, fixed)
                let isLess = inst.op == .LtS or inst.op == .LtU
                if not number.isKnown or
                   Math.abs(number.bits) > MaxTurn or
                   (not isSigned and (it.start + distance < 0 or (not number.isFromEnd and number.bits < 0))) or
                   (number.isFromEnd and isSigned != it.isSigned) or
                   (number.isFromEnd and
                    not isSigned and
                    number.bits + (it.isKnown ? it.end : MinMiddle) < 0) or
                   (not it.isKnown and isSigned and not it.isSigned)
                {
                    continue
                }

                let turn = number.bits - distance + (isLess == isSwapped ? 1 : 0)
                .addTest(it, EdgeTest{at: at, isFromEnd: number.isFromEnd, isInverse: isSwapped, turn: turn}, distance)
                break
            }
        }

        return .tests.count != 0
    }

    // Tells whether `value` is the counter and a constant, `distance`.
    mtd isMoving(function: *IrFunction, it: *const EdgeLoop, value: u32, distance: *s64)->bool
    {
        let at = .homeOf(value)
        return at != NoValue and
               .isInside(function, it.header, at) and
               function.code[at].op == .Add and
               function.code[at].a == it.value and
               .isConstant(function, function.code[at].b, distance) and
               Math.abs(deref distance) <= MaxDistance
    }

    // Keeps `test` if few turns separate it from an end of the loop, and moves the middle past them.
    mtd addTest(it: *EdgeLoop, test: EdgeTest, distance: s64)
    {
        var known = test
        if it.isKnown and test.isFromEnd
        {
            known.turn      += it.end
            known.isFromEnd = false
        }

        // The counter and the distance cannot reach the greatest number before the last turns.
        let least = it.isKnown ? 0_s64 : Math.max(distance - 1, 0)
        if least > MaxEdge
        {
            return
        }

        if known.isFromEnd
        {
            if -known.turn > MaxEdge
            {
                return
            }

            known.isBelow = true
            it.last       = Math.max(it.last, Math.max(-known.turn, least))
        }
        else if known.turn - it.start <= MaxEdge
        {
            known.isBelow = false
            it.first      = Math.max(it.first, known.turn)
            it.last       = Math.max(it.last, least)
        }
        else if it.isKnown and it.end - known.turn <= MaxEdge
        {
            known.isBelow = true
            it.last       = Math.max(it.last, it.end - known.turn)
        }
        else
        {
            return
        }

        .tests.add(known)
    }

    mtd rewrite(function: *IrFunction, graph: *const FlowGraph, it: *const EdgeLoop)->bool
    {
        let isWhole = it.first == it.start and it.last == 0
        if it.isKnown and isWhole
        {
            for test in .tests
            {
                setTest(ref function.code[test.at], test)
            }

            return true
        }

        if .code.count + cast(u64, function.blocks[it.header].count) * 2 > MaxGrowth or
           (it.isKnown and it.end - it.last - it.first < MinMiddle)
        {
            return false
        }

        // The loop as it was makes the last turns. It also makes all of them when there are too few.
        .position = function.terminatorOf(it.header).position
        let base   = cast(u32, function.blocks.count + .blocks.count)
        let start  = .number(function, it.type, it.first)
        var bound  = it.limit
        let head   = base + 1
        let middle = it.first > it.start ? base + 2 : base + 1
        if it.isKnown
        {
            bound = .number(function, it.type, it.end - it.last)
            .endBlock(function, IrInst{op: .Jump, dst: NoValue, a: head})
        }
        else
        {
            if it.last != 0
            {
                bound = .emit(function, .Add, it.type, it.limit, .number(function, it.type, -it.last))
            }

            let few    = .number(function, it.type, it.first + it.last + MinMiddle)
            let isLong = .emit(function, it.isSigned ? .LtS : .LtU, it.type, few, it.limit)
            .endBlock(function, IrInst{op: .Branch, dst: isLong, a: head, b: it.header})
        }

        if it.first > it.start
        {
            .copyLoop(function, it, head, middle, start, false)
        }

        let hasEnd = it.last != 0
        .copyLoop(function, it, middle, hasEnd ? middle + 1 : it.exit, bound, true)
        if hasEnd
        {
            // A constant tells how many turns are left.
            .code.add(IrInst{op: .Copy, type: it.type, dst: it.value, a: bound, position: .position})
            .endBlock(function, IrInst{op: .Jump, dst: NoValue, a: it.header})
        }

        redirectEntries(function, graph, it.header, base)
        return true
    }

    // Writes the loop at the new block `index`, until the counter is `bound`. It then goes to `exit`.
    mtd copyLoop(function: *IrFunction, it: *const EdgeLoop, index, exit, bound: u32, isMiddle: bool)
    {
        let range = function.blocks[it.header]
        let first = .code.count
        .code.add(function.code[range.first until range.first + range.count - 1])
        for test in .tests where isMiddle
        {
            setTest(ref .code[first + test.at - range.first], test)
        }

        var again = function.code[it.test]
        again.a   = it.next
        again.b   = bound
        again.dst = function.addValue(.I8)
        .code.add(again)
        .endBlock(function, IrInst{op: .Branch, dst: again.dst, a: index, b: exit})
    }

    mtd number(function: *IrFunction, type: IrType, bits: s64)->u32
    {
        let result = function.addValue(type)
        .code.add(IrInst{op: .Const, type: type, dst: result, position: .position, imm: cast #bit(u64, bits) & maskOf(type)})
        return result
    }

    mtd emit(function: *IrFunction, op: IrOp, type: IrType, a, b: u32)->u32
    {
        let result = function.addValue(op == .Add ? type : .I8)
        .code.add(IrInst{op: op, type: type, dst: result, a: a, b: b, position: .position})
        return result
    }

    // Ends the current block with `last`.
    mtd endBlock(function: *const IrFunction, last: IrInst)
    {
        .code.add(last)
        .blocks.add(IrBlock{cast(u32, function.code.count + .opened), cast(u32, .code.count - .opened)})
        .code.backPtr().position = .position
        .opened = .code.count
    }
}

// Replaces the comparison `inst` by its result in the middle of the loop.
private func setTest(inst: *IrInst, test: EdgeTest)
{
    deref inst = IrInst{op: .Const, type: .I8, dst: inst.dst, position: inst.position, imm: test.isBelow != test.isInverse ? 1 : 0}
}
