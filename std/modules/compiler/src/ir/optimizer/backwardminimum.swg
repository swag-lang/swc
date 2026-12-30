#global internal

using Core

// Scan independent costs while moving backwards, stopping at the first
// negative edge. Use a short packed key to keep the winning index even
// when several costs are equal. A group that cannot use the key is left
// to the original scan, with the result of earlier groups already applied.
struct BackwardMinimum
{
    private
    {
        index:     u32
        best:      u32
        source:    u32
        edges:     u32
        costs:     u32
        bias:      u32
        weight:    u32
        lastA:     u32
        lastB:     u32
        guarded:   bool
        capacity:  u64
        temporary: Array!{bool}
    }
}

impl BackwardMinimum
{
    mtd run(f: *IrFunction, graph: *FlowGraph, places: [..] const KeptPlace)->bool
    {
        if places.count == 0 or f.blocks.count < 4
        {
            return false
        }

        for h in 1 until cast(u32, f.blocks.count) - 1
        {
            let entry = f.terminatorOf(h - 1)
            if f.blocks[h].count != 8 or entry.op != .Jump or entry.a != h
            {
                continue
            }

            let head = f.terminatorOf(h)
            let tail = f.terminatorOf(h + 1)
            graph.build(f)
            .guarded = false
            let simple = f.blocks[h + 1].count == 11 and
                         head.op == .Branch and head.a > h + 1 and head.b == h + 1 and
                         tail.op == .Branch and tail.a == h and tail.b == head.a and
                         graph.predecessorsOf(h).count == 2 and graph.predecessorsOf(h + 1).count == 1 and
                         .matches(f, graph.describeValues(f), places, h)
            if not simple
            {
                .guarded = .matchesGuarded(f, graph, places, h)
            }

            if simple or .guarded
            {
                .emit(f, h)
                return true
            }
        }

        return false
    }
}

private impl BackwardMinimum
{
    mtd matches(f: *IrFunction, defs: *const Definitions, places: [..] const KeptPlace, h: u32)->bool
    {
        let start = f.blocks[h].first
        let head  = f.code.toSlice()[start until start + 7]
        let end   = f.blocks[h + 1].first
        let tail  = f.code.toSlice()[end until end + 10]
        const HeadOps = [IrOp.Add, .Copy, .Shl, .Add, .Load, .Add, .LtS]
        const TailOps = [IrOp.Add, .Mul, .And, .Load, .Add, .LtS, .Truncate, .Select, .Select, .LtS]
        for op, i in HeadOps where head[i].op != op
        {
            return false
        }

        for op, i in TailOps where tail[i].op != op
        {
            return false
        }

        .index  = head[0].a
        .best   = tail[7].dst
        .source = tail[8].dst
        .edges  = head[3].a
        .costs  = tail[0].a
        .bias   = head[5].b
        .weight = tail[2].b
        if head[1].dst != .index or head[1].a != head[0].dst or
           head[2].a != head[0].dst or defs.numberOf(f, head[0].b, 0) != Swag.U64.Max or
           defs.numberOf(f, head[2].b, 0) != 2 or
           head[3].b != head[2].dst or head[4].a != head[3].dst or
           head[4].type != .I32 or head[4].imm or
           head[5].a != head[4].dst or head[6].a != head[5].dst or
           defs.numberOf(f, head[6].b, 1) != 0 or
           head[6].dst != f.terminatorOf(h).dst or
           tail[0].b != head[2].dst or
           tail[1].a != head[5].dst or tail[1].b != head[5].dst or
           tail[2].a != tail[1].dst or tail[3].a != tail[0].dst or
           tail[3].type != .I32 or tail[3].imm or
           tail[4].a != tail[3].dst or tail[4].b != tail[2].dst or
           tail[5].a != tail[4].dst or tail[5].b != .best or
           tail[6].a != head[0].dst or tail[6].type != .I32 or
           tail[7].a != tail[4].dst or tail[7].b != .best or tail[7].imm != tail[5].dst or
           tail[8].a != tail[6].dst or tail[8].b != .source or tail[8].imm != tail[5].dst or
           .source == .best or
           tail[9].b != head[0].dst or defs.numberOf(f, tail[9].a, 1) != 0 or
           tail[9].dst != f.terminatorOf(h + 1).dst
        {
            return false
        }

        let edges = defs.instructionOf(f, .edges)
        let costs = defs.instructionOf(f, .costs)
        if not edges or not costs
        {
            return false
        }

        let a = KeptCode.objectAt(places, edges, 33)
        let b = KeptCode.objectAt(places, costs, 33)
        if a == NoValue or b == NoValue
        {
            return false
        }

        .capacity = Math.min(1_u64 << 30, (Math.min(places[a].size, places[b].size) - 1) / 4)

        // The vector path restores the cursor and the two reduction values.
        // No other value produced in the scan may be observed on its exit.
        reset(ref .temporary, f.values.count, false)
        for ref inst, i in head where i != 1
        {
            .temporary[inst.dst] = true
        }

        for ref inst, i in tail where i != 7 and i != 8
        {
            .temporary[inst.dst] = true
        }

        for v in [.edges, .costs, .bias, .weight] where .temporary[v] or v == .index or v == .best or v == .source
        {
            return false
        }

        for i in f.values.count where .temporary[i] and defs.isVariable[i]
        {
            return false
        }

        for block, i in f.blocks where i != h and i != h + 1
        {
            for at in block.first until block.first + block.count
            {
                visitReads(f, ref f.code[at])
                {
                    if .temporary[deref operand]
                    {
                        return false
                    }
                }
            }
        }

        return true
    }

    mtd needs(f: *IrFunction, index: u32, operations: [..] const IrOp)->bool
    {
        let block = f.blocks[index]
        if block.count != operations.count
        {
            return false
        }

        for op, i in operations where f.code[block.first + i].op != op
        {
            return false
        }

        return true
    }

    mtd matchesGuarded(f: *IrFunction, graph: *FlowGraph, places: [..] const KeptPlace, h: u32)->bool
    {
        if h + 8 >= f.blocks.count or
           not .needs(f, h, [.Add, .Copy, .Shl, .Add, .Load, .Add, .LtS, .Branch]) or
           not .needs(f, h + 1, [.Add, .Eq, .Branch]) or
           not .needs(f, h + 2, [.Mul, .Copy, .Jump]) or
           not .needs(f, h + 3, [.Copy, .Jump]) or
           not .needs(f, h + 4, [.Load, .Add, .Xor, .Xor, .And, .LtS, .Branch]) or
           not .needs(f, h + 5, [.LtS, .Branch]) or
           not .needs(f, h + 6, [.Copy, .Truncate, .Copy, .Jump]) or
           not .needs(f, h + 7, [.LtS, .Branch])
        {
            return false
        }

        let first = f.terminatorOf(h)
        let choose = f.terminatorOf(h + 1)
        let trapped = f.terminatorOf(h + 4)
        let better = f.terminatorOf(h + 5)
        let repeat = f.terminatorOf(h + 7)
        if first.a != h + 8 or first.b != h + 1 or
           choose.a != h + 3 or choose.b != h + 2 or
           f.terminatorOf(h + 2).a != h + 4 or f.terminatorOf(h + 3).a != h + 4 or
           trapped.b != h + 5 or f.blocks[trapped.a].count != 1 or f.terminatorOf(trapped.a).op != .Trap or
           (trapped.a >= h and trapped.a <= h + 7) or
           better.a != h + 6 or better.b != h + 7 or
           f.terminatorOf(h + 6).a != h + 7 or repeat.a != h or repeat.b != first.a
        {
            return false
        }

        for count, i in [2_u32, 1, 1, 1, 2, 1, 1, 2] where graph.predecessorsOf(h + cast(u32, i)).count != count
        {
            return false
        }

        let defs  = graph.describeValues(f)
        let head  = f.code.toSlice()[f.blocks[h].first until f.blocks[h].first + 7]
        let cond  = f.code.toSlice()[f.blocks[h + 1].first until f.blocks[h + 1].first + 2]
        let mul   = f.code.toSlice()[f.blocks[h + 2].first until f.blocks[h + 2].first + 2]
        let none  = f.code[f.blocks[h + 3].first]
        let costs = f.code.toSlice()[f.blocks[h + 4].first until f.blocks[h + 4].first + 6]
        let test  = f.code[f.blocks[h + 5].first]
        let take  = f.code.toSlice()[f.blocks[h + 6].first until f.blocks[h + 6].first + 3]
        let step  = f.code[f.blocks[h + 7].first]
        .index = head[0].a
        .best = take[0].dst
        .source = take[2].dst
        .edges = head[3].a
        .costs = cond[0].a
        .bias = head[5].b
        .lastA = cond[1].a
        .lastB = cond[1].b

        let next = head[0].dst
        let span = head[5].dst
        let extra = mul[1].dst
        let score = costs[1].dst
        if head[1].dst != .index or head[1].a != next or head[2].a != next or
           defs.numberOf(f, head[0].b, 0) != Swag.U64.Max or defs.numberOf(f, head[2].b, 0) != 2 or
           head[3].b != head[2].dst or head[4].a != head[3].dst or head[4].type != .I32 or head[4].imm or
           head[5].a != head[4].dst or head[6].a != span or
           defs.numberOf(f, head[6].b, 1) != 0 or head[6].dst != first.dst or
           cond[0].b != head[2].dst or cond[1].type != .I64 or cond[1].dst != choose.dst or
           mul[0].a != span or mul[0].b != span or mul[1].a != mul[0].dst or
           none.dst != extra or defs.numberOf(f, none.a, 1) != 0 or defs.writes[extra] != 2 or
           costs[0].type != .I32 or costs[0].a != cond[0].dst or costs[0].imm or
           costs[1].a != costs[0].dst or costs[1].b != extra or
           costs[2].a != costs[0].dst or costs[2].b != score or
           costs[3].a != extra or costs[3].b != score or
           costs[4].a != costs[2].dst or costs[4].b != costs[3].dst or
           costs[5].a != costs[4].dst or defs.numberOf(f, costs[5].b, 1) != 0 or costs[5].dst != trapped.dst or
           test.a != score or test.b != .best or test.dst != better.dst or
           take[0].a != score or take[1].a != next or take[1].type != .I32 or take[2].a != take[1].dst or
           .source == .best or
           step.b != next or defs.numberOf(f, step.a, 1) != 0 or step.dst != repeat.dst
        {
            return false
        }

        let edges = defs.instructionOf(f, .edges)
        let data = defs.instructionOf(f, .costs)
        if not edges or not data
        {
            return false
        }

        let a = KeptCode.objectAt(places, edges, 33)
        let b = KeptCode.objectAt(places, data, 33)
        if a == NoValue or b == NoValue
        {
            return false
        }

        .capacity = Math.min(1_u64 << 30, (Math.min(places[a].size, places[b].size) - 1) / 4)
        reset(ref .temporary, f.values.count, false)
        for block in h until h + 8
        {
            let item = f.blocks[block]
            for at in item.first until item.first + item.count - 1
            {
                let v = f.code[at].dst
                if (v == .index and at != f.blocks[h].first + 1) or
                   (v == .best and at != f.blocks[h + 6].first) or
                   (v == .source and at != f.blocks[h + 6].first + 2)
                {
                    return false
                }

                if v != .index and v != .best and v != .source
                {
                    if v != extra and defs.isVariable[v]
                    {
                        return false
                    }

                    .temporary[v] = true
                }
            }
        }

        for v in [.edges, .costs, .bias, .lastA, .lastB] where .temporary[v] or v == .index or v == .best or v == .source
        {
            return false
        }

        for block, i in f.blocks where i < h or i > h + 7
        {
            for at in block.first until block.first + block.count
            {
                visitReads(f, ref f.code[at])
                {
                    if .temporary[deref operand]
                    {
                        return false
                    }
                }
            }
        }

        return true
    }

    mtd packed(f: *IrFunction, pos: u32, op: IrVector, a, b: u32, slot = 0_u8)->u32
    {
        return f.compute(ref f.code, packedInst(packedDetail(op, .I32, true, slot), a, b, pos))
    }

    mtd reduceHalf(f: *IrFunction, pos, values, lanes, distance: u32)->u32
    {
        let span = f.compute(ref f.code, packedInst(packedDetail(.Splat, .I32, false), distance, distance, pos))
        let pattern = f.compute(ref f.code, packedInst(packedDetail(.Xor, .I32, false), lanes, span, pos))
        let other = f.compute(ref f.code, packedInst(packedDetail(.PermuteLanes, .I32, false), values, pattern, pos))
        return f.compute(ref f.code, packedInst(packedDetail(.MinS, .I32, false), values, other, pos))
    }

    mtd emit(f: *IrFunction, h: u32)
    {
        let pos     = f.terminatorOf(h).position
        let done    = f.terminatorOf(h).a
        let entry   = f.addBlock()
        let init    = f.addBlock()
        let check   = f.addBlock()
        let group   = f.addBlock()
        let apply   = f.addBlock()
        let partial = f.addBlock()
        let finish  = f.addBlock()
        f.terminatorOf(h - 1).a = entry
        f.beginBlock(entry)
        let zero = f.constant(ref f.code, .I64, 0, pos)
        let eight = f.constant(ref f.code, .I64, 8, pos)
        let cap = f.constant(ref f.code, .I64, .capacity, pos)
        let inside = f.compute(ref f.code, IrInst{op: .LeU, type: .I64, a: .index, b: cap, position: pos})
        let wide = f.compute(ref f.code, IrInst{op: .LeU, type: .I64, a: eight, b: .index, position: pos})
        let ready = f.compute(ref f.code, IrInst{op: .And, type: .I8, a: inside, b: wide, position: pos})
        f.code.add({op: .Branch, dst: ready, a: init, b: h, position: pos})
        f.blocks[entry].count = cast(u32, f.code.count) - f.blocks[entry].first

        f.beginBlock(init)
        let limit = f.constant(ref f.code, .I64, 256, pos)
        let long = f.compute(ref f.code, IrInst{op: .LtU, type: .I64, a: limit, b: .index, position: pos})
        let lower = f.compute(ref f.code, IrInst{op: .Sub, type: .I64, a: .index, b: limit, position: pos})
        let floor = f.compute(ref f.code, IrInst{op: .Select, type: .I64, a: lower, b: zero, imm: long, position: pos})
        let stop = f.compute(ref f.code, IrInst{op: .Add, type: .I64, a: floor, b: eight, position: pos})
        let scale = f.constant(ref f.code, .I64, 2, pos)
        let one = f.constant(ref f.code, .I64, 1, pos)
        let start = f.compute(ref f.code, IrInst{op: .Sub, type: .I64, a: .index, b: one, position: pos})
        let empty = f.constant(ref f.code, .I32, Swag.S32.Max, pos)
        let oneLane = f.constant(ref f.code, .I32, 1, pos)
        let zeroWord = f.constant(ref f.code, .I32, 0, pos)
        let highBit = f.constant(ref f.code, .I32, 0x80000000, pos)
        let biasWord = f.constant(ref f.code, .I32, 0x00800000, pos)
        let boundWord = f.constant(ref f.code, .I32, 0x80FFFFFE, pos)
        let sentinel = .packed(f, pos, .Splat, empty, empty)
        let sign = .packed(f, pos, .Splat, highBit, highBit)
        let rangeBias = .packed(f, pos, .Splat, biasWord, biasWord)
        let rangeBound = .packed(f, pos, .Splat, boundWord, boundWord)
        let bias = .packed(f, pos, .Splat, .bias, .bias)
        var maskWord = .weight
        if .guarded
        {
            let lastLine = f.compute(ref f.code, IrInst{op: .Eq, type: .I64, a: .lastA, b: .lastB, position: pos})
            let fullMask = f.constant(ref f.code, .I32, Swag.U32.Max, pos)
            maskWord = f.compute(ref f.code, IrInst{op: .Select, type: .I32, a: zeroWord, b: fullMask, imm: lastLine, position: pos})
        }

        let weight = .packed(f, pos, .Splat, maskWord, maskWord)
        let zeroLanes = .packed(f, pos, .Splat, zeroWord, zeroWord)
        var lanes = .packed(f, pos, .Splat, zeroWord, zeroWord)
        for lane in 1 until 8
        {
            let v = f.constant(ref f.code, .I32, lane, pos)
            lanes = .packed(f, pos, .Insert, lanes, v, cast(u8, lane))
        }

        let pending = f.compute(ref f.code, IrInst{op: .Copy, type: .V256, a: sentinel, position: pos})
        let finished = f.constant(ref f.code, .I8, 0, pos)
        f.code.add({op: .Jump, dst: NoValue, a: check, position: pos})
        f.blocks[init].count = cast(u32, f.code.count) - f.blocks[init].first

        f.beginBlock(check)
        let more = f.compute(ref f.code, IrInst{op: .LeU, type: .I64, a: stop, b: .index, position: pos})
        f.code.add({op: .Branch, dst: more, a: group, b: finish, position: pos})
        f.blocks[check].count = cast(u32, f.code.count) - f.blocks[check].first

        f.beginBlock(group)
        let low = f.compute(ref f.code, IrInst{op: .Sub, type: .I64, a: .index, b: eight, position: pos})
        let offset = f.compute(ref f.code, IrInst{op: .Shl, type: .I64, a: low, b: scale, position: pos})
        let ea = f.compute(ref f.code, IrInst{op: .Add, type: .I64, a: .edges, b: offset, position: pos})
        let ca = f.compute(ref f.code, IrInst{op: .Add, type: .I64, a: .costs, b: offset, position: pos})
        let edges = f.compute(ref f.code, IrInst{op: .Load, type: .V256, a: ea, position: pos})
        let costs = f.compute(ref f.code, IrInst{op: .Load, type: .V256, a: ca, position: pos})
        let free = .packed(f, pos, .Add, edges, bias)
        let signs = .packed(f, pos, .SignMask, free, free)
        let negative = .packed(f, pos, .Gt, zeroLanes, free)
        let square = .packed(f, pos, .And, .packed(f, pos, .Mul, free, free), weight)
        let totals = .packed(f, pos, .Add, costs, square)

        // Signed 24-bit costs leave the low byte for the distance from
        // the start. Reserve the greatest key for lanes never visited.
        let biased = .packed(f, pos, .Add, totals, rangeBias)
        var outside = .packed(f, pos, .Gt, .packed(f, pos, .Xor, biased, sign), rangeBound)
        if .guarded
        {
            let changedCost = .packed(f, pos, .Xor, costs, totals)
            let changedTerm = .packed(f, pos, .Xor, square, totals)
            let overflow = .packed(f, pos, .And, changedCost, changedTerm)
            outside = .packed(f, pos, .Or, outside, overflow)
        }

        let relevant = .packed(f, pos, .AndNot, negative, outside)
        let missed = .packed(f, pos, .SignMask, relevant, relevant)

        // Negative positions must form a prefix of the vector. The
        // scalar scan handles mixed signs in any other arrangement.
        let nextMask = f.compute(ref f.code, IrInst{op: .Add, type: .I32, a: signs, b: oneLane, position: pos})
        let mixed = f.compute(ref f.code, IrInst{op: .And, type: .I32, a: signs, b: nextMask, position: pos})
        let unsafe = f.compute(ref f.code, IrInst{op: .Or, type: .I32, a: missed, b: mixed, position: pos})
        let fits = f.compute(ref f.code, IrInst{op: .Eq, type: .I32, a: unsafe, b: zeroWord, position: pos})
        f.code.add({op: .Branch, dst: fits, a: apply, b: finish, position: pos})
        f.blocks[group].count = cast(u32, f.code.count) - f.blocks[group].first

        f.beginBlock(apply)
        let key = f.compute(ref f.code, IrInst{op: .Sub, type: .I64, a: start, b: low, position: pos})
        let rank = f.compute(ref f.code, IrInst{op: .Truncate, type: .I32, a: key, position: pos})
        let ranks = .packed(f, pos, .Sub, .packed(f, pos, .Splat, rank, rank), lanes)
        let prices = .packed(f, pos, .Shl, totals, eight)
        let keys = .packed(f, pos, .Or, prices, ranks)
        var choose = packedInst(packedDetail(.Select, .I32, true), sentinel, keys, pos)
        choose.imm = negative
        let accepted = f.compute(ref f.code, choose)
        var update = packedInst(packedDetail(.MinS, .I32, true), pending, accepted, pos)
        update.dst = pending
        f.code.add(update)
        f.code.add({op: .Copy, type: .I64, dst: .index, a: low, position: pos})
        let stopped = f.compute(ref f.code, IrInst{op: .Ne, type: .I32, a: signs, b: zeroWord, position: pos})
        f.code.add({op: .Branch, dst: stopped, a: partial, b: check, position: pos})
        f.blocks[apply].count = cast(u32, f.code.count) - f.blocks[apply].first

        f.beginBlock(partial)
        let leading = f.compute(ref f.code, IrInst{op: .LeadingZeros, type: .I32, a: signs, position: pos})
        let thirtyOne = f.constant(ref f.code, .I32, 31, pos)
        let last = f.compute(ref f.code, IrInst{op: .Sub, type: .I32, a: thirtyOne, b: leading, position: pos})
        let missedAt = f.compute(ref f.code, IrInst{op: .ExtendU, type: .I64, a: last, position: pos})
        f.code.add({op: .Add, type: .I64, dst: .index, a: low, b: missedAt, position: pos})
        f.code.add({op: .Const, type: .I8, dst: finished, imm: 1, position: pos})
        f.code.add({op: .Jump, dst: NoValue, a: finish, position: pos})
        f.blocks[partial].count = cast(u32, f.code.count) - f.blocks[partial].first

        f.beginBlock(finish)
        let lowerHalf = f.compute(ref f.code, packedInst(packedDetail(.Extract, .V128, true, 0), pending, pending, pos))
        let upperHalf = f.compute(ref f.code, packedInst(packedDetail(.Extract, .V128, true, 1), pending, pending, pos))
        let joined = f.compute(ref f.code, packedInst(packedDetail(.MinS, .I32, false), lowerHalf, upperHalf, pos))
        let laneHalf = f.compute(ref f.code, packedInst(packedDetail(.Extract, .V128, true, 0), lanes, lanes, pos))
        let twoWord = f.constant(ref f.code, .I32, 2, pos)
        let pairs = .reduceHalf(f, pos, joined, laneHalf, twoWord)
        let reduced = .reduceHalf(f, pos, pairs, laneHalf, oneLane)
        let winner = f.compute(ref f.code, packedInst(packedDetail(.Extract, .I32, false), reduced, reduced, pos))
        let shift = f.constant(ref f.code, .I32, 8, pos)
        let mask = f.constant(ref f.code, .I32, 255, pos)
        let price = f.compute(ref f.code, IrInst{op: .ShrS, type: .I32, a: winner, b: shift, position: pos})
        let distance = f.compute(ref f.code, IrInst{op: .And, type: .I32, a: winner, b: mask, position: pos})
        let first = f.compute(ref f.code, IrInst{op: .Truncate, type: .I32, a: start, position: pos})
        let source = f.compute(ref f.code, IrInst{op: .Sub, type: .I32, a: first, b: distance, position: pos})
        let lowerCost = f.compute(ref f.code, IrInst{op: .LtS, type: .I32, a: price, b: .best, position: pos})
        let hasResult = f.compute(ref f.code, IrInst{op: .Ne, type: .I32, a: winner, b: empty, position: pos})
        let wins = f.compute(ref f.code, IrInst{op: .And, type: .I8, a: lowerCost, b: hasResult, position: pos})
        f.code.add({op: .Select, type: .I32, dst: .best, a: price, b: .best, imm: wins, position: pos})
        f.code.add({op: .Select, type: .I32, dst: .source, a: source, b: .source, imm: wins, position: pos})
        let atZero = f.compute(ref f.code, IrInst{op: .Eq, type: .I64, a: .index, b: zero, position: pos})
        let complete = f.compute(ref f.code, IrInst{op: .Or, type: .I8, a: finished, b: atZero, position: pos})
        f.code.add({op: .Branch, dst: complete, a: done, b: h, position: pos})
        f.blocks[finish].count = cast(u32, f.code.count) - f.blocks[finish].first
    }
}
