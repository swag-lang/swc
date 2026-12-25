#global internal

using Core

// Gives vectors to the totals that a loop adds side by side, when a division makes each of them wait.
//
// ```text
// for j:
//     s += c / f(i, j) * x[j]             t = t + [c, c] / [f(i, j), f(i + 1, j)] * [x[j], x[j]]
//     u += c / f(i + 1, j) * x[j]
// ```
//
// [[Compiler.LoopJammer]] writes such loops. A division of two numbers takes no longer than a division of one, so it
// is worth the instructions that bring the operands together. The other operations alone are not.
//
// Every number gets the same operations in the same order. Nothing that touches memory moves: what a load gives is
// an operand like another.
struct TotalPacker
{
    private
    {
        block:   u32             // The loop
        before:  u32             // The block that goes to it
        exit:    u32             // The one that follows it
        reads:   Array!{u32}     // Number of reads of each value
        writes:  Array!{u32}     // Number of instructions that write it
        at:      Array!{u32}     // The one of the loop, or `NoValue`
        copies:  Array!{u32}     // Instruction of the loop that copies it to a total, or `NoValue`
        roots:   Array!{u32}     // Instructions of the loop that add to a total
        nodes:   Array!{TotalNode}
        groups:  Array!{TotalGroup}
        isTaken: Array!{bool}     // The groups do the work of this instruction
        code:    Array!{IrInst}
    }
}

private const MostLanes = 4_u32

private enum TotalKind: u8
{
    Total      // What the lanes were before the turn
    Shared     // Every lane is `lanes[0]`
    Apart      // Each lane is a value of the loop
    Work       // The operation of the first lane
}

private struct TotalNode
{
    kind:     TotalKind
    lanes:    [MostLanes] u32
    operands: [3] u32
    result:   u32 = NoValue
}

// Holds the totals that become one vector.
private struct TotalGroup
{
    root:   u32     // Node of the new total
    old:    u32     // Node of the one before
    last:   u32     // Last instruction that writes a lane
    vector: u32
    sums:   [MostLanes] u32     // What the instructions write
    totals: [MostLanes] u32     // Where it is at the next turn
}

private const MostNodes = 64_u64

impl TotalPacker
{
    // Changes the loops that can be, and tells whether there was one. `graph` must know the loops.
    mtd run(function: *IrFunction, graph: *FlowGraph)->bool
    {
        var isChanged = false
        for ref loop, i in graph.loops where .findLoop(function, graph, loop.header, cast(u32, i))
        {
            if not isChanged
            {
                .count(function)
            }

            .findRoots(function)
            if .makeGroups(function)
            {
                .rebuild(function)
                .count(function)
                isChanged = true
            }
        }

        return isChanged
    }
}

// Analysis.
private impl TotalPacker
{
    // Finds a loop of one block with two divisions, one block before it and one after.
    mtd findLoop(function: *IrFunction, graph: *FlowGraph, block, loop: u32)->bool
    {
        let last = function.terminatorOf(block)
        if graph.loopOf[block] != loop or last.op != .Branch or (last.a == block) == (last.b == block)
        {
            return false
        }

        let sources = graph.predecessorsOf(block)
        .block = block
        .exit  = last.a == block ? last.b : last.a
        if sources.count != 2 or graph.predecessorsOf(.exit).count != 1
        {
            return false
        }

        .before = sources[0] == block ? sources[1] : sources[0]
        if .before > block or .before > .exit
        {
            return false
        }

        let range = function.blocks[block]
        var count = 0_u32
        for ref inst in function.code[range.first until range.first + range.count]
        {
            count += inst.op == .DivF or inst.op == .SqrtF ? 1 : 0
        }

        return count >= 2
    }

    mtd count(function: *IrFunction)
    {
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

    // Finds the sums `s = s + x` of the loop whose total nothing else of the loop reads. Their result can be copied to
    // the total after it.
    mtd findRoots(function: *IrFunction)
    {
        reset(ref .at, function.values.count, NoValue)
        reset(ref .copies, function.values.count, NoValue)
        .roots.clear()
        let range = function.blocks[.block]
        var twice: Array!{u32}
        for i in range.first until range.first + range.count
        {
            let inst = ref function.code[i]
            if writesValue(inst)
            {
                if .at[inst.dst] != NoValue
                {
                    twice.add(inst.dst)
                }

                .at[inst.dst] = i
                if inst.op == .Copy and .at[inst.a] != NoValue and .writes[inst.a] == 1
                {
                    .copies[inst.a] = i
                }
            }
        }

        for i in range.first until range.first + range.count
        {
            let inst = ref function.code[i]
            if .totalOperand(function, inst) == NoValue
            {
                continue
            }

            let total = .totalOf(function, inst.dst)
            if not twice.contains(total) and
               .readsIn(function, total) == 1 and
               (total == inst.dst or .readsIn(function, inst.dst) == 1)
            {
                .roots.add(i)
            }
        }
    }

    // Returns the variable that keeps `sum` until the next turn, which is often `sum`.
    mtd totalOf(function: *IrFunction, sum: u32)->u32 => .copies[sum] != NoValue ? function.code[.copies[sum]].dst : sum

    // Returns the operand of `inst` that is the total it adds to, or `NoValue`.
    mtd totalOperand(function: *IrFunction, inst: *const IrInst)->u32
    {
        if not writesValue(inst) or (inst.type != .F32 and inst.type != .F64)
        {
            return NoValue
        }

        let total = .totalOf(function, inst.dst)
        switch inst.op
        {
        case .AddF:    return inst.a == total ? 0_u32 : inst.b == total ? 1_u32 : NoValue
        case .SubF:    return inst.a == total ? 0_u32 : NoValue
        case .MulAddF: return cast(u32, inst.imm) == total ? 2_u32 : NoValue
        default:       return NoValue
        }
    }

    mtd readsIn(function: *IrFunction, value: u32)->u32
    {
        let range = function.blocks[.block]
        var count = 0_u32
        for i in range.first until range.first + range.count
        {
            visitReads(function, ref function.code[i])
            {
                count += deref operand == value ? 1 : 0
            }
        }

        return count
    }

    mtd makeGroups(function: *IrFunction)->bool
    {
        .nodes.clear()
        .groups.clear()
        reset(ref .isTaken, function.code.count, false)
        var i = 0_u32
        while i < .roots.count
        {
            let count = lanesOf(function.code[.roots[i]].type)
            if i + count <= .roots.count and .makeGroup(function, i, count)
            {
                i += count
                continue
            }

            i += 1
        }

        return not .groups.isEmpty()
    }

    mtd makeGroup(function: *IrFunction, start, count: u32)->bool
    {
        let first = cast(u32, .nodes.count)
        var group = TotalGroup{vector: NoValue}
        var lanes: [MostLanes] u32
        for k in count
        {
            group.last      = .roots[start + k]
            lanes[k]        = function.code[group.last].dst
            group.sums[k]   = lanes[k]
            group.totals[k] = .totalOf(function, lanes[k])
        }

        // The totals come first, so that no other node is made for them.
        group.old = first
        .nodes.add(TotalNode{kind: .Total, lanes: group.totals})
        if .isSameWork(function, lanes, count)
        {
            group.root = .addWork(function, lanes, count, 0)
        }
        else
        {
            group.root = NoValue
        }

        if group.root == NoValue or not .isWorthwhile(function, first)
        {
            .nodes.resize(first)
            return false
        }

        for k in count
        {
            .isTaken[.roots[start + k]] = true
            if group.sums[k] != group.totals[k]
            {
                .isTaken[.copies[group.sums[k]]] = true
            }
        }

        .groups.add(group)
        return true
    }

    // Tells whether enough of the work since node `first` is made of divisions.
    mtd isWorthwhile(function: *IrFunction, first: u32)->bool
    {
        var divisions = 0_u32
        var apart     = 0_u32
        for ref node in .nodes[first until .nodes.count]
        {
            let op = function.code[.at[node.lanes[0]] == NoValue ? 0_u32 : .at[node.lanes[0]]].op
            divisions += node.kind == .Work and (op == .DivF or op == .SqrtF) ? 1 : 0
            apart     += node.kind == .Apart ? 1 : 0
        }

        return divisions != 0 and apart <= 2 * divisions
    }

    // Tells whether the instructions that write `lanes` do the same operation.
    mtd isSameWork(function: *IrFunction, lanes: [MostLanes] u32, count: u32)->bool
    {
        for k in count where .at[lanes[k]] == NoValue
        {
            return false
        }

        let first = ref function.code[.at[lanes[0]]]
        for k in 1_u32 until count
        {
            let inst = ref function.code[.at[lanes[k]]]
            if inst.op != first.op or
               inst.type != first.type or
               .totalOperand(function, inst) != .totalOperand(function, first)
            {
                return false
            }
        }

        return true
    }

    // Returns the node that holds the values `lanes`, or `NoValue`.
    mtd pack(function: *IrFunction, lanes: [MostLanes] u32, count, depth: u32)->u32
    {
        const MostDepth = 12_u32

        for ref node, i in .nodes
        {
            var isSame = true
            for k in count
            {
                isSame = isSame and node.lanes[k] == lanes[k]
            }

            if isSame
            {
                return cast(u32, i)
            }
        }

        if depth > MostDepth or .nodes.count >= MostNodes
        {
            return NoValue
        }

        // A value that is written again could have another number where the vector is made.
        var isShared = true
        var isOnce   = true
        for k in count
        {
            let value = lanes[k]
            if .at[value] != NoValue and .writes[value] != 1
            {
                return NoValue
            }

            isShared = isShared and value == lanes[0]
            isOnce   = isOnce and .reads[value] == 1
        }

        if isShared
        {
            return .addNode(TotalNode{kind: .Shared, lanes: lanes})
        }

        if isOnce and .isSameWork(function, lanes, count)
        {
            let nodes = .nodes.count
            let work  = .addWork(function, lanes, count, depth)
            if work != NoValue
            {
                return work
            }

            .nodes.resize(nodes)
        }

        return .addNode(TotalNode{kind: .Apart, lanes: lanes})
    }

    mtd addWork(function: *IrFunction, lanes: [MostLanes] u32, count, depth: u32)->u32
    {
        var node  = TotalNode{kind: .Work, lanes: lanes, operands: [NoValue, NoValue, NoValue]}
        let first = ref function.code[.at[lanes[0]]]
        let own   = .totalOperand(function, first)
        var most: u32
        switch first.op
        {
        case .AddF, .SubF, .MulF, .DivF: most = 2
        case .SqrtF:   most = 1
        case .MulAddF: most = 3
        default:       return NoValue
        }

        for i in most
        {
            if i == own
            {
                // The totals of the group are its first node.
                node.operands[i] = .findTotals(.totalOf(function, lanes[0]))
                continue
            }

            var operands: [MostLanes] u32
            for k in count
            {
                let inst = ref function.code[.at[lanes[k]]]
                operands[k] = i == 0 ? inst.a : i == 1 ? inst.b : cast(u32, inst.imm)
            }

            node.operands[i] = .pack(function, operands, count, depth + 1)
            if node.operands[i] == NoValue
            {
                return NoValue
            }
        }

        return .addNode(node)
    }

    mtd findTotals(total: u32)->u32
    {
        for ref node, i in .nodes where node.kind == .Total and node.lanes[0] == total
        {
            return cast(u32, i)
        }

        return NoValue
    }

    mtd addNode(node: TotalNode)->u32
    {
        .nodes.add(node)
        return cast(u32, .nodes.count - 1)
    }
}

private func lanesOf(type: IrType)->u32 => 16 / cast(u32, sizeOf(type))

// The new code.
private impl TotalPacker
{
    mtd rebuild(function: *IrFunction)
    {
        .code.clear()
        .code.reserve(function.code.count + 64)
        for number in cast(u32, function.blocks.count)
        {
            let block = function.blocks[number]
            let first = cast(u32, .code.count)
            let end   = block.first + block.count
            if number == .exit
            {
                .writeTotals(function)
            }

            for i in block.first until end
            {
                if number == .before and i == end - 1
                {
                    .writeStart(function)
                }

                if number != .block or not .isTaken[i]
                {
                    .code.add(function.code[i])
                }

                for ref group in .groups where number == .block and group.last == i
                {
                    .writeWork(function, group)
                }
            }

            function.blocks[number] = IrBlock{first, cast(u32, .code.count) - first}
        }

        swap(ref function.code, ref .code)
    }

    // Brings the totals together before the loop.
    mtd writeStart(function: *IrFunction)
    {
        for ref group in .groups
        {
            let inst = function.code[group.last]
            let node = ref .nodes[group.old]
            group.vector = function.addValue(.V128)
            node.result  = group.vector
            let start = .gather(function, node.lanes, inst.type, inst.position)
            .code.add(IrInst{op: .Copy, type: .V128, dst: group.vector, a: start, position: inst.position})

            // So does what no turn changes.
            for i in group.old + 1 until group.root
            {
                let lanes = .nodes[i].lanes
                var isIn  = false
                for k in lanesOf(inst.type)
                {
                    isIn = isIn or .at[lanes[k]] != NoValue
                }

                if not isIn and .nodes[i].result == NoValue
                {
                    .nodes[i].result = .gather(function, lanes, inst.type, inst.position)
                }
            }
        }
    }

    // Gives the totals back after it.
    mtd writeTotals(function: *IrFunction)
    {
        for ref group in .groups
        {
            let inst = function.code[group.last]
            for k in lanesOf(inst.type)
            {
                let detail = packedDetail(.Extract, inst.type, false, cast(u8, k))
                .code.add(IrInst{op: .Packed, type: inst.type, dst: group.totals[k], a: group.vector, b: group.vector, imm: group.vector, detail: detail, position: inst.position})
                if group.sums[k] != group.totals[k]
                {
                    .code.add(IrInst{op: .Copy, type: inst.type, dst: group.sums[k], a: group.totals[k], position: inst.position})
                }
            }
        }
    }

    // Computes the vector of `group`. The operands of a node come before it.
    mtd writeWork(function: *IrFunction, group: *TotalGroup)
    {
        let type     = function.code[group.last].type
        let position = function.code[group.last].position
        for i in group.old + 1 to group.root
        {
            let node = ref .nodes[i]
            if node.result != NoValue
            {
                continue
            }

            switch node.kind
            {
            case .Total:
                break

            case .Shared:
                node.result = .spread(function, node.lanes[0], type, position)

            case .Apart:
                node.result = .gather(function, node.lanes, type, position)

            case .Work:
                let inst = function.code[.at[node.lanes[0]]]
                let a    = .nodes[node.operands[0]].result
                let b    = node.operands[1] != NoValue ? .nodes[node.operands[1]].result : a
                var next = IrInst{op: .Packed, type: .V128, dst: NoValue, a: a, b: b, imm: a, position: inst.position}
                switch inst.op
                {
                case .AddF:
                    next.detail = packedDetail(.Add, type, false)

                case .SubF:
                    next.detail = packedDetail(.Sub, type, false)

                case .MulF:
                    next.detail = packedDetail(.Mul, type, false)

                case .DivF:
                    next.detail = packedDetail(.Div, type, false)

                case .SqrtF:
                    next.detail = packedDetail(.Sqrt, type, false)

                default:

                    // The operation changes its first factor into the sum.
                    next.a      = b
                    next.b      = .nodes[node.operands[2]].result
                    next.detail = packedDetail(.MulAdd, type, false)
                }

                node.result = .emit(function, next)
            }
        }

        .code.add(IrInst{op: .Copy, type: .V128, dst: group.vector, a: .nodes[group.root].result, position: position})
    }

    // Returns a vector whose lanes are `values`.
    mtd gather(function: *IrFunction, values: [MostLanes] u32, type: IrType, position: u32)->u32
    {
        var result   = .spread(function, values[0], type, position)
        var isShared = true
        for k in 1_u32 until lanesOf(type)
        {
            isShared = isShared and values[k] == values[0]
        }

        if isShared
        {
            return result
        }

        for k in 1_u32 until lanesOf(type)
        {
            let detail = packedDetail(.Insert, type, false, cast(u8, k))
            result = .emit(function, IrInst{op: .Packed, type: .V128, dst: NoValue, a: result, b: values[k], imm: result, detail: detail, position: position})
        }

        return result
    }

    // Returns a vector whose every lane is `value`.
    mtd spread(function: *IrFunction, value: u32, type: IrType, position: u32)->u32
    {
        return .emit(function, IrInst{op: .Packed, type: .V128, dst: NoValue, a: value, b: value, imm: value, detail: packedDetail(.Splat, type, false), position: position})
    }

    // Adds an instruction that computes a new value.
    mtd emit(function: *IrFunction, inst: IrInst)->u32
    {
        let value = function.addValue(inst.type)
        .code.add(inst)
        .code.backPtr().dst = value
        return value
    }
}
