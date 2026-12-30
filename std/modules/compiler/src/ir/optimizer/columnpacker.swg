#global internal

using Core

// Gives vectors to the loops that compute four neighbor floats from numbers that are apart.
//
// ```text
// for each vector `v`:
//     v.x = m[0][0] * x + m[0][1] * y + m[0][2] * z + m[0][3] * w
//     v.y = m[1][0] * x + m[1][1] * y + ...         one vector for each column of `m`, loaded before the loop
// ```
//
// It starts from the stores of a loop of one block, and follows what they store as long as the four lanes do the
// same operation. A lane ends with a number that the four share, with consecutive ones, or with loads whose
// addresses the loop does not change. Those are read once, before the loop.
//
// That needs a loop that does not write what they read. The program compares the addresses, and keeps the loop as
// it was for when they are close. Each number gets the same operations as before.
struct ColumnPacker
{
    private
    {
        block:      u32     // The loop
        exit:       u32     // Block that follows it
        counter:    u32
        growth:     u32     // Instruction that writes the counter
        next:       u32     // Another value that gets its sum, or `NoValue`
        limit:      u32     // Value that the counter is compared to
        groups:     Array!{ColumnGroup}
        nodes:      Array!{ColumnNode}
        bases:      Array!{ColumnBase}
        firstStore: u32
        lastStore:  u32
        at:         Array!{u32}     // Instruction of the loop that writes each value, or `NoValue`
        names:      Array!{u32}     // New name of each value that the loop writes, or `NoValue`
        code:       Array!{IrInst}
        blocks:     Array!{IrBlock}
        position:   u32
    }
}

private const Lanes = 4_u32

// Holds four stores that write a vector.
private struct ColumnGroup
{
    first:  u32     // Position of one of them
    offset: u64     // Constant part of the lowest address
    node:   u32
    values: [Lanes] u32
}

private enum ColumnKind: u8
{
    Shared     // Every lane is `lanes[0]`
    Row        // Consecutive floats that the loop loads before it stores
    Column     // Loads that the loop does not change, read before it
    Work       // Instruction of the first lane
}

private struct ColumnNode
{
    kind:   ColumnKind
    lanes:  [Lanes] u32
    a:      u32 = NoValue
    b:      u32 = NoValue
    c:      u32 = NoValue
    result: u32 = NoValue
}

// Holds the bytes that the loop reads at an address that it does not change.
private struct ColumnBase
{
    value: u32
    low:   u64
    high:  u64
}

private const MaxGroups = 4_u64
private const MaxNodes  = 48_u64
private const MaxBases  = 2_u64
private const MaxOffset = 1_u64 << 30

impl ColumnPacker
{
    // Changes the loops that can be, and tells whether there was one. `graph` must know the loops.
    mtd run(function: *IrFunction, graph: *FlowGraph, indices: *IndexSimplifier)->bool
    {
        var isReady = false
        for ref loop, i in graph.loops
        {
            if not .findStores(function, graph, loop.header, cast(u32, i))
            {
                continue
            }

            if not isReady
            {
                indices.prepare(function, graph)
                isReady = true
            }

            if .findCounter(function, indices) and .checkLoads(function) and .packGroups(function)
            {
                .rebuild(function)
                return true
            }
        }

        return false
    }
}

// Analysis.
private impl ColumnPacker
{
    // Finds the stores of a loop of one block, which must all be parts of vectors.
    mtd findStores(function: *IrFunction, graph: *FlowGraph, block, loop: u32)->bool
    {
        let last = function.terminatorOf(block)
        if graph.loopOf[block] != loop or
           last.op != .Branch or
           last.a != block or
           last.b == block or
           graph.predecessorsOf(block).count != 2
        {
            return false
        }

        .block      = block
        .exit       = last.b
        .firstStore = NoValue
        .groups.clear()
        let range = function.blocks[block]
        var count = 0_u32
        for at in range.first until range.first + range.count - 1
        {
            let inst = ref function.code[at]
            if inst.op != .Store
            {
                if inst.op != .Load and
                   inst.op != .Nop and
                   (traitsOf(inst.op) & (IrTraits.Effect | IrTraits.LoadsMemory) or isOptional(inst))
                {
                    return false
                }

                continue
            }

            if inst.type != .F32 or inst.imm > MaxOffset or inst.imm % 4
            {
                return false
            }

            .firstStore = Swag.min(.firstStore, at)
            .lastStore  = at
            count       += 1
        }

        return count != 0 and count % Lanes == 0 and count / Lanes <= MaxGroups and .groupStores(function)
    }

    mtd groupStores(function: *IrFunction)->bool
    {
        let address = function.code[.firstStore].a
        var lowest  = Swag.U64.Max
        for at in .firstStore to .lastStore where function.code[at].op == .Store
        {
            lowest = Swag.min(lowest, function.code[at].imm)
        }

        for at in .firstStore to .lastStore
        {
            let inst = ref function.code[at]
            if inst.op != .Store
            {
                continue
            }

            // Two stores at one place would have an order.
            let start = lowest + (inst.imm - lowest) / (Lanes * 4) * (Lanes * 4)
            let lane  = cast(u32, inst.imm - start) / 4
            var index = Swag.U64.Max
            for ref group, i in .groups where group.offset == start
            {
                index = i
            }

            if inst.a != address
            {
                return false
            }

            if index == Swag.U64.Max
            {
                index = .groups.count
                .groups.add(ColumnGroup{at, start, NoValue, [NoValue, NoValue, NoValue, NoValue]})
            }

            if .groups[index].values[lane] != NoValue
            {
                return false
            }

            .groups[index].values[lane] = inst.b
        }

        for ref group in .groups
        {
            for value in group.values where value == NoValue
            {
                return false
            }
        }

        return true
    }

    // Finds what makes the address of the stores grow, and checks that nothing of the loop is read after it.
    mtd findCounter(function: *IrFunction, indices: *IndexSimplifier)->bool
    {
        reset(ref .at, function.values.count, NoValue)
        .counter = NoValue
        let range = function.blocks[.block]
        for at in range.first until range.first + range.count - 1
        {
            let inst = ref function.code[at]
            if not writesValue(inst)
            {
                continue
            }

            .at[inst.dst] = at
            if indices.definitions!.isVariable[inst.dst]
            {
                // The counter is the only variable.
                if .counter != NoValue
                {
                    return false
                }

                .counter = inst.dst
                .growth  = at
            }
        }

        if .counter == NoValue
        {
            return false
        }

        // After the loop, the sum that the counter gets is the same as the counter.
        var sum = ref function.code[.growth]
        .next = NoValue
        if sum.op == .Copy
        {
            .next = sum.a
            sum   = indices.definitions!.instructionOf(function, sum.a) orelse sum
        }

        for ref block, i in function.blocks where i != .block
        {
            for at in block.first until block.first + block.count
            {
                var isGood = true
                visitReads(function, ref function.code[at])
                {
                    isGood = isGood and
                             (.at[deref operand] == NoValue or
                              deref operand == .counter or
                              deref operand == .next)
                }

                if not isGood
                {
                    return false
                }
            }
        }

        var step: u64
        let last = function.terminatorOf(.block)
        let test = indices.definitions!.instructionOf(function, last.dst)
        if sum.op != .Add or
           sum.a != .counter or
           .growth < .lastStore or
           not indices.isConstant(function, sum.b, ref step) or
           not step or
           step > MaxOffset or
           not test or
           (test.op != .LtU and test.op != .LtS and test.op != .Ne) or
           (test.a != .counter and test.a != sum.dst) or
           .at[test.b] != NoValue
        {
            return false
        }

        .limit    = test.b
        .position = test.position

        // The address only grows.
        let address = function.code[.firstStore].a
        return .at[address] != NoValue and .isGrowing(function, indices, address, 0)
    }

    // Tells whether `value` is a sum of what the loop does not change and of positive multiples of the counter.
    mtd isGrowing(function: *IrFunction, indices: *IndexSimplifier, value, depth: u32)->bool
    {
        const MaxDepth = 6_u32

        if .at[value] == NoValue or (value == .counter and function.values[value] == .I64)
        {
            return true
        }

        if depth > MaxDepth or value == .counter
        {
            return false
        }

        var bits: u64
        let inst = ref function.code[.at[value]]
        if inst.type != .I64
        {
            return false
        }

        switch inst.op
        {
        case .Copy:
            return .isGrowing(function, indices, inst.a, depth + 1)

        case .Add:
            return .isGrowing(function, indices, inst.a, depth + 1) and .isGrowing(function, indices, inst.b, depth + 1)

        case .Shl, .Mul:
            return indices.isConstant(function, inst.b, ref bits) and
                   bits != 0 and
                   bits < (inst.op == .Shl ? 32_u64 : MaxOffset) and
                   .isGrowing(function, indices, inst.a, depth + 1)

        default:
            return false
        }
    }

    // After the first store, the loop can only load from addresses that it does not change.
    mtd checkLoads(function: *IrFunction)->bool
    {
        .bases.clear()
        let range = function.blocks[.block]
        for at in range.first until range.first + range.count
        {
            let inst = ref function.code[at]
            if inst.op != .Load
            {
                continue
            }

            if .at[inst.a] != NoValue
            {
                if at > .firstStore
                {
                    return false
                }

                continue
            }

            let end = inst.imm + sizeOf(inst.type)
            if inst.imm > MaxOffset
            {
                return false
            }

            var isKnown = false
            for ref base in .bases where base.value == inst.a
            {
                base.low  = Swag.min(base.low, inst.imm)
                base.high = Swag.max(base.high, end)
                isKnown   = true
            }

            if not isKnown
            {
                .bases.add(ColumnBase{inst.a, inst.imm, end})
            }
        }

        return .bases.count != 0 and .bases.count <= MaxBases
    }

    mtd packGroups(function: *IrFunction)->bool
    {
        .nodes.clear()
        for ref group in .groups
        {
            group.node = .pack(function, group.values, 0)
            if group.node == NoValue
            {
                return false
            }
        }

        // The vectors that are only loaded and stored are the work of other passes.
        var work    = 0_u32
        var columns = 0_u32
        for ref node in .nodes
        {
            work    += node.kind == .Work ? 1 : 0
            columns += node.kind == .Column ? 1 : 0
        }

        return columns != 0 and work >= 2 * cast(u32, .groups.count)
    }

    // Finds the vector that holds the values `lanes`, and returns its node or `NoValue`.
    mtd pack(function: *IrFunction, lanes: [Lanes] u32, depth: u32)->u32
    {
        const MaxDepth = 16_u32

        for ref node, i in .nodes
        {
            if node.lanes[0] == lanes[0] and
               node.lanes[1] == lanes[1] and
               node.lanes[2] == lanes[2] and
               node.lanes[3] == lanes[3]
            {
                return cast(u32, i)
            }
        }

        if depth > MaxDepth or .nodes.count >= MaxNodes
        {
            return NoValue
        }

        if lanes[0] == lanes[1] and lanes[0] == lanes[2] and lanes[0] == lanes[3]
        {
            return .addNode(ColumnNode{kind: .Shared, lanes: lanes})
        }

        for value in lanes where .at[value] == NoValue or value == .counter
        {
            return NoValue
        }

        let first = function.code[.at[lanes[0]]]
        if first.type != .F32
        {
            return NoValue
        }

        for value in lanes where function.code[.at[value]].op != first.op or function.code[.at[value]].type != first.type
        {
            return NoValue
        }

        if first.op == .Load
        {
            return .packLoads(function, lanes)
        }

        var node = ColumnNode{kind: .Work, lanes: lanes}
        switch first.op
        {
        case .AddF, .SubF, .MulF, .DivF, .MulAddF:
            node.a = .pack(function, .operandsOf(function, lanes, 0), depth + 1)
            if node.a == NoValue
            {
                return NoValue
            }

            node.b = .pack(function, .operandsOf(function, lanes, 1), depth + 1)
            if node.b == NoValue
            {
                return NoValue
            }

            if first.op == .MulAddF
            {
                node.c = .pack(function, .operandsOf(function, lanes, 2), depth + 1)
                if node.c == NoValue
                {
                    return NoValue
                }
            }

        default:
            return NoValue
        }

        return .addNode(node)
    }

    mtd operandsOf(function: *IrFunction, lanes: [Lanes] u32, operand: u32)->[Lanes] u32
    {
        var result: [Lanes] u32
        for k in Lanes
        {
            let inst = ref function.code[.at[lanes[k]]]
            result[k] = operand == 0 ? inst.a : operand == 1 ? inst.b : cast(u32, inst.imm)
        }

        return result
    }

    mtd packLoads(function: *IrFunction, lanes: [Lanes] u32)->u32
    {
        var fixed = 0_u32
        var isRow = true
        let first = ref function.code[.at[lanes[0]]]
        for k in Lanes
        {
            let inst = ref function.code[.at[lanes[k]]]
            fixed += .at[inst.a] == NoValue ? 1 : 0
            isRow = isRow and inst.a == first.a and inst.imm == first.imm + 4 * k
        }

        if fixed == Lanes
        {
            return .addNode(ColumnNode{kind: .Column, lanes: lanes})
        }

        return isRow ? .addNode(ColumnNode{kind: .Row, lanes: lanes}) : NoValue
    }

    mtd addNode(node: ColumnNode)->u32
    {
        .nodes.add(node)
        return cast(u32, .nodes.count - 1)
    }
}

// The new code.
private impl ColumnPacker
{
    // Writes the test, what the loop needs and the new loop before the old one.
    mtd rebuild(function: *IrFunction)
    {
        const Added = 3_u32

        reset(ref .names, function.values.count, NoValue)
        .code.clear()
        .blocks.clear()
        for i in cast(u32, function.blocks.count)
        {
            if i == .block
            {
                .writeTest(function, i, i + Added)
                .writeSetup(function, i + 2)
                .writeLoop(function, i + 2, .exit > i ? .exit + Added : .exit)
            }

            let old   = function.blocks[i]
            let first = cast(u32, .code.count)
            .code.add(function.code[old.first until old.first + old.count])
            .blocks.add(IrBlock{first, old.count})
            for ref inst in .code[first until .code.count] where .next != NoValue and i != .block
            {
                visitReads(function, inst)
                {
                    deref operand = deref operand == .next ? .counter : deref operand
                }
            }

            let last = .code.backPtr()
            if last.op == .Jump or last.op == .Branch
            {
                last.a = .targetOf(i, last.a, Added)
            }

            if last.op == .Branch
            {
                last.b = .targetOf(i, last.b, Added)
            }
        }

        swap(ref function.code, ref .code)
        swap(ref function.blocks, ref .blocks)
    }

    // Returns the new index of `target`, a block that the old block `from` goes to.
    mtd targetOf(from, target, added: u32)->u32
    {
        return target < .block or (target == .block and from != .block) ? target : target + added
    }

    // Goes to the old loop when it can write what it reads, or makes few turns.
    mtd writeTest(function: *IrFunction, place, old: u32)
    {
        const MinSize = 128_u64

        let first   = cast(u32, .code.count)
        let address = function.code[.firstStore].a
        let start   = .addressAt(function, address, .counter)
        let end     = .addressAt(function, address, .limit)
        var low     = Swag.U64.Max
        var high    = 0_u64
        for ref group in .groups
        {
            low  = Swag.min(low, group.offset)
            high = Swag.max(high, group.offset + Lanes * 4)
        }

        var truth = .compute(function, .LeU, .add(function, start, MinSize), end)
        for ref base in .bases
        {
            let before = .compute(function, .LeU, .add(function, base.value, base.high), .add(function, start, low))
            let after  = .compute(function, .LeU, .add(function, end, high), .add(function, base.value, base.low))
            let apart  = .emit(function, IrInst{op: .Or, type: .I8, dst: NoValue, a: before, b: after, position: .position})
            truth = .emit(function, IrInst{op: .And, type: .I8, dst: NoValue, a: truth, b: apart, position: .position})
        }

        .code.add(IrInst{op: .Branch, dst: truth, a: place + 1, b: old, position: .position})
        .blocks.add(IrBlock{first, cast(u32, .code.count) - first})
    }

    // Computes what `value` is when the counter is `counter`.
    mtd addressAt(function: *IrFunction, value, counter: u32)->u32
    {
        if value == .counter
        {
            return counter
        }

        if .at[value] == NoValue
        {
            return value
        }

        var inst = function.code[.at[value]]
        inst.a = .addressAt(function, inst.a, counter)
        if inst.op == .Add
        {
            inst.b = .addressAt(function, inst.b, counter)
        }

        return .emit(function, inst)
    }

    // Loads the columns and spreads the numbers that the loop does not change.
    mtd writeSetup(function: *IrFunction, loop: u32)
    {
        let first = cast(u32, .code.count)
        for ref node in .nodes
        {
            if node.kind == .Shared and .at[node.lanes[0]] == NoValue
            {
                node.result = .spread(function, node.lanes[0])
            }

            if node.kind != .Column
            {
                continue
            }

            let load  = function.code[.at[node.lanes[0]]]
            var isRow = true
            for k in Lanes
            {
                let inst = ref function.code[.at[node.lanes[k]]]
                isRow = isRow and inst.a == load.a and inst.imm == load.imm + 4 * k
            }

            if isRow
            {
                node.result = .emit(function, IrInst{op: .Load, type: .V128, dst: NoValue, a: load.a, imm: load.imm, position: .position})
                continue
            }

            for k in Lanes
            {
                var inst = function.code[.at[node.lanes[k]]]
                let lane = .emit(function, inst)
                if k == 0
                {
                    node.result = .spread(function, lane)
                    continue
                }

                let detail = packedDetail(.Insert, .F32, false, cast(u8, k))
                node.result = .emit(function, IrInst{op: .Packed, type: .V128, dst: NoValue, a: node.result, b: lane, imm: node.result, detail: detail, position: .position})
            }
        }

        .code.add(IrInst{op: .Jump, dst: NoValue, a: loop, position: .position})
        .blocks.add(IrBlock{first, cast(u32, .code.count) - first})
    }

    mtd writeLoop(function: *IrFunction, place, exit: u32)
    {
        let first = cast(u32, .code.count)
        let range = function.blocks[.block]
        for at in range.first until range.first + range.count
        {
            var inst = function.code[at]
            if inst.op == .Store
            {
                if at == .lastStore
                {
                    .writeVectors(function)
                }

                continue
            }

            visitReads(function, ref inst)
            {
                deref operand = .nameOf(function, deref operand)
            }

            if writesValue(ref inst)
            {
                inst.dst = .nameOf(function, inst.dst)
            }

            .code.add(inst)
        }

        let last = .code.backPtr()
        last.a = place
        last.b = exit
        .blocks.add(IrBlock{first, cast(u32, .code.count) - first})
    }

    // Computes the vectors, whose operands come before them, and stores them.
    mtd writeVectors(function: *IrFunction)
    {
        for ref node in .nodes
        {
            switch node.kind
            {
            case .Shared:
                if node.result == NoValue
                {
                    node.result = .spread(function, .nameOf(function, node.lanes[0]))
                }

            case .Row:
                let load = function.code[.at[node.lanes[0]]]
                node.result = .emit(function, IrInst{op: .Load, type: .V128, dst: NoValue, a: .nameOf(function, load.a), imm: load.imm, position: load.position})

            case .Column:
                break

            case .Work:
                let inst = function.code[.at[node.lanes[0]]]
                let a    = .nodes[node.a].result
                let b    = .nodes[node.b].result
                var next = IrInst{op: .Packed, type: .V128, dst: NoValue, a: a, b: b, imm: a, position: inst.position}
                switch inst.op
                {
                case .AddF:
                    next.detail = packedDetail(.Add, .F32, false)

                case .SubF:
                    next.detail = packedDetail(.Sub, .F32, false)

                case .MulF:
                    next.detail = packedDetail(.Mul, .F32, false)

                case .DivF:
                    next.detail = packedDetail(.Div, .F32, false)

                default:

                    // The operation changes its first factor into the sum.
                    next.a      = b
                    next.b      = .nodes[node.c].result
                    next.detail = packedDetail(.MulAdd, .F32, false)
                }

                node.result = .emit(function, next)
            }
        }

        for ref group in .groups
        {
            let store = function.code[group.first]
            .code.add(IrInst{op: .Store, type: .V128, dst: NoValue, a: .nameOf(function, store.a), b: .nodes[group.node].result, imm: group.offset, position: store.position})
        }
    }

    // Returns a vector whose four lanes are `value`.
    mtd spread(function: *IrFunction, value: u32)->u32
    {
        return .emit(function, IrInst{op: .Packed, type: .V128, dst: NoValue, a: value, b: value, imm: value, detail: packedDetail(.Splat, .F32, false), position: .position})
    }

    // Returns the name of `value` in the new loop.
    mtd nameOf(function: *IrFunction, value: u32)->u32
    {
        if value >= .at.count or .at[value] == NoValue or value == .counter
        {
            return value
        }

        if .names[value] == NoValue
        {
            .names[value] = function.addValue(function.values[value])
        }

        return .names[value]
    }

    // Adds an instruction that computes a new value.
    mtd emit(function: *IrFunction, inst: IrInst)->u32
    {
        let value = function.addValue(traitsOf(inst.op) & .Compares ? .I8 : inst.type)
        .code.add(inst)
        .code.backPtr().dst = value
        return value
    }

    mtd compute(function: *IrFunction, op: IrOp, a, b: u32)->u32
    {
        return .emit(function, IrInst{op: op, type: .I64, dst: NoValue, a: a, b: b, position: .position})
    }

    mtd add(function: *IrFunction, value: u32, distance: u64)->u32
    {
        if not distance
        {
            return value
        }

        let bits = .emit(function, IrInst{op: .Const, type: .I64, dst: NoValue, imm: distance, position: .position})
        return .compute(function, .Add, value, bits)
    }
}
