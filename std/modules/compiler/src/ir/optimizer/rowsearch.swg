#global internal

using Core

// Reuse the columns of a short table in repeated searches for the nearest
// row. Each lane computes one squared distance in the original order, then
// the scalar comparisons consume the distances in increasing row order.
struct RowSearch
{
    private
    {
        code:    Array!{IrInst}
        table:   u32
        owner:   u32
        rows:    RowCounter
        choices: RowCounter
        dims:    u32
        initial: bool
        best:    u32
        score:   u32
        first:   u32
    }
}

impl RowSearch
{
    mtd run(function: *IrFunction, graph: *FlowGraph, places: [..] const KeptPlace)->bool
        where ends .code
        where ends function.code
    {
        if function.isStrictFloat or places.count == 0 or function.blocks.count < 5
        {
            return false
        }

        // Search one complete inner loop. Its predecessor and the block
        // before that must begin one row and the whole run, respectively.
        for h in 2 until cast(u32, function.blocks.count) - 1
        {
            let branch = function.terminatorOf(h)
            if branch.op != .Branch or
               branch.a != h or
               branch.b != h + 1 or
               function.blocks[h].count < 3 * MinDims + 9
            {
                continue
            }

            if .matches(function, graph, places, h)
            {
                .replace(function, h)
                return true
            }
        }

        return false
    }
}

private impl RowSearch
{
    const Lanes     = 4
    const MaxGroups = 4

    // For shorter rows the scalar extracts and comparisons dominate.
    const MinDims = 8
    const MaxDims = 16

    mtd matches(function: *IrFunction, graph: *FlowGraph, places: [..] const KeptPlace, h: u32)->bool
    {
        let start = function.terminatorOf(h - 2)
        let enter = function.terminatorOf(h - 1)
        if start.op != .Jump or start.a != h - 1 or enter.op != .Jump or enter.a != h
        {
            return false
        }

        graph.build(function)
        graph.forgetValues()
        let defs = graph.describeValues(function)
        if graph.predecessorsOf(h).count != 2 or
           graph.predecessorsOf(h - 1).count != 2 or
           not .choices.find(function, defs, h, h, start: 1) or
           .choices.limit < 5 or
           .choices.limit > Lanes * MaxGroups + 1
        {
            return false
        }

        var tail = NoValue
        for source in graph.predecessorsOf(h - 1) where source != h - 2
        {
            tail = source
        }

        if tail <= h or tail == NoValue or tail - h > 8
        {
            return false
        }

        let exit = function.terminatorOf(tail)
        if exit.op != .Branch or
           exit.a != h - 1 or
           (exit.b >= h - 1 and exit.b <= tail) or
           not .rows.find(function, defs, h - 1, tail) or
           .rows.limit < 1024
        {
            return false
        }

        return .findColumns(function, defs, places, h) and
               .keepsResults(function, defs, h) and
               .stable(function, graph, defs, places, h, tail)
    }

    // One scaled row address, one load, difference and square per
    // column, then the comparison and its two selections.
    mtd findColumns(function: *IrFunction, defs: *const Definitions, places: [..] const KeptPlace, h: u32)->bool
    {
        let body = function.blocks[h]
        .first = body.first
        if .choices.step < body.first + 6 + 3 * MinDims or (.choices.step - body.first - 6) % 3 != 0
        {
            return false
        }

        .dims = (.choices.step - body.first - 6) / 3
        if .dims > MaxDims
        {
            return false
        }

        let stride  = function.code[.first]
        let pointer = function.code[.first + 1]
        if stride.a != .choices.value or
           .factor(function, defs, ref stride) != .dims * 8 or
           pointer.op != .Add or
           pointer.b != stride.dst
        {
            return false
        }

        let base = defs.instructionOf(function, pointer.a)
        if base == null or defs.block[pointer.a] >= h - 1
        {
            return false
        }

        .table = pointer.a
        .owner = KeptCode.objectAt(places, base, .choices.limit * .dims * 8 + 1)
        if .owner == NoValue
        {
            return false
        }

        var sum = NoValue
        for d in .dims
        {
            let at   = .first + 2 + d * 3
            let load = function.code[at]
            let sub  = function.code[at + 1]
            let mul  = function.code[at + 2]
            if load.op != .Load or
               load.type != .F64 or
               load.a != pointer.dst or
               load.imm != d * 8 or
               sub.op != .SubF or
               sub.b != load.dst or
               defs.isVariable[sub.a] or
               defs.block[sub.a] == h or
               mul.a != sub.dst or
               mul.b != sub.dst or
               (d == 0 ? mul.op != .MulF : (mul.op != .MulAddF or mul.imm != sum or mul.detail != 0))
            {
                return false
            }

            sum = mul.dst
        }

        return .findChoice(function, defs, h, sum)
    }

    // Both selections must use the same strict comparison. The index
    // starts at zero and is assigned only from the bounded counter.
    mtd findChoice(function: *IrFunction, defs: *const Definitions, h, sum: u32)->bool
    {
        let end   = .choices.step
        let test  = function.code[end - 4]
        let low   = function.code[end - 3]
        let trim  = function.code[end - 2]
        let found = function.code[end - 1]
        if test.op != .LtF or
           test.a != sum or
           test.b != low.dst or
           low.op != .Select or
           low.a != sum or
           low.b != low.dst or
           low.imm != test.dst or
           trim.op != .Truncate or
           trim.a != .choices.value or
           trim.type != .I32 or
           found.op != .Select or
           found.a != trim.dst or
           found.b != found.dst or
           found.imm != test.dst or
           defs.writes[found.dst] != 2
        {
            return false
        }

        .best  = found.dst
        .score = low.dst
        let init = function.blocks[h - 1]
        for at in init.first until init.first + init.count
        {
            let inst = function.code[at]
            if inst.op == .Copy and inst.dst == .best and defs.numberOf(function, inst.a, 1) == 0
            {
                .initial = .includesFirst(function, defs, h)
                return true
            }
        }

        return false
    }

    // The peeled first row can use an otherwise empty lane, provided its
    // scalar chain uses the same inputs and the same rounding as all others.
    mtd includesFirst(function: *IrFunction, defs: *const Definitions, h: u32)->bool
    {
        if .choices.limit % Lanes == 1 or defs.writes[.score] != 2
        {
            return false
        }

        let init  = function.blocks[h - 1]
        var prior = NoValue
        for at in init.first until init.first + init.count
        {
            let inst = function.code[at]
            if inst.op == .Copy and inst.dst == .score
            {
                prior = inst.a
            }
        }

        if prior == NoValue
        {
            return false
        }

        var first = NoValue
        for j in .dims
        {
            let d       = .dims - 1 - j
            let model   = function.code[.first + 4 + d * 3]
            let product = defs.instructionOf(function, prior)
            if product == null or
               product.op != model.op or
               product.a != product.b or
               product.detail != model.detail or
               (d == 0 and product.imm != model.imm)
            {
                return false
            }

            let sub      = defs.instructionOf(function, product.a)
            let expected = function.code[.first + 3 + d * 3]
            if sub == null or sub.op != .SubF or sub.a != expected.a or sub.imm != expected.imm
            {
                return false
            }

            let load = defs.instructionOf(function, sub.b)
            if load == null or
               load.op != .Load or
               load.a != .table or
               load.imm != d * 8 or
               defs.block[sub.b] != h - 2
            {
                return false
            }

            first = Swag.min(first, defs.at[sub.b])
            prior = cast(u32, product.imm)
        }

        let entry = function.blocks[h - 2]
        for at in first until entry.first + entry.count - 1
        {
            if traitsOf(function.code[at].op) & .Effect
            {
                return false
            }
        }

        return true
    }

    // Preserve the minimum and its index. No other intermediate, including
    // the induction variable, can be seen after the search.
    mtd keepsResults(function: *IrFunction, defs: *const Definitions, h: u32)->bool
    {
        let end  = .choices.step
        let body = function.blocks[h]
        for at in body.first until body.first + body.count - 1
        {
            let value = function.code[at].dst
            if (value == .score and at != end - 3) or
               (value != .best and
                value != .score and
                value != .choices.value and
                defs.isVariable[value])
            {
                return false
            }
        }

        for ref block, index in function.blocks where index != h
        {
            for at in block.first until block.first + block.count
            {
                let inst    = ref function.code[at]
                var escapes = false
                visitReads(function, inst)
                {
                    let v = deref operand
                    if v == .choices.value or (defs.block[v] == h and v != .score and v != .best)
                    {
                        escapes = true
                    }
                }

                if escapes
                {
                    return false
                }
            }
        }

        return true
    }

    // Only the search and its outer loop may repeat. The consumer may
    // still trap or update disjoint objects after every search.
    mtd stable(function: *IrFunction, graph: *FlowGraph, defs: *const Definitions, places: [..] const KeptPlace, h, tail: u32)->bool
    {
        for i in h - 1 until tail + 1
        {
            let block = function.blocks[i]
            if i > h
            {
                for src in graph.predecessorsOf(i) where src < h or src >= i
                {
                    return false
                }
            }

            for at in block.first until block.first + block.count - 1
            {
                let inst = ref function.code[at]
                if inst.op == .Store
                {
                    if i <= h or
                       (i == tail and at >= .rows.step) or
                       not .disjoint(function, defs, places, inst, h, i)
                    {
                        return false
                    }
                }
                else if inst.op != .Load and traitsOf(inst.op) & (.LoadsMemory | .Effect)
                {
                    return false
                }
            }

            if i > h and i < tail
            {
                let edge = function.terminatorOf(i)
                if (edge.op != .Jump and edge.op != .Branch) or
                   not .follows(function, edge.a, i, tail) or
                   (edge.op == .Branch and not .follows(function, edge.b, i, tail))
                {
                    return false
                }
            }
        }

        return true
    }

    mtd follows(function: *IrFunction, target, block, tail: u32)->bool
    {
        return (target > block and target <= tail) or function.terminatorOf(target).op == .Trap
    }

    mtd factor(function: *IrFunction, defs: *const Definitions, scale: *const IrInst)->u64
    {
        if scale.op != .Shl and scale.op != .Mul
        {
            return 0
        }

        let number = defs.numberOf(function, scale.b, NoValue)
        if scale.op == .Shl and number <= 16
        {
            return 1_u64 << number
        }

        return scale.op == .Mul and number <= 65536 ? number : 0
    }

    // Account for every byte of a store. Accept either the index of the
    // input row or the selected index extended to the address width.
    mtd disjoint(function: *IrFunction, defs: *const Definitions, places: [..] const KeptPlace, inst: *const IrInst, h, block: u32)->bool
    {
        let address = defs.instructionOf(function, inst.a)
        if address == null or address.op != .Add
        {
            return false
        }

        let base  = defs.instructionOf(function, address.a)
        let shift = defs.instructionOf(function, address.b)
        if base == null or shift == null or (shift.op != .Shl and shift.op != .Mul) or inst.imm > 65536
        {
            return false
        }

        var limit = .rows.limit
        if shift.a != .rows.value
        {
            let ext = defs.instructionOf(function, shift.a)
            if ext == null or
               ext.op != .ExtendU or
               ext.a != .best or
               defs.block[shift.a] <= h or
               defs.block[shift.a] > block
            {
                return false
            }

            limit = .choices.limit
        }
        else if defs.block[address.b] <= h or defs.block[address.b] > block
        {
            return false
        }

        let stride = .factor(function, defs, shift)
        if not stride
        {
            return false
        }

        let bytes = (limit - 1) * stride + inst.imm + sizeOf(inst.type)
        let place = KeptCode.objectAt(places, base, bytes + 1)
        return place != NoValue and place != .owner
    }

    mtd replace(function: *IrFunction, h: u32)
        where ends .code
        where ends function.code
    {
        .code.clear()
        var columns: [MaxDims][MaxGroups] u32
        let n      = cast(u32, .choices.limit - 1)
        let skip   = .initial ? 0_u32 : 1_u32
        let groups = (n + Lanes - skip) / Lanes
        rewriteBlocks(function, ref .code)
        {
            let pos = function.code[block.first].position
            if index == h - 2
            {
                for at in block.first until block.first + block.count - 1
                {
                    .code.add(function.code[at])
                }

                // Fill unused lanes by repeating the final valid row.
                // No comparison or extra memory access beyond the table.
                for d in .dims
                {
                    for g in groups
                    {
                        var vec = NoValue
                        for j in Lanes
                        {
                            let row    = Swag.min(n, skip + g * Lanes + j)
                            let v      = function.compute(ref .code, IrInst{op: .Load, type: .F64, a: .table, imm: (row * .dims + d) * 8, position: pos})
                            let detail = packedDetail(j == 0 ? .Splat : .Insert, .F64, true, cast(u8, j))
                            vec = function.compute(ref .code, packedInst(detail, j == 0 ? v : vec, v, pos))
                        }

                        columns[d][g] = vec
                    }
                }

                .code.add(function.code[block.first + block.count - 1])
            }
            else if index == h
            {
                var sums: [MaxGroups] u32
                for d in .dims
                {
                    let sub   = function.code[.first + 3 + d * 3]
                    let mul   = function.code[.first + 4 + d * 3]
                    let point = function.compute(ref .code, packedInst(packedDetail(.Splat, .F64, true), sub.a, sub.a, pos))
                    for g in groups
                    {
                        let dx     = function.compute(ref .code, packedInst(packedDetail(.Sub, .F64, true, isRounded(ref sub) ? RoundedLanes : 0), point, columns[d][g], pos))
                        let detail = packedDetail(d == 0 ? .Mul : .MulAdd, .F64, true, isRounded(ref mul) ? RoundedLanes : 0)
                        sums[g] = function.compute(ref .code, packedInst(detail, dx, d == 0 ? dx : sums[g], pos))
                    }
                }

                // Neither the product order nor the leftmost minimum may
                // change. An unordered comparison must keep the previous row.
                for k in 0 until n + 1 - skip
                {
                    let vec   = sums[k / Lanes]
                    let value = function.compute(ref .code, packedInst(packedDetail(.Extract, .F64, true, cast(u8, k % Lanes)), vec, vec, pos))
                    if .initial and k == 0
                    {
                        .code.add(IrInst{op: .Copy, type: .F64, dst: .score, a: value, position: pos})
                        continue
                    }

                    var test = function.code[.choices.step - 4]
                    test.a = value
                    .code.add(test)
                    var low = function.code[.choices.step - 3]
                    low.a = value
                    .code.add(low)
                    var found = function.code[.choices.step - 1]
                    found.a = function.constant(ref .code, .I32, k + skip, pos)
                    .code.add(found)
                }

                .code.add(IrInst{op: .Jump, dst: NoValue, a: h + 1, position: pos})
            }
            else
            {
                for at in block.first until block.first + block.count
                {
                    .code.add(function.code[at])
                }
            }
        }
    }
}
