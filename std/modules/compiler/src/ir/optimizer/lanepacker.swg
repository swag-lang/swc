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
// What reads the results before the last one is ready waits for the vector. Nothing that touches memory moves over a
// store. Every number gets the same operations, in the same order.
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
        pairs:   Array!{[2] u32}     // Results that two lanes do not pay for alone
        code:    Array!{IrInst}
        packed:  Array!{IrInst}
    }
}

private const Lanes = 4_u32

private enum LaneKind: u8
{
    Shared     // Every lane is `lanes[0]`
    Apart      // Each lane is a value
    Row        // Consecutive numbers in memory
    Same       // The bits of operand 0
    Work       // The operation of the first lane
    Mask       // The same, for a comparison: every bit of a lane is set where it holds
}

private struct LaneNode
{
    kind:       LaneKind
    isInverted: bool     // `Mask`: every bit is set where it does not hold
    lanes:      [Lanes] u32
    operands:   [3] u32 = NoValue
    result:     u32     = NoValue
}

private const MinBlock = 16_u32     // Instructions of a block that is worth a look
private const MaxBlock = 2048_u32
private const MaxNodes = 96_u64
private const MaxReach = 192_u32     // Instructions between the first result and the last
private const MinGain  = 8_s32

impl LanePacker
{
    // Changes the blocks that can be, and tells whether there was one.
    mtd run(function: *IrFunction)->bool
    {
        var isCounted = false
        var isChanged = false
        for number in cast(u32, function.blocks.count) where hasWork(function, number)
        {
            if not isCounted
            {
                .countValues(function)
                isCounted = true
            }

            // Four results first: two of them would keep the others out.
            for width in [Lanes, Lanes / 2]
            {
                .width    = width
                isChanged = .packBlock(function, number) or isChanged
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
    for MaxSteps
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

    mtd packBlock(function: *IrFunction, number: u32)->bool
    {
        const MaxPacks = 16

        var isChanged = false
        .tried.clear()
        for MaxPacks
        {
            .first = function.blocks[number].first
            .count = function.blocks[number].count
            .readBlock(function)
            let isFound = .findPack(function, number)
            for at in .first until .first + function.blocks[number].count
            {
                let dst = function.code[at].dst
                if dst != NoValue
                {
                    .homes[dst] = NoValue
                }
            }

            if not isFound
            {
                break
            }

            isChanged = true
        }

        return isChanged
    }

    // Finds where the values of the block are computed, and the last operations of each instruction.
    mtd readBlock(function: *IrFunction)
    {
        const Depth = 3

        for k in .count
        {
            let dst = function.code[.first + k].dst
            if dst != NoValue
            {
                .homes[dst] = k
            }
        }

        reset(ref .shapes, .count, 0_u64)
        for Depth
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

    mtd findPack(function: *IrFunction, number: u32)->bool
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

            if .width == Lanes and not left and inst.op != .Select and .tryPack(function, number, roots)
            {
                return true
            }

            if .width == Lanes / 2 and
               left <= Lanes / 2 and
               .packPairs(function, number, [roots[2], roots[3]])
            {
                return true
            }

            .tried.add(shape)
        }

        return false
    }

    // Computes two results at once, alone or with two others that read the same values.
    mtd packPairs(function: *IrFunction, number: u32, pair: [2] u32)->bool
    {
        const MaxPairs = 6

        if .tryPack(function, number, [pair[0], pair[1], pair[0], pair[1]])
        {
            return true
        }

        for other in .pairs where other[0] != pair[1] and other[1] != pair[0] and other[1] - pair[0] < MaxReach
        {
            if .tryPack(function, number, [pair[0], pair[1], other[0], other[1]])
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

    mtd tryPack(function: *IrFunction, number: u32, roots: [Lanes] u32)->bool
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
                  .findLate(function, roots, last) and
                  .areReady(function, last)
        if isFound
        {
            .rebuild(function, number, last, results[until Lanes / .width])
        }

        for value in .touched
        {
            .taken[value] = 0
        }

        .touched.clear()
        return isFound
    }

    // Returns the node that holds the values `lanes`, or `NoValue`. The operands of a node come before it.
    mtd pack(function: *IrFunction, lanes: [Lanes] u32, depth: u32)->u32
    {
        const MaxDepth = 12_u32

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
        case .Same:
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
    // Finds what must wait for the vectors, which take the place of the last root. Tells whether it can.
    mtd findLate(function: *IrFunction, roots: [Lanes] u32, last: u32)->bool
    {
        reset(ref .isLate, .count, false)
        for k in Math.min(roots[0], roots[2]) until last where not .isGone[k]
        {
            let inst   = ref function.code[.first + k]
            var isLate = false
            visitReads(function, inst)
            {
                let home = .homes[deref operand]
                isLate = isLate or (home != NoValue and home < k and (.isLate[home] or .isRoot(roots, home)))
            }

            if not isLate
            {
                continue
            }

            // It moves over what comes before the last root.
            let traits = traitsOf(inst.op)
            if traits & (.Effect | .Divides | .LoadsMemory) or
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

    func isRoot(roots: [Lanes] u32, k: u32)->bool
    {
        for root in roots where root == k
        {
            return true
        }

        return false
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
    mtd areReady(function: *IrFunction, last: u32)->bool
    {
        for ref node in .nodes
        {
            if node.kind == .Work or node.kind == .Same or node.kind == .Mask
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
                    for k in home until last where traitsOf(function.code[.first + k].op) & .Effect
                    {
                        return false
                    }
                }
            }
        }

        return true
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

        // The other blocks keep their code.
        .code.clear()
        .code.reserve(function.code.count + .packed.count)
        for ref block, i in function.blocks
        {
            let old = deref block
            block.first = cast(u32, .code.count)
            .code.add(i == number ? .packed.toSlice() : function.code.toSlice()[old.first until old.first + old.count])
            block.count = cast(u32, .code.count) - block.first
        }

        swap(ref function.code, ref .code)
        .countValues(function)
    }

    mtd writeNodes(function: *IrFunction, position: u32)
    {
        for ref node in .nodes
        {
            switch node.kind
            {
            case .Same:
                node.result = .nodes[node.operands[0]].result

            case .Shared:
                node.result = .spread(function, node.lanes[0], position)

            case .Row:
                let load = .instOf(function, node.lanes[0])
                node.result = .emit(function, IrInst{op: .Load, type: .V128, dst: NoValue, a: load.a, imm: load.imm, position: load.position})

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

            // The operation changes its first factor into the sum.
            next.a      = b
            next.b      = .nodes[node.operands[2]].result
            next.detail = packedDetail(.MulAdd, .F32, false)
        }

        return .emit(function, next)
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

    // Adds an instruction that computes a new value.
    mtd emit(function: *IrFunction, inst: IrInst)->u32
    {
        let value = function.addValue(inst.type)
        .packed.add(inst)
        .packed.backPtr().dst = value
        return value
    }
}
