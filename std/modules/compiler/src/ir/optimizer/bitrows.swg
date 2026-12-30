#global internal

using Core

// Combines four parallel chains of integer operations before reducing them.
// A count can differ in each lane. The original shifts must all be in range.
struct BitRows
{
    private
    {
        home:    Array!{u32}
        reads:   Array!{u32}
        covered: Array!{u32}
        rows:    Array!{BitRow}
        code:    Array!{IrInst}
        work:    u32
        cost:    u32
    }
}

private struct BitRow
{
    lanes:   [4] u32
    op:      IrOp
    a, b:    u32
    uses:    u32
    result:  u32
    counts:  u64
    isSmall: bool
}

private const MaxRows = 48_u32

impl BitRows
{
    // A single block with one definition per value lets every operand
    // keep the same meaning at the point of the reduction.
    mtd run(f: *IrFunction)->bool
        where .code keeps f
        where f.code keeps me
        where ends .home
        where ends .reads
        where ends .covered
        where ends .rows
        where ends .code
        where ends f.values
        where ends f.code
    {
        if f.blocks.count != 1 or f.code.count < 48 or f.code.count > 512
        {
            return false
        }

        reset(ref .home, f.values.count, NoValue)
        reset(ref .reads, f.values.count, 0_u32)
        for ref inst, i in f.code
        {
            visitReads(f, inst)
            {
                .reads[deref operand] += 1
            }

            if writesValue(inst)
            {
                if inst.dst < f.paramCount or .home[inst.dst] != NoValue
                {
                    return false
                }

                .home[inst.dst] = cast(u32, i)
            }
        }

        var attempts = 0_u32
        for n in cast(u32, f.code.count)
        {
            let at   = cast(u32, f.code.count) - 1 - n
            let root = f.code[at]
            if root.type != .I64 or (root.op != .Or and root.op != .Xor and root.op != .Add and root.op != .And)
            {
                continue
            }

            let mid = .home[root.a]
            if mid == NoValue or f.code[mid].op != root.op or .reads[root.a] != 1
            {
                continue
            }

            let first = .home[f.code[mid].a]
            if first == NoValue or f.code[first].op != root.op or .reads[f.code[mid].a] != 1
            {
                continue
            }

            .rows.clear()
            .work = 0

            // Count the final reduction along with all broadcasts and
            // lane inserts. Require at least two scalar operations
            // per vector instruction before accounting for register moves.
            .cost = 6
            let lanes = [f.code[first].a, f.code[first].b, f.code[mid].b, root.b]
            let row   = .collect(f, lanes, 0)
            if row != NoValue and .work >= .cost * 2 and .ownsRows(f, lanes)
            {
                .replace(f, at, row)
                return true
            }

            attempts += 1
            if attempts == 4
            {
                break
            }
        }

        return false
    }
}

private impl BitRows
{
    // Each operation that goes into a row must disappear entirely. A
    // scalar used elsewhere still needs its original computation.
    mtd ownsRows(f: *IrFunction, lanes: [4] u32)->bool
    {
        reset(ref .covered, f.values.count, 0_u32)
        for value in lanes
        {
            .covered[value] += 1
        }

        for ref row in .rows where row.op != .Nop
        {
            for value in row.lanes
            {
                let inst = f.code[.home[value]]
                .covered[inst.a] += 1
                .covered[inst.b] += 1
            }
        }

        for ref row in .rows where row.op != .Nop
        {
            for value in row.lanes where .covered[value] != .reads[value]
            {
                return false
            }
        }

        return true
    }

    // Reuse a row when several operations read the same four inputs.
    mtd collect(f: *IrFunction, lanes: [4] u32, depth: u32)->u32
    {
        if depth > 20 or .rows.count >= MaxRows
        {
            return NoValue
        }

        for ref row, i in .rows
        {
            if row.lanes == lanes
            {
                return cast(u32, i)
            }
        }

        let first  = .home[lanes[0]]
        let op     = first == NoValue ? IrOp.Nop : f.code[first].op
        let shifts = op == .Shl or op == .ShrU
        var paired = shifts or op == .Or or op == .Xor or op == .And or op == .Add
        var a, b: [4] u32
        if paired
        {
            for value, i in lanes
            {
                let at = .home[value]
                if at == NoValue or f.code[at].op != op or f.code[at].type != .I64
                {
                    paired = false
                    break
                }

                for j in i where lanes[j] == value
                {
                    paired = false
                }

                a[i] = f.code[at].a
                b[i] = f.code[at].b
                if shifts
                {
                    let count = .home[b[i]]
                    if count == NoValue or f.code[count].op != .Const or f.code[count].imm >= 64
                    {
                        return NoValue
                    }
                }
            }
        }

        if not paired
        {
            return .gather(f, lanes)
        }

        let left = .collect(f, a, depth + 1)
        if left == NoValue
        {
            return NoValue
        }

        let right = .collect(f, b, depth + 1)
        if right == NoValue or .rows.count >= MaxRows
        {
            return NoValue
        }

        .rows[left].uses  += 1
        .rows[right].uses += 1
        .cost             += 1
        .work             += 4
        .rows.add(BitRow{lanes: lanes, op: op, a: left, b: right})
        return cast(u32, .rows.count - 1)
    }

    mtd gather(f: *IrFunction, lanes: [4] u32)->u32
    {
        // Four small constants fit in a single scalar. Each byte
        // widens to a dword, so a zero byte follows every count.
        var counts: u64
        var small = true
        for value, i in lanes
        {
            let at = .home[value]
            if at == NoValue or f.code[at].op != .Const or f.code[at].imm > 255
            {
                small = false
                break
            }

            counts |= f.code[at].imm << cast(u32, i * 16)
        }

        if small
        {
            for ref row, i in .rows where row.isSmall and row.counts == counts
            {
                return cast(u32, i)
            }

            .cost += 4
            .rows.add(BitRow{lanes: lanes, op: .Nop, counts: counts, isSmall: true})
            return cast(u32, .rows.count - 1)
        }

        .cost += 2
        for value in lanes where value != lanes[0]
        {
            .cost += 3
        }

        .rows.add(BitRow{lanes: lanes, op: .Nop})
        return cast(u32, .rows.count - 1)
    }

    func operation(op: IrOp)->IrVector
    {
        switch op
        {
        case .Shl:  return .ShiftEachLeft
        case .ShrU: return .ShiftEachU
        case .Or:   return .Or
        case .And:  return .And
        case .Xor:  return .Xor
        case .Add:  return .Add
        default:    unreachable
        }
    }

    mtd emit(f: *IrFunction, position, detail, a, b: u32)->u32
    {
        let type   = packedResult(detail)
        let result = f.addValue(type)
        .code.add(IrInst{op: .Packed, type: type, dst: result, a: a, b: b, imm: a, detail: detail, position: position})
        return result
    }

    // Four consecutive applications of mask op (input shifted by k)
    // can shift the input by 4k while the mask is being assembled.
    // The logical shifts distribute over all three bit operations.
    // Unlike scalar shifts, packed shifts by 64 or more produce zero.
    mtd collapse(f: *IrFunction, pos: u32, row: *const BitRow)->u32
    {
        if row.op != .Xor and row.op != .Or and row.op != .And
        {
            return NoValue
        }

        let left     = .rows[row.a].op
        let reversed = left != .Shl and left != .ShrU
        let shift    = .rows[reversed ? row.b : row.a]
        let kept     = reversed ? row.a : row.b
        if (shift.op != .Shl and shift.op != .ShrU) or shift.uses != 1
        {
            return NoValue
        }

        var source = shift.a
        for _ in 3
        {
            let previous = .rows[source]
            if previous.op != row.op or
               (previous.b != kept and previous.a != kept) or
               previous.uses != 1
            {
                return NoValue
            }

            let step = .rows[previous.b == kept ? previous.a : previous.b]
            if step.op != shift.op or step.b != shift.b or step.uses != 1
            {
                return NoValue
            }

            source = step.a
        }

        let by      = packedDetail(operation(shift.op), .I64, true)
        let combine = packedDetail(operation(row.op), .I64, true)
        let add     = packedDetail(.Add, .I64, true)
        var mask    = .rows[kept].result
        var count   = .rows[shift.b].result
        for _ in 2
        {
            let next = .emit(f, pos, by, mask, count)
            mask  = .emit(f, pos, combine, mask, next)
            count = .emit(f, pos, add, count, count)
        }

        let shifted = .emit(f, pos, by, .rows[source].result, count)
        return .emit(f, pos, combine, mask, shifted)
    }

    mtd replace(f: *IrFunction, at, last: u32)
    {
        var root = f.code[at]
        let pos  = root.position
        .code.clear()
        .code.add(f.code[0 until at])
        for ref row in .rows
        {
            if row.isSmall
            {
                let scalar = f.addValue(.I64)
                .code.add(IrInst{op: .Const, type: .I64, dst: scalar, imm: row.counts, position: pos})
                let packed = .emit(f, pos, packedDetail(.Splat, .I64, true), scalar, scalar)
                row.result = .emit(f, pos, packedDetail(.WidenU, .I32, true, 4), packed, packed)
            }
            else if row.op == .Nop
            {
                let first = row.lanes[0]
                var value = .emit(f, pos, packedDetail(.Splat, .I64, true), first, first)
                for x, i in row.lanes where x != first
                {
                    value = .emit(f, pos, packedDetail(.Insert, .I64, true, cast(u8, i)), value, x)
                }

                row.result = value
            }
            else
            {
                row.result = .collapse(f, pos, row)
                if row.result == NoValue
                {
                    row.result = .emit(f, pos, packedDetail(operation(row.op), .I64, true), .rows[row.a].result, .rows[row.b].result)
                }
            }
        }

        let value = .rows[last].result
        let low   = .emit(f, pos, packedDetail(.Extract, .V128, true, 0), value, value)
        let high  = .emit(f, pos, packedDetail(.Extract, .V128, true, 1), value, value)
        let pair  = .emit(f, pos, packedDetail(operation(root.op), .I64, false), low, high)
        root.a = .emit(f, pos, packedDetail(.Extract, .I64, false, 0), pair, pair)
        root.b = .emit(f, pos, packedDetail(.Extract, .I64, false, 1), pair, pair)
        .code.add(root)
        .code.add(f.code[at + 1 until f.code.count])
        swap(ref f.code, ref .code)
        f.blocks[0].count = cast(u32, f.code.count)
    }
}
