#global internal

using Core

// Gives a vector to four numbers that the same operations compute.
//
// ```text
// a = f(x, u)                     [a, b, c, d] = f([x, y, x, y], [u, u, v, v])
// b = f(y, u)
// c = f(x, v)        the other code only takes what it needs out of the vector
// d = f(y, v)
// ```
//
// The corners of a cell, the sides of a box and the four components of a color are often written this way. The search
// starts from the results: four instructions of a block whose last operations are the same, and it follows their
// operands as long as they agree. The numbers that differ are put together, which has a price: only a tree that saves
// more than that is changed.
//
// Two results that agree take the low half of a vector, and the high half repeats them. Two others can come with them,
// when they read the same values: the near side of two boxes and their far side.
//
// ```text
// for each frame:
//     left  = f(input[0], old)        [left, right] = f([input[0], input[1]], [old, last])
//     old   = g(left)                 [old, last]   = g([left, right])
//     right = f(input[1], last)
//     last  = g(right)
// ```
//
// The turns of a loop can also give numbers to each other, such as the filters of two sounds or of the components of a
// color. The variables then become a vector for the whole loop. Several turns cannot run at once there, so the lanes are the
// only ones to win.
//
// What reads the results before the last one is ready waits for the vector. Nothing that touches memory moves over an
// access that can be to the same bytes. Every number gets the same operations, in the same order.
struct LanePacker
{
    private
    {
        first:   u32     // The block
        width:   u32     // Results to compute at once: two or four
        count:   u32
        reads:   Array!{u32}      // Number of reads of each value
        writes:  Array!{u32}      // Number of instructions that write it
        homes:   Array!{u32}      // The one of the block, or `NoValue`
        shapes:  Array!{u64}      // What the last operations of each instruction are
        isGone:  Array!{bool}     // The vectors do the work of this instruction
        isLate:  Array!{bool}     // This one waits for the vector
        taken:   Array!{u32}      // Reads of each value that the vectors make useless
        touched: Array!{u32}      // Values that have some
        nodes:   Array!{LaneNode}
        tried:   Array!{u64}         // Shapes that did not make a vector
        pairs:   Array!{#type [2] u32}     // Results that two lanes do not pay for alone
        code:    Array!{IrInst}
        packed:  Array!{IrInst}
        outside: Array!{IrInst}       // What goes before the loop
        turns:   Array!{LaneTurn}     // Numbers that the turns of the loop give to each other
        finder:  PlaceFinder
        isFound: bool     // `finder` knows the code
    }
}

private const Lanes = 4_u32

private struct LaneTurn
{
    variable: u32
    source:   u32     // Value that the next turn finds in it
    copy:     u32     // The instruction that writes it
}

private enum LaneKind: u8
{
    Shared     // Every lane is `lanes[0]`
    Apart      // Each lane is a value
    Row        // Consecutive numbers in memory
    Same       // The bits of operand 0
    Work       // The operation of the first lane
    Mask       // The same, for a comparison: every bit of a lane is set where it holds
    Turn       // Variables that come from the turn before, where operand 0 leaves them for the next one
}

private struct LaneNode
{
    kind:       LaneKind
    isInverted: bool     // `Mask`: every bit is set where it does not hold
    isNarrow:   bool     // `Apart`: one load can read the integers that become these floats
    lanes:      [Lanes] u32
    operands:   [3] u32 = NoValue
    result:     u32     = NoValue
}

// A load of an integer.
private struct NarrowLoad
{
    load:     u32 = NoValue     // Its place in the block, or `NoValue`
    isSigned: bool
}

private const MinBlock = 16_u32     // Instructions of a block that is worth a look
private const MaxBlock = 2048_u32
private const MaxNodes = 96_u64
private const MaxReach = 192_u32     // Instructions between the first result and the last
private const MinGain  = 8_s32

impl LanePacker
{
    // Changes the blocks that can be, and tells whether there was one. `places` tells where the variables of the module are,
    // and `graph` must know the loops.
    mtd run(function: *IrFunction, places: [..] const KeptPlace, graph: *const FlowGraph)->bool
    {
        var isCounted = false
        var isChanged = false
        for ref loop in graph.loops
        {
            let header = loop.header
            let latch  = hasTurns(function, header) ? header : .checkedLatch(function, graph, header)
            if latch == NoValue
            {
                continue
            }

            if not isCounted
            {
                .countValues(function)
                isCounted = true
            }

            isChanged = .packTurns(function, places, graph, header, latch) or isChanged
        }

        for number in cast(u32, function.blocks.count) where hasWork(function, number)
        {
            if not isCounted
            {
                .countValues(function)
                isCounted = true
            }

            isChanged = .sinkCheckedWork(function, graph, number) or isChanged

            // Four results first: two of them would keep the others out.
            for width in [Lanes, Lanes / 2]
            {
                .width    = width
                isChanged = .packBlock(function, places, number) or isChanged
            }
        }

        return isChanged
    }
}

// Tells whether a block computes enough floats, in a way that several turns of a loop cannot do at once.
private func hasWork(function: *IrFunction, number: u32)->bool
{
    let block = function.blocks[number]
    if block.count < MinBlock or block.count > MaxBlock
    {
        return false
    }

    var sums   = 0_u32
    let last   = function.terminatorOf(number)
    let isLoop = last.op == .Branch and (last.a == number or last.b == number)
    var isFar  = not isLoop
    for at in block.first until block.first + block.count
    {
        let inst = ref function.code[at]
        sums += inst.type == .F32 and isLaneWork(inst) ? 1 : 0

        // A place that comes from another one does not follow the counter.
        isFar = isFar or (inst.op == .Load and isInteger(inst.type) and isAddressOf(function, block, inst.dst))
    }

    return sums >= Lanes * 2 and isFar
}

// Tells whether the address of a load of `block` comes directly from integer `value`.
private func isAddressOf(function: *IrFunction, block: IrBlock, value: u32)->bool
{
    const MaxSteps = 4

    var next = value
    for _ in MaxSteps
    {
        var reader = NoValue
        for at in block.first until block.first + block.count
        {
            let inst = ref function.code[at]
            if inst.a != next and not (traitsOf(inst.op) & .ReadsB and inst.b == next)
            {
                continue
            }

            if inst.op == .Load
            {
                return true
            }

            if reader == NoValue and
               (inst.op == .Add or
                inst.op == .ExtendU or
                inst.op == .ExtendS or
                inst.op == .Shl or
                inst.op == .Mul)
            {
                reader = inst.dst
            }
        }

        if reader == NoValue
        {
            return false
        }

        next = reader
    }

    return false
}

// Tells whether four lanes can do the work of `inst` at once.
private func isLaneWork(inst: *const IrInst)->bool
{
    switch inst.op
    {
    case .AddF, .SubF, .MulF, .DivF, .MulAddF, .NegF, .SqrtF, .FloorF, .CeilF, .TruncF, .Select: return inst.type == .F32
    case .BitCast:        return inst.type == .F32 or inst.type == .I32
    case .And, .Or, .Xor: return inst.type == .I8 or inst.type == .I16 or inst.type == .I32
    case .Shl:            return inst.type == .I32
    case .ExtendU:        return inst.type == .I16 or inst.type == .I32
    default:              return false
    }
}

private func isComparison(inst: *const IrInst)->bool
{
    switch inst.op
    {
    case .LtF, .LeF: return inst.type == .F32
    case .Eq, .Ne:   return inst.type == .I8 or inst.type == .I16 or inst.type == .I32
    case .LtU, .LeU: return inst.type == .I8 or inst.type == .I16
    case .LtS, .LeS: return inst.type == .I32
    default:         return false
    }
}

private func operandCount(inst: *const IrInst)->u32
{
    let traits = traitsOf(inst.op)
    return traits & .ReadsImm ? 3_u32 : traits & .ReadsB ? 2 : 1
}

private func operandOf(inst: *const IrInst, i: u32)->u32 => i == 0 ? inst.a : i == 1 ? inst.b : cast(u32, inst.imm)

private func canExchange(op: IrOp)->bool
{
    return op == .AddF or
           op == .MulF or
           op == .MulAddF or
           op == .And or
           op == .Or or
           op == .Xor
}

// The search.
private impl LanePacker
{
    mtd countValues(function: *IrFunction)
    {
        .isFound = false
        reset(ref .homes, function.values.count, NoValue)
        reset(ref .taken, function.values.count, 0_u32)
        reset(ref .reads, function.values.count, 0_u32)
        reset(ref .writes, function.values.count, 0_u32)
        for i in function.paramCount
        {
            .writes[i] = 1
        }

        for ref inst in function.code
        {
            visitReads(function, inst)
            {
                .reads[deref operand] += 1
            }

            if writesValue(inst)
            {
                .writes[inst.dst] += 1
            }
        }
    }

    // A row's first lane can be split by checks on the indices it reads.
    // Delay its floating point operands until all those checks succeeded.
    // Keep every check and integer calculation in its original path.
    mtd sinkCheckedWork(function: *IrFunction, graph: *const FlowGraph, number: u32)->bool
    {
        const MaxChecked = 8
        let end   = function.blocks[number].first + function.blocks[number].count
        var first = number
        for _ in MaxChecked
        {
            if first == 0 or
               graph.predecessorsOf(first).count != 1 or
               not .canDelay(function, first - 1) or
               end - function.blocks[first - 1].first > MaxBlock
            {
                break
            }

            first -= 1
        }

        if first == number
        {
            return false
        }

        .packed.clear()
        var write = function.blocks[first].first
        for i in first until number
        {
            let block = function.blocks[i]
            function.blocks[i].first = write
            for at in block.first until block.first + block.count
            {
                let inst = function.code[at]
                if inst.type == .F32
                {
                    .packed.add(inst)
                }
                else
                {
                    function.code[write] = inst
                    write += 1
                }
            }

            function.blocks[i].count = write - function.blocks[i].first
        }

        function.blocks[number].first = write
        function.blocks[number].count += cast(u32, .packed.count)
        for inst in .packed
        {
            function.code[write] = inst
            write += 1
        }

        .isFound = false
        return true
    }

    mtd canDelay(function: *IrFunction, index: u32)->bool
    {
        let block = function.blocks[index]
        let jump  = function.terminatorOf(index)
        if block.count > 32 or
           block.first + block.count != function.blocks[index + 1].first or
           jump.op != .Branch or
           jump.a != index + 1 and
           jump.b != index + 1 or
           not isIndexStop(function, jump.a == index + 1 ? jump.b : jump.a)
        {
            return false
        }

        // The integer operations cannot read the floats. No store, call,
        // atomic access or change to an operand can move past a load.
        var found: bool
        for at in block.first until block.first + block.count - 1
        {
            let inst = ref function.code[at]
            if not writesValue(inst) or .writes[inst.dst] != 1
            {
                return false
            }

            switch inst.op
            {
            case .Load, .Const, .ExtendU, .ExtendS, .Mul, .Add, .Shl, .LeU, .LtU: break
            case .MulF, .MulAddF, .AddF, .SubF where inst.type == .F32: found = true
            default: return false
            }
        }

        return found
    }

    mtd packBlock(function: *IrFunction, places: [..] const KeptPlace, number: u32)->bool
    {
        const MaxPacks = 16

        var isChanged = false
        .tried.clear()
        .turns.clear()
        for _ in MaxPacks
        {
            .first = function.blocks[number].first
            .count = function.blocks[number].count
            .readBlock(function)
            let isFound = .findPack(function, places, number)
            .leaveBlock(function, number)
            if not isFound
            {
                break
            }

            isChanged = true
        }

        return isChanged
    }

    mtd leaveBlock(function: *IrFunction, number: u32)
    {
        for at in .first until .first + function.blocks[number].count
        {
            let dst = function.code[at].dst
            if dst != NoValue
            {
                .homes[dst] = NoValue
            }
        }
    }

    // Finds where the values of the block are computed, and the last operations of each instruction.
    mtd readBlock(function: *IrFunction)
    {
        const Depth = 3

        for k in .count
        {
            let dst = function.code[.first + k].dst
            if dst != NoValue and function.code[.first + k].op != .Branch
            {
                .homes[dst] = k
            }
        }

        reset(ref .shapes, .count, 0_u64)
        for _ in Depth
        {
            // The operands come first, so the last instructions are seen before what they read changes.
            var k = .count
            while k > 0
            {
                k -= 1
                let inst = ref function.code[.first + k]
                if not isLaneWork(inst) and not isComparison(inst)
                {
                    continue
                }

                var shape = cast(u64, cast(u8, inst.op)) * 16 + cast(u8, inst.type) + 1
                for i in operandCount(inst)
                {
                    let home = .homes[operandOf(inst, i)]
                    shape = (shape ^ (home != NoValue and home < k ? .shapes[home] : 0)) * #wrap 0x9E37_79B9_7F4A_7C15
                    shape ^= shape >> 29
                }

                if inst.op == .Select and .isExtremum(function, inst)
                {
                    // The smaller number and the greater one read the same values.
                    shape += .instOf(function, cast(u32, inst.imm)).a == inst.a ? 1 : 2
                }

                .shapes[k] = shape
            }
        }
    }

    mtd findPack(function: *IrFunction, places: [..] const KeptPlace, number: u32)->bool
    {
        .pairs.clear()
        var k = .count
        while k > 0
        {
            k -= 1
            let inst  = ref function.code[.first + k]
            let shape = .shapes[k]
            if inst.type != .F32 or
               not isLaneWork(inst) or
               .writes[inst.dst] != 1 or
               .tried.contains(shape)
            {
                continue
            }

            // The ones before that end the same way.
            var roots: [Lanes] u32
            roots[Lanes - 1] = k
            var left = Lanes - 1
            var at   = k
            while at > 0 and left > 0 and k - at < MaxReach
            {
                at -= 1
                if .shapes[at] == shape and
                   function.code[.first + at].op == inst.op and
                   .writes[function.code[.first + at].dst] == 1
                {
                    left        -= 1
                    roots[left] = at
                }
            }

            if .width == Lanes and
               not left and
               inst.op != .Select and
               .tryPack(function, places, number, roots)
            {
                return true
            }

            if .width == Lanes / 2 and
               left <= Lanes / 2 and
               .packPairs(function, places, number, [roots[2], roots[3]])
            {
                return true
            }

            .tried.add(shape)
        }

        return false
    }

    // Computes two results at once, alone or with two others that read the same values.
    mtd packPairs(function: *IrFunction, places: [..] const KeptPlace, number: u32, pair: [2] u32)->bool
    {
        const MaxPairs = 6

        if .tryPack(function, places, number, [pair[0], pair[1], pair[0], pair[1]])
        {
            return true
        }

        for other in .pairs where other[0] != pair[1] and other[1] != pair[0] and other[1] - pair[0] < MaxReach
        {
            if .tryPack(function, places, number, [pair[0], pair[1], other[0], other[1]])
            {
                return true
            }
        }

        if .pairs.count < MaxPairs and function.code[.first + pair[0]].op != .MulF
        {
            .pairs.add(pair)
        }

        return false
    }

    mtd tryPack(function: *IrFunction, places: [..] const KeptPlace, number: u32, roots: [Lanes] u32)->bool
    {
        var results: [2] u32
        var isFound = true
        .nodes.clear()
        for i in Lanes / .width
        {
            var lanes: [Lanes] u32
            for k in Lanes
            {
                lanes[k] = function.code[.first + roots[i * .width + k % .width]].dst
            }

            results[i] = .pack(function, lanes, 0)
            isFound    = isFound and results[i] != NoValue and .nodes[results[i]].kind == .Work
        }

        let last = Math.max(roots[1], roots[Lanes - 1])
        isFound = isFound and
                  .measure(function, roots) >= MinGain and
                  .findLate(function, places, Math.min(roots[0], roots[2]), last) and
                  .areReady(function, places, last)
        if isFound
        {
            .rebuild(function, number, last, results[until Lanes / .width])
        }

        .forgetTaken()
        return isFound
    }

    mtd forgetTaken()
    {
        for value in .touched
        {
            .taken[value] = 0
        }

        .touched.clear()
    }

    // Returns the node that holds the values `lanes`, or `NoValue`. The operands of a node come before it.
    mtd pack(function: *IrFunction, lanes: [Lanes] u32, depth: u32)->u32
    {
        const MaxDepth = 24_u32

        for ref node, i in .nodes where node.kind != .Mask
        {
            if .areSame(node.lanes, lanes)
            {
                return cast(u32, i)
            }
        }

        if .nodes.count >= MaxNodes
        {
            return NoValue
        }

        if .isShared(lanes)
        {
            return .addNode(LaneNode{kind: .Shared, lanes: lanes})
        }

        if depth < MaxDepth and .isSameWork(function, lanes)
        {
            let count = .nodes.count
            let work  = .addWork(function, lanes, depth)
            if work != NoValue
            {
                return work
            }

            .nodes.resize(count)
        }

        if .isTurn(lanes)
        {
            return .addNode(LaneNode{kind: .Turn, lanes: lanes})
        }

        return .addNode(LaneNode{kind: .isRow(function, lanes) ? .Row : .Apart, lanes: lanes})
    }

    mtd addNode(node: LaneNode)->u32
    {
        .nodes.add(node)
        return cast(u32, .nodes.count - 1)
    }

    func areSame(a, b: [Lanes] u32)->bool
    {
        for i in Lanes where a[i] != b[i]
        {
            return false
        }

        return true
    }

    func isShared(lanes: [Lanes] u32)->bool
    {
        return lanes[1] == lanes[0] and lanes[2] == lanes[0] and lanes[3] == lanes[0]
    }

    mtd instOf(function: *IrFunction, value: u32)->*IrInst => ref function.code[.first + .homes[value]]

    // Tells whether each value comes from the same operation of the block.
    mtd isSameWork(function: *IrFunction, lanes: [Lanes] u32)->bool
    {
        for value in lanes where .homes[value] == NoValue or .writes[value] != 1
        {
            return false
        }

        let first = .instOf(function, lanes[0])
        for value in lanes
        {
            let inst = .instOf(function, value)
            if inst.op != first.op or
               inst.type != first.type or
               (isLaneWork(inst) and inst.op >= .AddF and inst.op <= .DivF and inst.imm != first.imm)
            {
                return false
            }

            for other in lanes where other != value and inst.a == other
            {
                return false
            }
        }

        return true
    }

    // Tells whether the values are consecutive numbers in memory, which one load can read.
    mtd isRow(function: *IrFunction, lanes: [Lanes] u32)->bool
    {
        for i in Lanes
        {
            if .homes[lanes[i]] == NoValue or .writes[lanes[i]] != 1
            {
                return false
            }

            let inst  = .instOf(function, lanes[i])
            let first = .instOf(function, lanes[0])
            if inst.op != .Load or
               inst.type != .F32 or
               inst.a != first.a or
               .writes[inst.a] != 1 or
               inst.imm != first.imm + #wrap i * 4
            {
                return false
            }
        }

        return true
    }

    mtd addWork(function: *IrFunction, lanes: [Lanes] u32, depth: u32)->u32
    {
        let first = .instOf(function, lanes[0])
        if not isLaneWork(first)
        {
            return NoValue
        }

        var node = LaneNode{kind: .Work, lanes: lanes}
        if first.op == .Select
        {
            var masks: [Lanes] u32
            for i in Lanes
            {
                masks[i] = cast(u32, .instOf(function, lanes[i]).imm)
            }

            node.operands[2] = .addMask(function, masks, depth)
            if node.operands[2] == NoValue
            {
                return NoValue
            }
        }

        let count = first.op == .Select ? 2_u32 : operandCount(first)
        var sides: [3][Lanes] u32
        .readOperands(function, lanes, count, ref sides[0])
        if first.op == .Shl
        {
            // Every lane moves by the same number of bits.
            if not .isShared(sides[1]) or .constantOf(function, sides[1][0]) == null
            {
                return NoValue
            }
        }

        for i in first.op == .Shl ? 1_u32 : count
        {
            node.operands[i] = .pack(function, sides[i], depth + 1)
            if node.operands[i] == NoValue
            {
                return NoValue
            }
        }

        if first.op == .BitCast or first.op == .ExtendU
        {
            node.kind = .Same
        }

        return .addNode(node)
    }

    // Finds the operands of each lane. Those of a sum or a product can be exchanged to agree better.
    mtd readOperands(function: *IrFunction, lanes: [Lanes] u32, count: u32, sides: [*][Lanes] u32)
    {
        for i in Lanes
        {
            let inst = .instOf(function, lanes[i])
            for k in count
            {
                sides[k][i] = operandOf(inst, k)
            }

            if i > 0 and count > 1 and canExchange(inst.op)
            {
                let straight = .likeness(function, sides[0][0], inst.a) + .likeness(function, sides[1][0], inst.b)
                let crossed  = .likeness(function, sides[0][0], inst.b) + .likeness(function, sides[1][0], inst.a)
                if crossed > straight
                {
                    sides[0][i] = inst.b
                    sides[1][i] = inst.a
                }
            }
        }
    }

    // Tells how well two values go together.
    mtd likeness(function: *IrFunction, a, b: u32)->u32
    {
        if a == b
        {
            return 4
        }

        let one   = .homes[a]
        let other = .homes[b]
        if one == NoValue or other == NoValue
        {
            return 0
        }

        return (.shapes[one] == .shapes[other] and .shapes[one] != 0 ? 2_u32 : 0) +
               (function.code[.first + one].op == function.code[.first + other].op ? 1 : 0)
    }

    // Returns the node of four conditions, or `NoValue`.
    mtd addMask(function: *IrFunction, lanes: [Lanes] u32, depth: u32)->u32
    {
        for ref node, i in .nodes where node.kind == .Mask
        {
            if .areSame(node.lanes, lanes)
            {
                return cast(u32, i)
            }
        }

        if not .isSameWork(function, lanes)
        {
            return NoValue
        }

        let first = .instOf(function, lanes[0])
        if not isComparison(first)
        {
            return NoValue
        }

        var node = LaneNode{kind: .Mask, lanes: lanes, isInverted: first.op == .Ne or first.op == .LeU or first.op == .LeS}
        var sides: [3][Lanes] u32
        .readOperands(function, lanes, 2, ref sides[0])
        for i in 2_u32
        {
            node.operands[i] = .pack(function, sides[i], depth + 1)
            if node.operands[i] == NoValue
            {
                return NoValue
            }
        }

        return .addNode(node)
    }

    // Returns the constant that `value` is, wherever it is written.
    mtd constantOf(function: *IrFunction, value: u32)->maybe *const IrInst
    {
        if .writes[value] != 1
        {
            return null
        }

        if .homes[value] != NoValue
        {
            let inst = .instOf(function, value)
            return inst.op == .Const ? inst : null
        }

        for ref inst in function.code where inst.op == .Const and inst.dst == value
        {
            return inst
        }

        return null
    }
}

// The price.
private impl LanePacker
{
    // Returns the operations that the vectors save. Tells which instructions they replace.
    mtd measure(function: *IrFunction, roots: [Lanes] u32)->s32
    {
        reset(ref .isGone, .count, false)
        var gain = 0_s32
        for root, i in roots where not .isGone[root]
        {
            // The first result of each vector is there already.
            gain += .remove(function, root) - (i % .width ? 1 : 0)
        }

        // What reads a node comes after it.
        var i = .nodes.count
        while i > 0
        {
            i -= 1
            let node = ref .nodes[i]
            gain -= .priceOf(function, node)
            for value in node.lanes
            {
                let home = .homes[value]
                if home != NoValue and
                   not .isGone[home] and
                   (node.kind == .Work or
                    node.kind == .Same or
                    node.kind == .Mask or
                    node.kind == .Row) and
                   .taken[value] == .reads[value] and
                   not .isLeaf(value)
                {
                    gain += .remove(function, home)
                }
            }
        }

        return gain
    }

    // Tells whether a vector is made from `value` itself.
    mtd isLeaf(value: u32)->bool
    {
        for ref node in .nodes where node.kind == .Shared or node.kind == .Apart
        {
            for lane in node.lanes where lane == value
            {
                return true
            }
        }

        return false
    }

    // Notes that instruction `k` does not run any more, and returns what it takes.
    mtd remove(function: *IrFunction, k: u32)->s32
    {
        let inst = ref function.code[.first + k]
        .isGone[k] = true
        visitReads(function, inst)
        {
            .taken[deref operand] += 1
            .touched.add(deref operand)
        }

        switch inst.op
        {
        case .DivF, .SqrtF: return 3
        case .Select:       return .isExtremum(function, inst) ? 1 : 2
        case .Xor:          return 2
        case .BitCast, .ExtendU, .LtF: return 0
        default:            return 1
        }
    }

    mtd priceOf(function: *IrFunction, node: *const LaneNode)->s32
    {
        switch node.kind
        {
        case .Same, .Turn:
            return 0

        case .Shared:
            return .constantOf(function, node.lanes[0]) != null ? 0 : 1

        case .Row:
            return 1

        case .Mask:
            return .instOf(function, node.lanes[0]).op == .LtF ? 0 : 1

        case .Apart:
            if .isTwice(node.lanes)
            {
                // The first number can come from memory in every lane.
                return .width < Lanes and
                       .isLoaded(function, node.lanes[0]) and
                       .isLoaded(function, node.lanes[1]) ? 1 : 2
            }

            let isWhole = function.values[node.lanes[0]] != .F32
            var price   = isWhole ? 2_s32 : 1
            for i in 1_u32 until Lanes where node.lanes[i] != node.lanes[0]
            {
                price += isWhole ? 2 : 1
            }

            return price

        default:
            let op = .instOf(function, node.lanes[0]).op
            return op == .DivF or op == .SqrtF ? 3 : op == .Select and .extremumOf(function, node) == null ? 2 : 1
        }
    }

    // Tells whether only the vectors would read what this load gives.
    mtd isLoaded(function: *IrFunction, value: u32)->bool
    {
        return .homes[value] != NoValue and .instOf(function, value).op == .Load and .reads[value] == 1
    }

    // Tells whether `inst` keeps the smaller or the greater of the two numbers that its condition compares.
    mtd isExtremum(function: *IrFunction, inst: *const IrInst)->bool
    {
        let test = .homes[cast(u32, inst.imm)] != NoValue ? .instOf(function, cast(u32, inst.imm)) : null
        return inst.op == .Select and
               test != null and
               test.op == .LtF and
               test.type == .F32 and
               ((test.a == inst.a and test.b == inst.b) or (test.a == inst.b and test.b == inst.a))
    }

    // Returns the condition of a choice that keeps the smaller or the greater numbers, or null.
    mtd extremumOf(function: *IrFunction, node: *const LaneNode)->maybe *const LaneNode
    {
        if node.operands[2] == NoValue
        {
            return null
        }

        let mask = ref .nodes[node.operands[2]]
        let isIt = mask.kind == .Mask and
                   .instOf(function, mask.lanes[0]).op == .LtF and
                   ((mask.operands[0] == node.operands[0] and mask.operands[1] == node.operands[1]) or
                    (mask.operands[0] == node.operands[1] and mask.operands[1] == node.operands[0]))
        return isIt ? mask : null
    }

    // Tells whether the second half of the lanes is the first one.
    func isTwice(lanes: [Lanes] u32)->bool => lanes[2] == lanes[0] and lanes[3] == lanes[1]
}

// The order.
private impl LanePacker
{
    // Finds what must wait for the vectors, which come just before instruction `last`. Tells whether it can.
    mtd findLate(function: *IrFunction, places: [..] const KeptPlace, from, last: u32)->bool
    {
        reset(ref .isLate, .count, false)
        var guarded = false
        for k in from until last where not .isGone[k]
        {
            let inst   = ref function.code[.first + k]
            var isLate = false
            visitReads(function, inst)
            {
                let home = .homes[deref operand]
                isLate = isLate or (home != NoValue and home < k and (.isLate[home] or .isGone[home]))
            }

            if inst.op == .Branch
            {
                if .isWritten(function, inst.dst, k, last)
                {
                    return false
                }

                guarded    = true
                .isLate[k] = true
                continue
            }

            if not isLate and not (guarded and inst.op == .Store)
            {
                continue
            }

            // It moves over what comes before the vectors.
            let traits = traitsOf(inst.op)
            if inst.op == .Store ? not .canWait(function, places, k, last) :
               traits & (.Effect | .Divides | .LoadsMemory) or
               not writesValue(inst) or
               (.writes[inst.dst] != 1 and .isUsed(function, inst.dst, k, last))
            {
                return false
            }

            var isKept = true
            visitReads(function, inst)
            {
                isKept = isKept and not .isWritten(function, deref operand, k, last)
            }

            if not isKept
            {
                return false
            }

            .isLate[k] = true
        }

        return true
    }

    // Tells whether store `k` can move over what comes before instruction `last`.
    mtd canWait(function: *IrFunction, places: [..] const KeptPlace, k, last: u32)->bool
    {
        if not .isFound
        {
            .finder.prepare(function)
            .isFound = true
        }

        let store = ref function.code[.first + k]
        let place = .finder.placeOf(function, places, store)
        for i in k + 1 until last where not .isLate[i]
        {
            let inst   = ref function.code[.first + i]
            let traits = traitsOf(inst.op)
            if inst.op != .Load and inst.op != .Store
            {
                if traits & (.Effect | .LoadsMemory)
                {
                    return false
                }

                continue
            }

            let other = .finder.placeOf(function, places, inst)
            if not areApart(ref place, sizeOf(store.type), ref other, sizeOf(inst.type))
            {
                return false
            }
        }

        return true
    }

    // Tells whether an instruction between `from` and `last` reads `value` or changes it.
    mtd isUsed(function: *IrFunction, value, from, last: u32)->bool
    {
        for k in from + 1 until last
        {
            let inst   = ref function.code[.first + k]
            var isRead = inst.dst == value
            visitReads(function, inst)
            {
                isRead = isRead or deref operand == value
            }

            if isRead
            {
                return true
            }
        }

        return false
    }

    // Tells whether an instruction between `from` and `last` changes `value`.
    mtd isWritten(function: *IrFunction, value, from, last: u32)->bool
    {
        if .writes[value] == 1
        {
            return false
        }

        for k in from + 1 until last where function.code[.first + k].dst == value
        {
            return true
        }

        return false
    }

    // Tells whether each number that the vectors read is there, and the same, just before instruction `last`.
    mtd areReady(function: *IrFunction, places: [..] const KeptPlace, last: u32)->bool
    {
        for ref node in .nodes
        {
            if node.kind == .Work or node.kind == .Same or node.kind == .Mask or node.kind == .Turn
            {
                // An operation that also stays gives its result to what comes after it: only its lanes matter here.
                continue
            }

            for value in node.lanes
            {
                let home = .homes[value]
                if home == NoValue
                {
                    continue
                }

                if home >= last and .turnOf(value) != NoValue
                {
                    // What the turn before left, which this one does not read after it changes it.
                    continue
                }

                if home >= last or
                   .isLate[home] or
                   .writes[value] != 1 or
                   (.isGone[home] and node.kind != .Row)
                {
                    return false
                }

                if node.kind == .Row
                {
                    // A store in between can change what the load reads.
                    for k in home until last where function.code[.first + k].op != .Branch and traitsOf(function.code[.first + k].op) & .Effect
                    {
                        return false
                    }
                }
            }
        }

        for ref node in .nodes where node.kind == .Apart
        {
            node.isNarrow = .isNarrowRow(function, places, node.lanes, last)
        }

        return true
    }

    // Tells whether the lanes are floats made of consecutive integers of 8, 16 or 32 bits, which stay the same from their
    // loads to instruction `last`.
    mtd isNarrowRow(function: *IrFunction, places: [..] const KeptPlace, lanes: [Lanes] u32, last: u32)->bool
    {
        let first = .narrowOf(function, lanes[0])
        if first.load == NoValue
        {
            return false
        }

        if not .isFound
        {
            .finder.prepare(function)
            .isFound = true
        }

        var start = first.load
        let from  = ref function.code[.first + first.load]
        for i in 1_u32 until .isTwice(lanes) ? 2_u32 : Lanes
        {
            let next = .narrowOf(function, lanes[i])
            if next.load == NoValue or next.isSigned != first.isSigned
            {
                return false
            }

            let other = ref function.code[.first + next.load]
            var bytes: u64
            if other.type != from.type or
               not .finder.findDistance(function, from, other, .first, .first + last, ref bytes) or
               bytes != i * sizeOf(from.type)
            {
                return false
            }

            start = Math.min(start, next.load)
        }

        let place = .finder.placeOf(function, places, from)
        for k in start until last where traitsOf(function.code[.first + k].op) & .Effect
        {
            // The loads wait for the last one.
            let inst = ref function.code[.first + k]
            if inst.op == .Branch
            {
                continue
            }

            if inst.op != .Store
            {
                return false
            }

            let other = .finder.placeOf(function, places, inst)
            if place.object == .Unknown or
               other.object == .Unknown or
               (place.object == other.object and place.number == other.number)
            {
                return false
            }
        }

        return .writes[from.a] == 1
    }

    // Finds the load of the block that gives the integer that becomes the float `value`.
    mtd narrowOf(function: *IrFunction, value: u32)->NarrowLoad
    {
        if .homes[value] == NoValue or .writes[value] != 1
        {
            return {}
        }

        let convert = .instOf(function, value)
        if (convert.op != .IntToFloatS and convert.op != .IntToFloatU) or
           convert.type != .F32 or
           .homes[convert.a] == NoValue or
           .writes[convert.a] != 1
        {
            return {}
        }

        var from     = convert.a
        var isSigned = convert.op == .IntToFloatS
        let extend   = .instOf(function, from)
        if extend.op == .ExtendS or extend.op == .ExtendU
        {
            // An integer of 32 bits that comes from fewer ones has the same number with a sign or not, unless it is negative.
            if extend.type != .I32 or
               (extend.op == .ExtendS and not isSigned) or
               .homes[extend.a] == NoValue or
               .writes[extend.a] != 1
            {
                return {}
            }

            from     = extend.a
            isSigned = extend.op == .ExtendS
        }

        let load = .instOf(function, from)
        let fits = load.type == .I8 or load.type == .I16 or (load.type == .I32 and isSigned)
        return load.op == .Load and fits ? NarrowLoad{.homes[from], isSigned} : {}
    }
}

// The new code.
private impl LanePacker
{
    mtd rebuild(function: *IrFunction, number, last: u32, results: [..] const u32)
    {
        .packed.clear()
        let position = function.code[.first + last].position
        for k in .count
        {
            if k == last
            {
                .writeNodes(function, position)
                for root in results
                {
                    for i in .width
                    {
                        let vector = .nodes[root].result
                        let detail = packedDetail(.Extract, .F32, false, cast(u8, i))
                        .packed.add(IrInst{op: .Packed, type: .F32, dst: .nodes[root].lanes[i], a: vector, b: vector, imm: vector, detail: detail, position: position})
                    }
                }

                for i in last where .isLate[i]
                {
                    .packed.add(function.code[.first + i])
                }
            }

            if not .isGone[k] and not .isLate[k]
            {
                .packed.add(function.code[.first + k])
            }
        }

        .replaceBlock(function, number, NoValue, number)
    }

    // Gives `packed` to block `number`, and puts `outside` at the end of block `before`. The other ones keep their code.
    mtd replaceBlock(function: *IrFunction, number, before, latch: u32)
    {
        .code.clear()
        .code.reserve(function.code.count + .packed.count + .outside.count)
        var cursor = 0_u32
        for ref block, i in function.blocks
        {
            let old = function.code.toSlice()[block.first until block.first + block.count]
            block.first = cast(u32, .code.count)
            if i == before
            {
                .code.add(old[until old.count - 1])
                .code.add(.outside.toSlice())
                .code.add(old[old.count - 1])
            }
            else
            {
                if number != latch and i >= number and i <= latch
                {
                    let start = cursor
                    while .packed[cursor].op != .Branch
                    {
                        cursor += 1
                    }

                    cursor += 1
                    .code.add(.packed.toSlice()[start until cursor])
                }
                else
                {
                    .code.add(i == number ? .packed.toSlice() : old)
                }
            }

            block.count = cast(u32, .code.count) - block.first
        }

        swap(ref function.code, ref .code)
        .countValues(function)
    }

    mtd writeNodes(function: *IrFunction, position: u32)
    {
        for ref node in .nodes where node.result == NoValue
        {
            switch node.kind
            {
            case .Turn:
                break

            case .Same:
                node.result = .nodes[node.operands[0]].result

            case .Shared:
                node.result = .spread(function, node.lanes[0], position)

            case .Row:
                let load = .instOf(function, node.lanes[0])
                node.result = .emit(function, IrInst{op: .Load, type: .V128, dst: NoValue, a: load.a, imm: load.imm, position: load.position})

            case .Apart where node.isNarrow:
                node.result = .widen(function, node.lanes, position)

            case .Apart:
                node.result = .gather(function, node.lanes, position)

            case .Mask:
                node.result = .writeMask(function, node)

            case .Work:
                node.result = .writeWork(function, node)
            }
        }
    }

    mtd writeWork(function: *IrFunction, node: *const LaneNode)->u32
    {
        let inst = deref .instOf(function, node.lanes[0])
        let a    = .nodes[node.operands[0]].result
        let b    = node.operands[1] != NoValue ? .nodes[node.operands[1]].result : a
        var next = IrInst{op: .Packed, type: .V128, dst: NoValue, a: a, b: b, imm: a, position: inst.position}
        switch inst.op
        {
        case .AddF:
            next.detail = packedDetail(.Add, .F32, false, roundedOf(ref inst))

        case .SubF:
            next.detail = packedDetail(.Sub, .F32, false, roundedOf(ref inst))

        case .MulF:
            next.detail = packedDetail(.Mul, .F32, false, roundedOf(ref inst))

        case .DivF:
            next.detail = packedDetail(.Div, .F32, false)

        case .SqrtF:
            next.detail = packedDetail(.Sqrt, .F32, false)

        case .FloorF:
            next.detail = packedDetail(.Floor, .F32, false)

        case .CeilF:
            next.detail = packedDetail(.Ceil, .F32, false)

        case .TruncF:
            next.detail = packedDetail(.Trunc, .F32, false)

        case .And:
            next.detail = packedDetail(.And, .I32, false)

        case .Or:
            next.detail = packedDetail(.Or, .I32, false)

        case .Xor:
            next.detail = packedDetail(.Xor, .I32, false)

        case .NegF:
            next.b      = .constant(function, 0x8000_0000, inst.position)
            next.detail = packedDetail(.Xor, .I32, false)

        case .Shl:
            let count = .constantOf(function, inst.b)
            next.b      = .emit(function, IrInst{op: .Const, type: .I64, dst: NoValue, imm: count!.imm & 31, position: inst.position})
            next.detail = packedDetail(.Shl, .I32, false)

        case .Select:
            let mask = ref .nodes[node.operands[2]]
            if .extremumOf(function, node)
            {
                // `a < b ? a : b`, or `b < a ? a : b`: both give the second operand to numbers that have no order.
                next.detail = packedDetail(mask.operands[0] == node.operands[0] ? .MinS : .MaxS, .F32, false)
                break
            }

            next.a      = mask.isInverted ? b : a
            next.b      = mask.isInverted ? a : b
            next.imm    = mask.result
            next.detail = packedDetail(.Select, inst.type == .F32 ? .F32 : .I32, false)

        default:

            // The operation changes its first factor into the sum, and can subtract the product or the other term.
            let addend = ref .nodes[node.operands[2]]
            let isLess = .isNegated(function, addend)
            next.a      = b
            next.b      = isLess ? .nodes[addend.operands[0]].result : addend.result
            next.detail = packedDetail(.MulAdd, .F32, false, isLess ? NegatedAddend : 0)
            for factor, i in [ref .nodes[node.operands[0]], ref .nodes[node.operands[1]]]
            {
                if not isLess and .isNegated(function, factor)
                {
                    let opposite = .nodes[factor.operands[0]].result
                    next.a      = i ? opposite : next.a
                    next.imm    = i ? next.imm : opposite
                    next.detail = packedDetail(.MulAdd, .F32, false, NegatedProduct)
                    break
                }
            }
        }

        return .emit(function, next)
    }

    mtd isNegated(function: *IrFunction, node: *const LaneNode)->bool
    {
        return node.kind == .Work and .instOf(function, node.lanes[0]).op == .NegF
    }

    mtd writeMask(function: *IrFunction, node: *const LaneNode)->u32
    {
        let inst = deref .instOf(function, node.lanes[0])
        let a    = .nodes[node.operands[0]].result
        let b    = .nodes[node.operands[1]].result
        var next = IrInst{op: .Packed, type: .V128, dst: NoValue, a: b, b: a, imm: b, position: inst.position}
        switch inst.op
        {
        case .Eq, .Ne:
            next.detail = packedDetail(.Eq, .I32, false)

        case .LtF:
            next.detail = packedDetail(.Gt, .F32, false)

        case .LeF:
            next.detail = packedDetail(.Ge, .F32, false)

        case .LeS, .LeU:

            // The opposite: `a > b`.
            next.a      = a
            next.b      = b
            next.imm    = a
            next.detail = packedDetail(.Gt, .I32, false)

        default:
            next.detail = packedDetail(.Gt, .I32, false)
        }

        return .emit(function, next)
    }

    func roundedOf(inst: *const IrInst)->u8 => isRounded(inst) ? RoundedLanes : 0

    // Returns a vector whose lanes all have the bits `bits`.
    mtd constant(function: *IrFunction, bits: u64, position: u32)->u32
    {
        return .emit(function, IrInst{op: .Const, type: .V128, dst: NoValue, imm: bits | bits << 32, position: position})
    }

    // Returns `value` as a lane: a float, or an integer of 32 bits.
    mtd laneOf(function: *IrFunction, value, position: u32)->u32
    {
        let type = function.values[value]
        return type == .F32 or type == .I32 ? value
               : .emit(function, IrInst{op: .ExtendU, type: .I32, dst: NoValue, a: value, position: position})
    }

    // Returns a vector whose every lane is `value`.
    mtd spread(function: *IrFunction, value: u32, position: u32)->u32
    {
        let known = .constantOf(function, value)
        if known
        {
            return .constant(function, known.imm & maskOf(known.type), position)
        }

        let lane = .laneOf(function, value, position)
        return .emit(function, IrInst{op: .Packed, type: .V128, dst: NoValue, a: lane, b: lane, imm: lane, detail: packedDetail(.Splat, function.values[lane], false), position: position})
    }

    // Returns a vector whose lanes are `lanes`.
    mtd gather(function: *IrFunction, lanes: [Lanes] u32, position: u32)->u32
    {
        var result  = .spread(function, lanes[0], position)
        let isTwice = .isTwice(lanes)
        for i in 1_u32 until isTwice ? 2_u32 : Lanes where lanes[i] != lanes[0]
        {
            let lane   = .laneOf(function, lanes[i], position)
            let detail = packedDetail(.Insert, function.values[lane], false, cast(u8, i))
            result = .emit(function, IrInst{op: .Packed, type: .V128, dst: NoValue, a: result, b: lane, imm: result, detail: detail, position: position})
        }

        // The low half again, for what reads it.
        return isTwice and .width == Lanes ? .emit(function, IrInst{op: .Packed, type: .V128, dst: NoValue, a: result, b: result, imm: result, detail: packedDetail(.UnpackLow, .I64, false), position: position}) : result
    }

    // Returns the vector of floats that the integers of a narrow row become.
    mtd widen(function: *IrFunction, lanes: [Lanes] u32, position: u32)->u32
    {
        let isTwice = .isTwice(lanes)
        let first   = .narrowOf(function, lanes[0])
        let load    = deref .instOf(function, function.code[.first + first.load].dst)
        let size    = sizeOf(load.type)
        let bytes   = size * (isTwice ? 2 : Lanes)
        var result: u32
        if bytes == 16
        {
            result = .emit(function, IrInst{op: .Load, type: .V128, dst: NoValue, a: load.a, imm: load.imm, position: load.position})
        }
        else
        {
            let type: IrType = bytes == 8 ? .I64 : bytes == 4 ? .I32 : .I16
            let whole        = .emit(function, IrInst{op: .Load, type: type, dst: NoValue, a: load.a, imm: load.imm, position: load.position})
            result = .change(function, whole, packedDetail(.Splat, type, false), position)
        }

        if size < 4
        {
            result = .change(function, result, packedDetail(first.isSigned ? .WidenS : .WidenU, .I32, false, cast(u8, 4 / size)), position)
        }

        result = .change(function, result, packedDetail(.IntToFloat, .I32, false), position)
        return isTwice and .width == Lanes ? .change(function, result, packedDetail(.UnpackLow, .I64, false), position) : result
    }

    // Returns the vector that an operation makes of `value` alone.
    mtd change(function: *IrFunction, value, detail, position: u32)->u32
    {
        return .emit(function, IrInst{op: .Packed, type: .V128, dst: NoValue, a: value, b: value, imm: value, detail: detail, position: position})
    }

    // Adds an instruction that computes a new value.
    mtd emit(function: *IrFunction, inst: IrInst)->u32
    {
        let value = function.addValue(inst.type)
        .packed.add(inst)
        .packed.backPtr().dst = value
        return value
    }
}

// Tells whether the turns of a loop of one block give several floats to each other.
private func hasTurns(function: *IrFunction, number: u32)->bool
{
    let last  = function.terminatorOf(number)
    let block = function.blocks[number]
    if last.op != .Branch or
       (last.a != number and last.b != number) or
       block.count < MinBlock or
       block.count > MaxBlock
    {
        return false
    }

    var copies = 0
    for ref inst in function.code[block.first until block.first + block.count] where inst.op == .Copy and inst.type == .F32
    {
        copies += 1
    }

    return copies >= 2
}

// The loops.
private impl LanePacker
{
    // Follow consecutive blocks that can only leave the loop through a trap.
    // The branches and stores keep their order. A later input may be read
    // earlier only when every iteration has room for it.
    mtd checkedLatch(function: *IrFunction, graph: *const FlowGraph, header: u32)->u32
    {
        let branch = function.terminatorOf(header)
        if branch.op != .Branch or branch.b != header + 1 or not isStop(function, branch.a)
        {
            return NoValue
        }

        let start  = function.blocks[header].first
        var n      = header
        var copies = 0
        for
        {
            let block = function.blocks[n]
            let last  = function.terminatorOf(n)
            if block.first + block.count - start > MaxBlock or last.op != .Branch
            {
                return NoValue
            }

            for at in block.first until block.first + block.count - 1
            {
                let inst = function.code[at]
                if inst.op == .Copy and inst.type == .F32
                {
                    copies += 1
                }
                else if inst.op != .Load and
                        inst.op != .Store and
                        traitsOf(inst.op) & (.LoadsMemory | .Effect | .Divides)
                {
                    return NoValue
                }
            }

            if last.a == header
            {
                return n > header and copies >= 2 and block.count >= 4 ? n : NoValue
            }

            if last.b != n + 1 or
               function.blocks[last.a].count != 1 or
               not isStop(function, last.a) or
               graph.predecessorsOf(last.b).count != 1 or
               function.blocks[last.b].first != block.first + block.count
            {
                return NoValue
            }

            n += 1
        }
    }

    mtd isLiteral(function: *IrFunction, value: u32, bits: u64)->bool
    {
        let at = .finder.homes[value]
        return at != NoValue and function.code[at].op == .Const and function.code[at].imm == bits
    }

    mtd canReadAhead(function: *IrFunction, places: [..] const KeptPlace, before, header, latch: u32)->bool
    {
        if not .isFound
        {
            .finder.prepare(function)
            .isFound = true
        }

        let entry = function.blocks[before]
        let end   = function.blocks[latch]
        let at    = end.first + end.count - 1
        let step  = function.code[at - 3]
        let copy  = function.code[at - 2]
        let test  = function.code[at - 1]
        if step.op != .Add or
           step.type != .I64 or
           not .isLiteral(function, step.b, 1) or
           copy.op != .Copy or
           copy.a != step.dst or
           step.a != copy.dst or
           .writes[copy.dst] != 2 or
           (test.op != .LtS and test.op != .LtU) or
           test.type != .I64 or
           test.a != step.dst or
           function.code[at].dst != test.dst
        {
            return false
        }

        let limit = .finder.homes[test.b]
        if limit == NoValue or function.code[limit].op != .Const
        {
            return false
        }

        let count = function.code[limit].imm
        if not count or count > Swag.U32.Max
        {
            return false
        }

        for i in entry.first until entry.first + entry.count
        {
            let init = function.code[i]
            if init.op == .Copy and init.dst == copy.dst and .isLiteral(function, init.a, 0)
            {
                for k in function.blocks[header + 1].first until at - 3
                {
                    let load = ref function.code[k]
                    if load.op == .Load and not .finder.staysInside(function, places, load, function.blocks[header].first, copy.dst, count)
                    {
                        return false
                    }
                }

                return true
            }
        }

        return false
    }

    // Makes vectors of the variables of a loop.
    mtd packTurns(function: *IrFunction, places: [..] const KeptPlace, graph: *const FlowGraph, number, latch: u32)->bool
    {
        const MaxPacks = 4

        let before = entryOf(function, graph, number, latch)
        if before == NoValue or latch != number and not .canReadAhead(function, places, before, number, latch)
        {
            return false
        }

        var isChanged = false
        for _ in MaxPacks
        {
            .first = function.blocks[number].first
            .count = function.blocks[latch].first + function.blocks[latch].count - .first
            .readBlock(function)
            .findTurns(function)
            let isPacked = .hasRecurrence(function) and .packBest(function, places, number, before, latch)
            if latch != number
            {
                reset(ref .homes, function.values.count, NoValue)
                return isPacked
            }

            if not isPacked
            {
                .leaveBlock(function, number)
                break
            }

            // The code has changed.
            reset(ref .homes, function.values.count, NoValue)

            isChanged = true
        }

        return isChanged
    }

    // Finds the numbers that a turn leaves to the next one.
    mtd findTurns(function: *IrFunction)
    {
        const MaxTurns = 64

        .turns.clear()
        for k in .count
        {
            let inst = ref function.code[.first + k]
            if inst.op != .Copy or
               inst.type != .F32 or
               .homes[inst.dst] != k or
               .homes[inst.a] == NoValue or
               .homes[inst.a] >= k or
               .writes[inst.a] != 1 or
               .turns.count == MaxTurns
            {
                continue
            }

            // The turn only reads what it found there, and writes it once.
            var isOther = false
            for i in .count where i != k
            {
                let reader = ref function.code[.first + i]
                isOther = isOther or reader.dst == inst.dst
                visitReads(function, reader)
                {
                    isOther = isOther or (i > k and deref operand == inst.dst)
                }
            }

            if not isOther
            {
                .turns.add(LaneTurn{variable: inst.dst, source: inst.a, copy: k})
            }
        }
    }

    // Tells whether a turn waits for the one before, for something else than a total that each turn only adds to.
    mtd hasRecurrence(function: *IrFunction)->bool
    {
        for ref turn in .turns
        {
            for k in .count
            {
                let inst    = ref function.code[.first + k]
                var isRead  = false
                let isTotal = k == .homes[turn.source] and
                              (inst.op == .AddF or
                               inst.op == .SubF and
                               inst.b != turn.variable or
                               inst.op == .MulAddF and
                               inst.a != turn.variable and
                               inst.b != turn.variable or
                               inst.op == .Select)
                visitReads(function, inst)
                {
                    isRead = isRead or deref operand == turn.variable
                }

                if isRead and not isTotal and not isComparison(inst)
                {
                    return true
                }
            }
        }

        return false
    }

    // Finds the variables that save the most work together, and puts them in vectors.
    mtd packBest(function: *IrFunction, places: [..] const KeptPlace, number, before, latch: u32)->bool
    {
        const MaxTries = 24
        let count = cast(u32, .turns.count)
        for width in [Lanes, Lanes / 2]
        {
            .width = width
            for first in count
            {
                var best  = MinGain - 1
                var step  = 0_u32
                var tries = 0
                for distance in 1_u32 until count where first + distance * (width - 1) < count and tries < MaxTries
                {
                    var isAlike = true
                    for i in 1_u32 until width
                    {
                        isAlike = isAlike and .shapeOf(first + i * distance) == .shapeOf(first)
                    }

                    if not isAlike
                    {
                        continue
                    }

                    tries += 1
                    let gain = .tryTurns(function, places, first, distance)
                    .forgetTaken()
                    if gain > best
                    {
                        best = gain
                        step = distance
                    }
                }

                if step
                {
                    discard .tryTurns(function, places, first, step)
                    .forgetTaken()
                    .rebuildTurns(function, number, before, latch)
                    return true
                }
            }
        }

        return false
    }

    mtd shapeOf(turn: u32)->u64 => .shapes[.homes[.turns[turn].source]]

    // Follows what the variables from `first` on, `distance` apart, are computed from, then what is computed from them.
    // Returns the operations that the vectors save, or the smallest number when they cannot be.
    mtd tryTurns(function: *IrFunction, places: [..] const KeptPlace, first, distance: u32)->s32
    {
        const Never = Swag.S32.Min

        var lanes: [Lanes] u32
        for i in Lanes
        {
            lanes[i] = .turns[first + i % .width * distance].variable
        }

        .nodes.clear()
        discard .addNode(LaneNode{kind: .Turn, lanes: lanes})
        if not .followTurns(function)
        {
            return Never
        }

        for k in .count where .grow(function, k)
        {
            if not .followTurns(function)
            {
                return Never
            }
        }

        let gain = .measureTurns(function)
        let last = .placeOfVectors()
        return gain >= MinGain and
               .findLate(function, places, 0, last) and
               .areReady(function, places, last) ? gain : Never
    }

    // Tells whether each value is a variable that the turns give to each other.
    mtd isTurn(lanes: [Lanes] u32)->bool
    {
        for lane in lanes where .turnOf(lane) == NoValue
        {
            return false
        }

        return true
    }

    mtd turnOf(value: u32)->u32
    {
        for ref turn, i in .turns where turn.variable == value
        {
            return cast(u32, i)
        }

        return NoValue
    }

    // Finds what each vector of variables becomes. Its operand can come after it.
    mtd followTurns(function: *IrFunction)->bool
    {
        var i = 0_u64
        while i < .nodes.count
        {
            if .nodes[i].kind == .Turn and .nodes[i].operands[0] == NoValue
            {
                var lanes: [Lanes] u32
                for k in Lanes
                {
                    lanes[k] = .turns[.turnOf(.nodes[i].lanes[k])].source
                }

                let source = .pack(function, lanes, 0)
                if source == NoValue or .nodes[source].kind != .Work
                {
                    return false
                }

                .nodes[i].operands[0] = source
            }

            i += 1
        }

        return true
    }

    // Adds the vector that instruction `k` starts, when it reads the first lane of another one and each other lane has
    // its own reader that does the same.
    mtd grow(function: *IrFunction, k: u32)->bool
    {
        let inst = ref function.code[.first + k]
        if not isLaneWork(inst) or inst.type != .F32 or .writes[inst.dst] != 1 or .isInWork(inst.dst)
        {
            return false
        }

        let count = .nodes.count
        for n in count where .nodes[n].kind == .Work and readsValue(inst, .nodes[n].lanes[0])
        {
            var lanes: [Lanes] u32 = NoValue
            lanes[0] = inst.dst
            for i in 1_u32 until Lanes
            {
                if i >= .width
                {
                    lanes[i] = lanes[i % .width]
                    continue
                }

                for m in .count where m != k and .shapes[m] == .shapes[k]
                {
                    let other = ref function.code[.first + m]
                    if lanes[i] == NoValue and
                       other.op == inst.op and
                       other.type == inst.type and
                       .writes[other.dst] == 1 and
                       readsValue(other, .nodes[n].lanes[i]) and
                       not .isInWork(other.dst)
                    {
                        lanes[i] = other.dst
                    }
                }
            }

            if lanes[1] == NoValue or lanes[2] == NoValue or lanes[3] == NoValue
            {
                continue
            }

            let node = .pack(function, lanes, 0)
            if node != NoValue and .nodes[node].kind == .Work
            {
                return true
            }

            .nodes.resize(count)
        }

        return false
    }

    func readsValue(inst: *const IrInst, value: u32)->bool
    {
        for i in operandCount(inst) where operandOf(inst, i) == value
        {
            return true
        }

        return false
    }

    mtd isInWork(value: u32)->bool
    {
        for ref node in .nodes where node.kind == .Work
        {
            for lane in node.lanes where lane == value
            {
                return true
            }
        }

        return false
    }

    // Tells whether the lanes are the same during the whole loop, so that a vector can be made of them before it.
    mtd isOutside(function: *IrFunction, node: *const LaneNode)->bool
    {
        if node.kind != .Apart and (node.kind != .Shared or .constantOf(function, node.lanes[0]) != null)
        {
            return false
        }

        for lane in node.lanes where .homes[lane] != NoValue
        {
            return false
        }

        return true
    }

    // Returns the operations that the vectors save, and tells which instructions they replace.
    mtd measureTurns(function: *IrFunction)->s32
    {
        const Never = Swag.S32.Min

        reset(ref .isGone, .count, false)
        var gain = 0_s32
        for ref node in .nodes
        {
            if not .isOutside(function, node)
            {
                gain -= .priceOf(function, node)
            }

            if node.kind != .Work and node.kind != .Same and node.kind != .Mask
            {
                continue
            }

            for lane in node.lanes where not .isGone[.homes[lane]]
            {
                gain += .remove(function, .homes[lane])
            }
        }

        // Nothing else reads some variables, and some numbers in memory.
        for ref node in .nodes where node.kind == .Turn or node.kind == .Row
        {
            for lane in node.lanes
            {
                let home = .homes[lane]
                if not .isGone[home] and .taken[lane] == .reads[lane] and not .isLeaf(lane)
                {
                    let saved = .remove(function, home)
                    gain += node.kind == .Row ? saved : 0
                }
            }
        }

        for ref node in .nodes where node.kind == .Work or node.kind == .Same or node.kind == .Mask
        {
            for i in .width where .taken[node.lanes[i]] != .reads[node.lanes[i]]
            {
                if node.kind != .Work
                {
                    return Never
                }

                gain -= i ? 1 : 0
            }
        }

        return gain
    }

    // Returns the first instruction before which every number that the vectors read is there.
    mtd placeOfVectors()->u32
    {
        var result = 0_u32
        for ref node in .nodes where node.kind == .Shared or node.kind == .Apart or node.kind == .Row
        {
            for lane in node.lanes where .homes[lane] != NoValue and .writes[lane] == 1
            {
                result = Math.max(result, .homes[lane] + 1)
            }
        }

        return result
    }

    mtd rebuildTurns(function: *IrFunction, number, before, latch: u32)
    {
        let last     = .placeOfVectors()
        let position = function.code[.first + last].position
        .packed.clear()
        for ref node in .nodes where node.kind == .Turn or .isOutside(function, node)
        {
            node.result = node.kind == .Shared ? .spread(function, node.lanes[0], position) : .gather(function, node.lanes, position)
            if node.kind == .Turn
            {
                node.result = .emit(function, IrInst{op: .Copy, type: .V128, dst: NoValue, a: node.result, position: position})
            }
        }

        swap(ref .outside, ref .packed)
        .packed.clear()
        for k in .count
        {
            if k == last
            {
                .writeNodes(function, position)
                .writeLanes(position)
                for i in last where .isLate[i]
                {
                    .packed.add(function.code[.first + i])
                }
            }

            if k == .count - 1
            {
                for ref node in .nodes where node.kind == .Turn
                {
                    .packed.add(IrInst{op: .Copy, type: .V128, dst: node.result, a: .nodes[node.operands[0]].result, position: position})
                }
            }

            if not .isGone[k] and not .isLate[k]
            {
                .packed.add(function.code[.first + k])
            }
        }

        .replaceBlock(function, number, before, latch)
    }

    // Takes out of the vectors what the rest of the code reads.
    mtd writeLanes(position: u32)
    {
        for ref node in .nodes where node.kind == .Work
        {
            for i in .width
            {
                let detail = packedDetail(.Extract, .F32, false, cast(u8, i))
                .packed.add(IrInst{op: .Packed, type: .F32, dst: node.lanes[i], a: node.result, b: node.result, imm: node.result, detail: detail, position: position})
            }
        }
    }
}

// Returns the only block outside of a loop that goes to its header, when it goes nowhere else, or `NoValue`.
func entryOf(function: *IrFunction, graph: *const FlowGraph, header: u32, back = NoValue)->u32
{
    var result = NoValue
    for from in graph.predecessorsOf(header) where from != header and from != back
    {
        if result != NoValue
        {
            return NoValue
        }

        result = from
    }

    return result != NoValue and function.terminatorOf(result).op == .Jump ? result : NoValue
}
