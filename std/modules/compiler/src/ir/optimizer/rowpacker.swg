#global internal

using Core

// Gives vectors to a block that does the same integer work on the four columns of a table.
//
// ```text
// a0 += b0, a1 += b1, a2 += b2, a3 += b3          a += b
// d0 = turn(d0 ^ a0), ...                         d = turn(d ^ a)
// ...                                             ...
// a0 += b1, a1 += b2, a2 += b3, a3 += b0          a += [b1, b2, b3, b0]
// ```
//
// Ciphers and checksums mix their state that way: along the columns, then along the diagonals, which are the columns once
// the lanes of each row have turned. Four instructions make a vector when they do the same thing to numbers that are in the
// same vectors already. The first ones come from memory: four neighbor numbers are a row.
//
// All the accesses of the block must be such rows, and nothing else in the block may touch memory. The rows are read first
// and written last, so nothing changes in between.
struct RowPacker
{
    private
    {
        first:   u32     // The block
        count:   u32
        homes:   Array!{u32}     // Instruction of the block that writes each value, or `NoValue`
        reads:   Array!{u32}     // Number of reads of each value
        writes:  Array!{u32}     // Number of instructions that write it
        depths:  Array!{u32}     // Operations before each instruction, or zero for one that cannot be in a vector
        shapes:  Array!{u64}     // What each instruction computes, whatever the column
        order:   Array!{u32}     // Those of the block that can be in a vector, by depth
        rowOf:   Array!{u32}     // Vector that holds the result of each instruction, or `NoValue`
        laneOf:  Array!{u32}     // Its lane
        known:   Array!{u32}     // Reads of each value that the vectors take care of, then the stores that are done
        rows:    Array!{Row}
        turned:  Array!{TurnedRow}
        packed:  Array!{IrInst}
        outside: Array!{IrInst}     // What goes before the loop
        code:    Array!{IrInst}
        base:    u32         // Address of all the rows in memory that are written
        masks:   [3] u32     // Bytes that turn the bits of lanes by 8, 16 and 24, or `NoValue`
    }
}

private const Lanes = 4_u32

private struct Row
{
    lanes:  [Lanes] u32     // Instructions
    result: u32 = NoValue
    isTurn: bool     // Shifts that only a turn of the bits reads
    bits:   u32      // This one turns those of row `source` left by that many
    source: u32
}

// Holds a vector whose lanes come in another order.
private struct TurnedRow
{
    row:    u32
    turn:   u32
    result: u32
}

impl RowPacker
{
    // Changes the blocks that can be, and tells whether there was one. `graph` must know the loops.
    mtd run(function: *IrFunction, graph: *const FlowGraph)->bool
    {
        // Reading rows that something else has just written takes a while, which many turns or much work make up for.
        const LeastInLoop = 32_u32
        const LeastAlone  = 96_u32
        var isCounted = false
        var isChanged = false
        for number in graph.order
        {
            let last   = function.terminatorOf(number)
            let isLoop = last.op == .Branch and (last.a == number or last.b == number)
            if not hasRows(function, number, isLoop ? LeastInLoop : LeastAlone)
            {
                continue
            }

            if not isCounted
            {
                .countValues(function)
                isCounted = true
            }

            if .packBlock(function, number, isLoop ? entryOf(function, graph, number) : NoValue)
            {
                isChanged = true
                .countValues(function)
            }
        }

        return isChanged
    }
}

// Tells whether a block computes enough integers in the same way, and touches memory only by rows of them.
private func hasRows(function: *IrFunction, number, least: u32)->bool
{
    const Most = 1024

    let block = function.blocks[number]
    var loads, stores, work: u32
    if block.count < least or block.count > Most
    {
        return false
    }

    for ref inst in function.code.toSlice()[block.first until block.first + block.count]
    {
        if inst.op == .Load or inst.op == .Store
        {
            if inst.type != .I32
            {
                return false
            }

            loads  += inst.op == .Load ? 1_u32 : 0
            stores += inst.op == .Store ? 1_u32 : 0
        }
        else if traitsOf(inst) & (.LoadsMemory | .Effect | .Divides) and not (traitsOf(inst) & .Ends)
        {
            return false
        }

        work += isRowWork(inst) ? 1_u32 : 0
    }

    return work >= least and
           loads >= Lanes and
           stores >= Lanes and
           loads % Lanes == 0 and
           stores % Lanes == 0
}

// Tells whether four lanes can do the work of `inst` at once.
private func isRowWork(inst: *const IrInst)->bool
{
    if inst.type != .I32
    {
        return false
    }

    switch inst.op
    {
    case .Add, .Sub, .Mul, .And, .Or, .Xor, .Shl, .ShrU, .ShrS: return true
    default: return false
    }
}

private func isShift(op: IrOp)->bool => op == .Shl or op == .ShrU or op == .ShrS

// The search.
private impl RowPacker
{
    mtd countValues(function: *IrFunction)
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

    #[Swag.Inline]
    mtd inst(function: *IrFunction, k: u32)->*IrInst => ref function.code[.first + k]

    mtd packBlock(function: *IrFunction, number, before: u32)->bool
    {
        .first = function.blocks[number].first
        .count = function.blocks[number].count
        reset(ref .homes, function.values.count, NoValue)
        for k in .count
        {
            let dst = .inst(function, k).dst
            if dst != NoValue and writesValue(.inst(function, k))
            {
                .homes[dst] = k
            }
        }

        var isPacked = .findMemory(function) and .findRows(function) and .isWhole(function)
        if isPacked
        {
            .findRotations(function)
            isPacked = .rebuild(function, number, before)
        }

        return isPacked
    }

    // Makes rows of the loads, and checks that the stores are rows too, which no load of the block reads back.
    mtd findMemory(function: *IrFunction)->bool
    {
        reset(ref .rowOf, .count, NoValue)
        reset(ref .laneOf, .count, 0_u32)
        .rows.clear()
        .base = NoValue
        var hasStore: bool
        for k in .count
        {
            let inst = .inst(function, k)
            if inst.op != .Load and inst.op != .Store
            {
                continue
            }

            if .homes[inst.a] != NoValue or
               not .isKnownAt(inst.op == .Store ? inst.b : inst.a, k) or
               (inst.op == .Load and .writes[inst.dst] != 1)
            {
                return false
            }

            if inst.op == .Store
            {
                if .base != NoValue and .base != inst.a
                {
                    return false
                }

                .base    = inst.a
                hasStore = true
            }
            else if hasStore and (inst.a != .base or .isStored(function, inst.imm, k))
            {
                return false
            }
        }

        // Four neighbors, from the lowest one.
        for k in .count where .inst(function, k).op == .Load and .rowOf[k] == NoValue
        {
            var row = Row{}
            if not .findNeighbors(function, k, .Load, ref row)
            {
                return false
            }

            .addRow(row)
        }

        return true
    }

    // Tells whether `value` does not come from the previous turn when instruction `k` reads it.
    mtd isKnownAt(value, k: u32)->bool => .homes[value] == NoValue or .homes[value] < k

    mtd addRow(row: Row)
    {
        for i in Lanes
        {
            .rowOf[row.lanes[i]]  = cast(u32, .rows.count)
            .laneOf[row.lanes[i]] = i
        }

        .rows.add(row)
    }

    // Tells whether a store before instruction `last` writes some of the four bytes at `offset`.
    mtd isStored(function: *IrFunction, offset: u64, last: u32)->bool
    {
        for k in last
        {
            let inst     = .inst(function, k)
            let distance = offset - #wrap inst.imm + #wrap 3
            if inst.op == .Store and distance <= 6
            {
                return true
            }
        }

        return false
    }

    // Finds the row of access `k`: the numbers at the same address are cut in fours, from the lowest one.
    mtd findNeighbors(function: *IrFunction, k: u32, op: IrOp, row: *Row)->bool
    {
        let access = .inst(function, k)
        var least  = access.imm
        for i in .count
        {
            let other = .inst(function, i)
            if other.op == op and other.a == access.a
            {
                least = Math.min(least, other.imm)
            }
        }

        let start = least + (access.imm - least) / 16 * 16
        for lane in Lanes
        {
            var found = NoValue
            for i in .count
            {
                let other = .inst(function, i)
                if other.op == op and other.a == access.a and other.imm == start + #wrap lane * 4
                {
                    if found != NoValue
                    {
                        return false
                    }

                    found = i
                }
            }

            if found == NoValue
            {
                return false
            }

            row.lanes[lane] = found
        }

        return (access.imm - start) % 4 == 0
    }

    // Finds the instructions that do the same thing in four columns.
    mtd findRows(function: *IrFunction)->bool
    {
        reset(ref .depths, .count, 0_u32)
        reset(ref .shapes, .count, 0_u64)
        .order.clear()
        var most = 0_u32
        for k in .count where isRowWork(.inst(function, k)) and .writes[.inst(function, k).dst] == 1
        {
            let inst = .inst(function, k)
            if not .isKnownAt(inst.a, k) or
               not .isKnownAt(inst.b, k)
            {
                continue
            }

            var shape = 0_u64
            var depth = 0_u32
            for operand, i in [inst.a, inst.b]
            {
                let home  = .homes[operand]
                let part  = home == NoValue ? cast(u64, operand) + 1 : .shapes[home]
                let known = home != NoValue ? .depths[home] : 0_u32
                depth = Math.max(depth, known)

                // The operands can come in any order, except when it matters.
                shape += #wrap (part ^ part >> 31) * #wrap (i and not (traitsOf(inst.op) & .Commutes) ? 0xBF58_476D_1CE4_E5B9_u64 : 0x94D0_49BB_1331_11EB)
            }

            shape      = (shape ^ cast(u8, inst.op)) * #wrap 0x9E37_79B9_7F4A_7C15
            .shapes[k] = shape ^ shape >> 29
            .depths[k] = depth + 1
            most       = Math.max(most, depth + 1)
        }

        for depth in 1_u32 until most + 1
        {
            for k in .count where .depths[k] == depth
            {
                .order.add(k)
            }
        }

        for k, i in .order where .rowOf[k] == NoValue
        {
            .findMates(function, k, cast(u32, i))
        }

        return true
    }

    // Makes a row of instruction `k`, at `place` in the order, and of three others that read the same rows.
    mtd findMates(function: *IrFunction, k, place: u32)
    {
        var lanes: [Lanes] u32
        var count = 1_u32
        lanes[0] = k
        for i in place + 1 until cast(u32, .order.count)
        {
            let other = .order[i]
            if .depths[other] != .depths[k]
            {
                break
            }

            if .rowOf[other] != NoValue or
               .shapes[other] != .shapes[k] or
               not .isLike(function, lanes, count, other)
            {
                continue
            }

            lanes[count] = other
            count        += 1
            if count == Lanes
            {
                break
            }
        }

        // The operand that was computed last keeps its lanes.
        let inst = .inst(function, k)
        var side = NoValue
        for operand, i in [inst.a, inst.b]
        {
            let row = .rowOfValue(operand)
            if row != NoValue and (side == NoValue or row > .rowOfValue(side ? inst.b : inst.a))
            {
                side = cast(u32, i)
            }
        }

        if count < Lanes or side == NoValue
        {
            return
        }

        var row = Row{}
        for lane in lanes
        {
            let next = .inst(function, lane)
            row.lanes[.laneOf[.homes[side ? next.b : next.a]]] = lane
        }

        .addRow(row)
    }

    mtd rowOfValue(value: u32)->u32
    {
        let home = .homes[value]
        return home == NoValue ? NoValue : .rowOf[home]
    }

    // Tells whether instruction `other` reads the same rows as the `count` first ones of `lanes`, in other lanes.
    mtd isLike(function: *IrFunction, lanes: [Lanes] u32, count, other: u32)->bool
    {
        let inst = .inst(function, lanes[0])
        let next = .inst(function, other)
        for isTurned in [false, true]
        {
            if isTurned
            {
                if not (traitsOf(next.op) & .Commutes)
                {
                    return false
                }

                swap(ref next.a, ref next.b)
            }

            var isGood = next.op == inst.op
            for side in 2_u32
            {
                let mine  = side ? inst.b : inst.a
                let value = side ? next.b : next.a
                let row   = .rowOfValue(mine)
                if row == NoValue
                {
                    // The same number for all the lanes.
                    isGood = isGood and value == mine and .homes[mine] == NoValue
                    continue
                }

                isGood = isGood and .rowOfValue(value) == row
                for i in count where isGood
                {
                    let known = .inst(function, lanes[i])
                    isGood = .laneOf[.homes[side ? known.b : known.a]] != .laneOf[.homes[value]]
                }
            }

            if isGood
            {
                return true
            }
        }

        swap(ref next.a, ref next.b)
        return false
    }
}

// The price.
private impl RowPacker
{
    // Tells whether vectors do all the work that touches memory, and whether only they read what is in them.
    mtd isWhole(function: *IrFunction)->bool
    {
        reset(ref .known, function.values.count, 0_u32)
        for k in .count
        {
            let inst = .inst(function, k)
            if inst.op == .Store
            {
                var stored = Row{}
                if not .findNeighbors(function, k, .Store, ref stored) or not .findSource(function, stored.lanes, 1).isFound
                {
                    return false
                }

                .known[inst.b] += 1
            }
            else if .rowOf[k] != NoValue and inst.op != .Load
            {
                .known[inst.a] += 1
                .known[inst.b] += 1
            }
        }

        for ref row in .rows
        {
            for lane in row.lanes
            {
                let dst = .inst(function, lane).dst
                if .known[dst] != .reads[dst]
                {
                    return false
                }
            }

            let op = .inst(function, row.lanes[0]).op
            for side in 2_u32 where op != .Load
            {
                if not .findSource(function, row.lanes, side).isFound
                {
                    return false
                }
            }
        }

        return true
    }

    // Finds which row, turned or not, gives operand `side` of the instructions `lanes`. Any number can be the same for
    // all of them.
    mtd findSource(function: *IrFunction, lanes: [Lanes] u32, side: u32)->RowSource
    {
        let value = .operandOf(function, lanes[0], side)
        let row   = .rowOfValue(value)
        if row == NoValue
        {
            return RowSource{isFound: true, row: NoValue, turn: 0}
        }

        let turn = .laneOf[.homes[value]]
        for i in Lanes
        {
            let other = .operandOf(function, lanes[i], side)
            if .rowOfValue(other) != row or .laneOf[.homes[other]] != (turn + i) % Lanes
            {
                return RowSource{}
            }
        }

        return RowSource{isFound: true, row: row, turn: turn}
    }

    mtd operandOf(function: *IrFunction, k, side: u32)->u32 => side ? .inst(function, k).b : .inst(function, k).a

    // Finds the rows of two shifts and an `Or` that turn the bits of each lane.
    mtd findRotations(function: *IrFunction)
    {
        for ref row in .rows
        {
            if .inst(function, row.lanes[0]).op != .Or
            {
                continue
            }

            let left  = .findSource(function, row.lanes, 0)
            let right = .findSource(function, row.lanes, 1)
            if left.row == NoValue or right.row == NoValue or left.turn or right.turn
            {
                continue
            }

            let a = .shiftOf(function, left.row)
            let b = .shiftOf(function, right.row)
            if not a.bits or
               not b.bits or
               a.isLeft == b.isLeft or
               a.bits + b.bits != 32 or
               a.source != b.source
            {
                continue
            }

            row.bits                = a.isLeft ? a.bits : b.bits
            row.source              = a.source
            .rows[left.row].isTurn  = true
            .rows[right.row].isTurn = true
        }
    }

    // Returns what a row of shifts that only one instruction of each lane reads does.
    mtd shiftOf(function: *IrFunction, row: u32)->RowShift
    {
        let lanes  = .rows[row].lanes
        let first  = .inst(function, lanes[0])
        let amount = .homes[first.b] == NoValue ? .constantOf(function, first.b) : 0
        let source = .findSource(function, lanes, 0)
        if (first.op != .Shl and first.op != .ShrU) or source.turn or source.row == NoValue
        {
            return RowShift{}
        }

        for lane in lanes
        {
            if .reads[.inst(function, lane).dst] != 1
            {
                return RowShift{}
            }
        }

        return RowShift{bits: cast(u32, amount), isLeft: first.op == .Shl, source: source.row}
    }

    // Returns integer constant `value`, or zero for something else.
    mtd constantOf(function: *IrFunction, value: u32)->u64
    {
        if .writes[value] != 1
        {
            return 0
        }

        for ref inst in function.code where inst.dst == value and inst.op == .Const
        {
            return inst.imm
        }

        return 0
    }
}

private struct RowSource
{
    isFound: bool
    row:     u32
    turn:    u32
}

private struct RowShift
{
    bits:   u32
    isLeft: bool
    source: u32
}

// The new code.
private impl RowPacker
{
    mtd emit(function: *IrFunction, into: *Array!{IrInst}, inst: IrInst)->u32
    {
        var next = inst
        next.dst = function.addValue(inst.type)
        into.add(next)
        return next.dst
    }

    func packedInst(op: IrVector, lane: IrType, a, b: u32, position: u32, selector: u8 = 0)->IrInst
        => IrInst{op: .Packed, type: .V128, dst: NoValue, a: a, b: b, imm: a, detail: packedDetail(op, lane, false, selector), position: position}

    // Returns the vector of a row, with lane `turn` first.
    mtd vectorOf(function: *IrFunction, source: RowSource, position: u32)->u32
    {
        let result = .rows[source.row].result
        if not source.turn
        {
            return result
        }

        for known in .turned where known.row == source.row and known.turn == source.turn
        {
            return known.result
        }

        let turned = .emit(function, ref .packed, packedInst(.ByteAlign, .I8, result, result, position, cast(u8, source.turn * 4)))
        .turned.add(TurnedRow{source.row, source.turn, turned})
        return turned
    }

    // Returns the bytes that turn every lane left by 8, 16 or 24 bits.
    mtd maskOfTurn(function: *IrFunction, bits, position: u32)->u32
    {
        let mask = ref .masks[bits / 8 - 1]
        if deref mask == NoValue
        {
            const Orders = [0x0605_0407_0201_0003_u64, 0x0504_0706_0100_0302, 0x0407_0605_0003_0201]

            let low    = Orders[bits / 8 - 1]
            let first  = .emit(function, ref .outside, IrInst{op: .Const, type: .V128, dst: NoValue, imm: low, position: position})
            let second = .emit(function, ref .outside, IrInst{op: .Const, type: .I64, dst: NoValue, imm: low + 0x0808_0808_0808_0808, position: position})
            deref mask = .emit(function, ref .outside, packedInst(.Insert, .I64, first, second, position, 1))
        }

        return deref mask
    }

    // Returns the vector of operand `side` of a row.
    mtd operand(function: *IrFunction, row: *const Row, side: u32)->u32
    {
        let inst   = .inst(function, row.lanes[0])
        let source = .findSource(function, row.lanes, side)
        if source.row != NoValue
        {
            return .vectorOf(function, source, inst.position)
        }

        let value = side ? inst.b : inst.a
        return .emit(function, ref .outside, packedInst(.Splat, .I32, value, value, inst.position))
    }

    mtd writeRow(function: *IrFunction, row: *Row)
    {
        const Ops     = [IrOp.Add, .Sub, .Mul, .And, .Or, .Xor]
        const Vectors = [IrVector.Add, .Sub, .Mul, .And, .Or, .Xor]

        let inst     = deref .inst(function, row.lanes[0])
        let position = inst.position
        if inst.op == .Load
        {
            row.result = .emit(function, ref .packed, IrInst{op: .Load, type: .V128, dst: NoValue, a: inst.a, imm: inst.imm, position: position})
            return
        }

        if row.bits != 0 and row.bits % 8 == 0
        {
            row.result = .emit(function, ref .packed, packedInst(.Permute, .I8, .rows[row.source].result, .maskOfTurn(function, row.bits, position), position))
            return
        }

        if isShift(inst.op)
        {
            let source = .operand(function, row, 0)
            let amount = .emit(function, ref .outside, IrInst{op: .ExtendU, type: .I64, dst: NoValue, a: inst.b, position: position})
            row.result = .emit(function, ref .packed, packedInst(inst.op == .Shl ? .Shl : inst.op == .ShrU ? .ShrU : .ShrS, .I32, source, amount, position))
            return
        }

        for op, i in Ops where op == inst.op
        {
            let a = .operand(function, row, 0)
            let b = .operand(function, row, 1)
            row.result = .emit(function, ref .packed, packedInst(Vectors[i], .I32, a, b, position))
        }
    }

    // Writes the vectors, then what the block does apart from them. Tells whether it is worth it.
    mtd rebuild(function: *IrFunction, number, before: u32)->bool
    {
        .packed.clear()
        .outside.clear()
        .turned.clear()
        .masks = [NoValue, NoValue, NoValue]
        var scalars = 0_u32
        for ref row in .rows
        {
            // A processor turns the bits of an integer at once.
            scalars += row.isTurn ? 0_u32 : Lanes
            if not (row.isTurn and .isShortTurn(function, row))
            {
                .writeRow(function, row)
            }
        }

        reset(ref .known, .count, 0_u32)
        for k in .count where .inst(function, k).op == .Store and not .known[k]
        {
            var stored = Row{}
            discard .findNeighbors(function, k, .Store, ref stored)
            let lanes  = stored.lanes
            let source = .findSource(function, lanes, 1)
            let store  = deref .inst(function, lanes[0])
            let vector = .vectorOf(function, source, store.position)
            .packed.add(IrInst{op: .Store, type: .V128, dst: NoValue, a: store.a, b: vector, imm: store.imm, position: store.position})
            scalars += Lanes
            for lane in lanes
            {
                .known[lane] = 1
            }
        }

        if .packed.count * 2 > scalars
        {
            return false
        }

        for k in .count where .rowOf[k] == NoValue and .inst(function, k).op != .Store
        {
            .packed.add(deref .inst(function, k))
        }

        // Without a loop, all comes in the block.
        if before == NoValue
        {
            .outside.add(.packed.toSlice())
            swap(ref .packed, ref .outside)
        }

        .replaceBlock(function, number, before)
        return true
    }

    // Tells whether the shifts of `row` are there for a turn that takes a single operation.
    mtd isShortTurn(function: *IrFunction, row: *const Row)->bool
    {
        return .constantOf(function, .inst(function, row.lanes[0]).b) % 8 == 0
    }

    // Gives `packed` to block `number`, and puts `outside` at the end of block `before`, if any.
    mtd replaceBlock(function: *IrFunction, number, before: u32)
    {
        .code.clear()
        .code.reserve(function.code.count + .packed.count + .outside.count)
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
                .code.add(i == number ? .packed.toSlice() : old)
            }

            block.count = cast(u32, .code.count) - block.first
        }

        swap(ref function.code, ref .code)
    }
}
