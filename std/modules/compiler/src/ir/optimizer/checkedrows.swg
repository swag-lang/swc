#global internal

using Core

// Compute a row of checked integer results before storing it. A failing lane leaves
// the whole row to the scalar loop, which writes the prefix and reports the first error.
struct CheckedRows
{
    private
    {
        defs:     maybe *const Definitions
        code:     Array!{IrInst}
        lanes:    Array!{u32}
        types:    Array!{IrType}
        first:    u32
        counter:  u32
        count:    u64
        lane:     IrType
        rowSize:  u32
        valid:    u32
        signs:    u32
        position: u32
        store:    u32
    }
}

private const MaxPairValues = 32

impl CheckedRows
{
    mtd run(function: *IrFunction, graph: *FlowGraph, places: [..] const KeptPlace)->bool
    {
        if places.count == 0 or graph.loops.isEmpty() or graph.predecessorsOf(0).count != 0
        {
            return false
        }

        for loop, i in graph.loops
        {
            let header = loop.header
            let last   = function.terminatorOf(header)
            if header == 0 or
               last.op != .Branch or
               (not isStop(function, last.a) and function.blocks[header].count != 2) or
               graph.predecessorsOf(header).count != 2
            {
                continue
            }

            let preds = graph.predecessorsOf(header)
            let entry = graph.loopOf[preds[0]] == i ? preds[1] : preds[0]
            let latch = preds[0] == entry ? preds[1] : preds[0]
            if function.terminatorOf(latch).op != .Branch or
               graph.loopOf[function.terminatorOf(latch).b] == i or
               graph.loopOf[entry] == i or
               graph.loopOf[latch] != i or
               function.terminatorOf(entry).op != .Jump
            {
                continue
            }

            .defs = graph.describeValues(function)
            if .matches(function, entry, header, latch) and .build(function, graph, places, header, latch)
            {
                var exit = NoValue
                // On longer streams a scalar tail costs less than keeping
                // addresses live across the branch out of the vector loop.
                if .isShort() and .count % .rowSize == 0 and .canFinish(function, graph, header)
                {
                    exit = function.terminatorOf(latch).b
                }

                .write(function, entry, header, exit)
                return true
            }
        }

        return false
    }
}

private impl CheckedRows
{
    mtd matches(function: *IrFunction, entry, header, latch: u32)->bool
    {
        let start = function.blocks[entry]
        let end   = function.blocks[latch]
        if start.count < 2 or end.count < 5
        {
            return false
        }

        let at   = end.first + end.count - 1
        let dest = function.code[at - 4]
        let step = function.code[at - 3]
        let copy = function.code[at - 2]
        let test = function.code[at - 1]
        let back = function.code[at]
        if dest.op != .Store or
           (dest.type < .I8 or dest.type > .I64) or
           dest.imm != 0 or
           step.op != .Add or
           step.type != .I64 or
           step.a != copy.dst or
           .defs!.numberOf(function, step.b, Swag.U64.Max) != 1 or
           copy.op != .Copy or
           copy.a != step.dst or
           (test.op != .LtS and test.op != .LtU) or
           test.type != .I64 or
           test.a != step.dst or
           back.op != .Branch or
           back.a != header or
           back.dst != test.dst or
           .defs!.writes[copy.dst] != 2 or
           .defs!.isVariable[step.dst] or
           .defs!.isVariable[test.dst]
        {
            return false
        }

        .lane    = dest.type
        .rowSize = 32 / sizeOf(.lane)
        .counter = copy.dst
        .count   = .defs!.numberOf(function, test.b, Swag.U64.Max)
        if .count < 4 * .rowSize or .count > Swag.U32.Max
        {
            return false
        }

        for index in start.first until start.first + start.count - 1
        {
            let init = function.code[index]
            if init.op == .Copy and init.type == .I64 and init.dst == .counter
            {
                return .defs.numberOf(function, init.a, Swag.U64.Max) == 0
            }
        }

        return false
    }

    mtd isShort()->bool => .count * sizeOf(.lane) <= 8192

    mtd emit(inst: IrInst)->u32
    {
        var item = inst
        item.dst      = .first + cast(u32, .types.count)
        item.position = .position
        .types.add(traitsOf(inst.op) & .Compares ? IrType.I8 : inst.type)
        .code.add(item)
        return item.dst
    }

    mtd packed(op: IrVector, a, b: u32)->u32
    {
        let lane   = op == .SignMask and .lane == .I16 ? IrType.I8 : .lane
        let detail = packedDetail(op, lane, true)
        return .emit(IrInst{op: .Packed, type: packedResult(detail), a: a, b: b, imm: a, detail: detail})
    }

    // A scalar address and a packed value can both come from an I64.
    // Only the former can feed a row load or store.
    mtd isAddress(value: u32)->bool
    {
        return .lanes[value] != NoValue and .types[.lanes[value] - .first] == .I64
    }

    mtd vector(value: u32)->u32
    {
        if .lanes[value] == NoValue
        {
            // All bits set is a valid 64-bit constant, also the sentinel of constant().
            if not .defs!.isConstant[value] or .defs.isVariable[value]
            {
                return NoValue
            }

            .lanes[value] = .packed(.Splat, value, value)
        }

        return .isAddress(value) ? NoValue : .lanes[value]
    }

    // The row has already checked these unsigned comparisons on every lane.
    mtd covers(function: *IrFunction, greater, lesser: u32, known: [..] const u32)->bool
    {
        if greater == lesser
        {
            return true
        }

        for at in known where function.code[at].a == greater and function.code[at].b == lesser
        {
            return true
        }

        let part = function.code[.defs!.at[lesser]]
        let base = part.op == .ShrU ? part.a : lesser
        if greater == base
        {
            return true
        }

        let scale = function.code[.defs.at[greater]]
        if scale.op == .Mul and scale.a == base
        {
            let factor = .defs.numberOf(function, scale.b, Swag.U64.Max)
            if factor > 0 and factor <= Swag.U32.Max
            {
                for at in known where function.code[at].b == base and .defs.numberOf(function, function.code[at].a, Swag.U64.Max) <= Swag.U32.Max / factor
                {
                    return true
                }
            }
        }

        return false
    }

    // Flipping bits can lower a sum by at most the mask. A checked x + y
    // therefore stays at least y after XOR with a mask no greater than x.
    mtd staysAbove(function: *IrFunction, value, floor: u32, known: [..] const u32)->bool
    {
        let bits = function.code[.defs!.at[value]]
        if bits.op != .Xor
        {
            return false
        }

        let sum = function.code[.defs.at[bits.a]]
        if sum.op != .Add or sum.b != floor and sum.a != floor
        {
            return false
        }

        for at in known
        {
            let test = function.code[at]
            if test.a == sum.dst and (test.b == sum.a or test.b == sum.b)
            {
                return .covers(function, sum.b == floor ? sum.a : sum.b, bits.b, known)
            }
        }

        return false
    }

    mtd build(function: *IrFunction, graph: *FlowGraph, places: [..] const KeptPlace, header, latch: u32)->bool
    {
        .code.clear()
        .types.clear()
        .first = cast(u32, function.values.count)
        reset(ref .lanes, function.values.count, NoValue)
        .valid = NoValue
        .signs = NoValue
        var block        = header
        var offset       = .lane == .I8 ? .counter : NoValue
        var displacement = offset
        var known: [8] u32
        var used         = 0_u32
        var checkSigns   = .isShort()
        var bias         = NoValue
        for _ in 8
        {
            let range = function.blocks[block]
            if range.count < 2 or range.count > 32
            {
                return false
            }

            let last = range.first + range.count - (block == latch ? 5_u32 : 2)
            for at in range.first until last
            {
                let inst = function.code[at]
                .position = inst.position
                if not writesValue(ref inst) or .defs!.isVariable[inst.dst]
                {
                    return false
                }

                if inst.type == .I64 and inst.op == .Shl and inst.a == .counter
                {
                    let shift = .defs!.numberOf(function, inst.b, Swag.U64.Max)
                    if shift > 3 or 1_u32 << shift != sizeOf(.lane)
                    {
                        return false
                    }

                    offset       = inst.dst
                    displacement = .emit(inst)
                }
                else if inst.type == .I64 and inst.op == .Add and offset != NoValue and inst.b == offset
                {
                    // All accesses start at a whole global and use the same index. Even an
                    // in-place update cannot change the inputs of a later lane.
                    if .defs!.isVariable[inst.a] or .defs.at[inst.a] == NoValue
                    {
                        return false
                    }

                    let base = function.code[.defs.at[inst.a]]
                    if base.op != .GlobalAddress or base.a == WholeData or base.detail != 0
                    {
                        return false
                    }

                    let index = KeptCode.findPlace(places, base.imm)
                    if index == NoValue or
                       places[index].offset != base.imm or
                       places[index].size < .count * sizeOf(.lane)
                    {
                        return false
                    }

                    var address = inst
                    address.b        = displacement
                    .lanes[inst.dst] = .emit(address)
                }
                else if inst.type != .lane or not .operation(function, inst)
                {
                    return false
                }
            }

            if block == latch
            {
                let store = function.code[last]
                .store = last
                if not .isAddress(store.a) or .lanes[store.b] == NoValue or .isAddress(store.b)
                {
                    return false
                }

                return .valid != NoValue or .signs != NoValue
            }

            let test   = function.code[last]
            let branch = function.code[last + 1]

            // A bounds check at the head may lead to code that formats a diagnostic.
            // The row and its last lane are both below the same exclusive limit.
            if block == header and
               last == range.first and
               test.op == .LeU and
               test.type == .I64 and
               test.b == .counter and
               .defs!.numberOf(function, test.a, Swag.U64.Max) == .count and
               not .defs!.isVariable[test.dst] and
               branch.dst == test.dst and
               graph.predecessorsOf(branch.b).count == 1
            {
                block = branch.b
                continue
            }

            if (test.op != .LtS and test.op != .LtU) or
               test.type != .lane or
               branch.op != .Branch or
               branch.dst != test.dst or
               .defs!.isVariable[test.dst] or
               not isStop(function, branch.a) or
               graph.predecessorsOf(branch.b).count != 1
            {
                return false
            }

            let a = .vector(test.a)
            let b = .vector(test.b)
            if a == NoValue or b == NoValue
            {
                return false
            }

            // The sign of an overflow expression is already the failure bit.
            // Other signed comparisons give that bit with packed greater-than.
            if test.op == .LtS
            {
                let failure = .defs!.numberOf(function, test.b, Swag.U64.Max) == 0 ? a : .packed(.Gt, b, a)
                .signs     = .signs == NoValue ? failure : .packed(.Or, .signs, failure)
                checkSigns = true
                block      = branch.b
                continue
            }

            // AVX2 has no unsigned minimum for 64-bit lanes. Flipping
            // both sign bits maps unsigned order to signed order.
            if .lane == .I64
            {
                var failure = b
                if .defs!.numberOf(function, test.a, Swag.U64.Max) != 0x7FFF_FFFF_FFFF_FFFF
                {
                    if bias == NoValue
                    {
                        let top = .literal(.I64, 0x8000_0000_0000_0000)
                        bias = .packed(.Splat, top, top)
                    }

                    failure = .packed(.Gt, .packed(.Xor, b, bias), .packed(.Xor, a, bias))
                }

                .signs = .signs == NoValue ? failure : .packed(.Or, .signs, failure)
                block  = branch.b
                continue
            }

            if .lane == .I32 and .staysAbove(function, test.a, test.b, known[until used])
            {
                block = branch.b
                continue
            }

            known[used] = last
            used        += 1

            // An unsigned word fits a signed word when its sign bit is clear.
            // One sign mask tests the whole row, including several conversions.
            // When only conversions need checking, keep the full comparisons
            // beyond 8 KiB per array. The sign mask alone slows streaming loads.
            let isCast = .defs!.numberOf(function, test.a, Swag.U64.Max) == (maskOf(.lane) >> 1)
            if isCast and checkSigns
            {
                .signs = .signs == NoValue ? b : .packed(.Or, .signs, b)
                block  = branch.b
                continue
            }

            checkSigns = checkSigns or not isCast

            // The trap edge tests a < b. Each safe lane has min(a, b) == b.
            let least = .packed(.MinU, a, b)
            let safe  = .packed(.Eq, least, b)
            .valid = .valid == NoValue ? safe : .packed(.And, .valid, safe)
            block  = branch.b
        }

        return false
    }

    mtd operation(function: *IrFunction, inst: IrInst)->bool
    {
        if inst.op == .Load and inst.imm == 0 and .isAddress(inst.a)
        {
            .lanes[inst.dst] = .emit(IrInst{op: .Load, type: .V256, a: .lanes[inst.a], b: NoValue})
            return true
        }

        const Ops     = [IrOp.Add, .Sub, .Mul, .And, .Or, .Xor, .Shl, .ShrU, .ShrS]
        const Vectors = [IrVector.Add, .Sub, .Mul, .And, .Or, .Xor, .Shl, .ShrU, .ShrS]
        for op, i in Ops where inst.op == op and acceptsLanes(Vectors[i], .lane)
        {
            let a = .vector(inst.a)
            if a == NoValue
            {
                return false
            }

            var b = NoValue
            if op == .Shl or op == .ShrU or op == .ShrS
            {
                let bits = .defs!.numberOf(function, inst.b, Swag.U64.Max)
                if bits >= sizeOf(.lane) * 8
                {
                    return false
                }

                b = .literal(.I64, bits)
            }
            else
            {
                b = .vector(inst.b)
            }

            if b == NoValue
            {
                return false
            }

            .lanes[inst.dst] = .packed(Vectors[i], a, b)
            return true
        }

        return false
    }

    mtd literal(type: IrType, bits: u64)->u32
    {
        return .emit(IrInst{op: .Const, type: type, a: NoValue, b: NoValue, imm: bits})
    }

    // Only constants feed splats. Build them once before entering the row,
    // including the sign bit used by each unsigned 64-bit comparison.
    mtd prepare(function: *IrFunction, row: u32)->u32
    {
        let start = cast(u32, function.code.count)
        var used  = 0_u32
        for inst in .code
        {
            if inst.op == .Const or inst.op == .Packed and vectorOpOf(inst.detail) == .Splat
            {
                function.code.add(inst)
            }
            else
            {
                .code[used] = inst
                used += 1
            }
        }

        .code.resize(used)
        if function.code.count == start
        {
            return row
        }

        let init = function.addBlock()
        function.code.add(IrInst{op: .Jump, dst: NoValue, a: row, b: NoValue, position: .position})
        function.blocks[init] = {start, cast(u32, function.code.count) - start}
        return init
    }

    // A row advances the counter to the same final value as the scalar
    // loop. Other loop results are available only on the scalar path.
    mtd canFinish(function: *IrFunction, graph: *FlowGraph, header: u32)->bool
    {
        let loop = graph.loopOf[header]
        let defs = unwrap .defs
        for index in graph.order where graph.loopOf[index] != loop
        {
            let block = function.blocks[index]
            for at in block.first until block.first + block.count
            {
                visitReads(function, ref function.code[at])
                {
                    let value = deref operand
                    if value != .counter and defs.at[value] != NoValue and graph.loopOf[defs.block[value]] == loop
                    {
                        return false
                    }
                }
            }
        }

        return true
    }

    // Pair adjacent rows under one branch. No store can run until both
    // masks pass, so a failure restarts at the first row in scalar order.
    mtd nextRow(mask: *u32, result: u32)->u32
    {
        var next: [MaxPairValues] u32
        for i in cast(u32, .types.count)
        {
            next[i] = .first + i
        }

        for i in .code.count
        {
            var inst = .code[i]
            if inst.op == .Load
            {
                inst.imm = 32
            }
            else if inst.op == .Packed
            {
                inst.a   = next[inst.a - .first]
                inst.b   = next[inst.b - .first]
                inst.imm = inst.a
            }
            else
            {
                continue
            }

            next[inst.dst - .first] = .emit(inst)
        }

        deref mask = .packed(.valid == NoValue ? .Or : .And, deref mask, next[deref mask - .first])
        return next[result - .first]
    }

    mtd write(function: *IrFunction, entry, header, exit: u32)
    {
        let row    = function.addBlock()
        let commit = function.addBlock()
        let init   = .prepare(function, row)
        function.terminatorOf(entry).a = init
        var mask = .valid
        if .signs != NoValue
        {
            mask = .valid == NoValue ? .signs : .packed(.AndNot, .signs, .valid)
        }

        // Reserve one scalar turn when needed, then pair only an even
        // number of complete rows so the scalar tail never grows.
        let rows   = (exit == NoValue ? .count - 1 : .count) / .rowSize
        let store  = function.code[.store]
        var second = NoValue
        if .isShort() and rows & 1 == 0 and .types.count <= MaxPairValues
        {
            second = .nextRow(ref mask, .lanes[store.b])
        }

        // SignMask extracts bytes for 16-bit lanes. Replicate each sign
        // into both bytes unless comparisons already filled the word.
        if .lane == .I16 and .signs != NoValue
        {
            mask = .packed(.ShrS, mask, .literal(.I64, 15))
        }

        let bits     = .packed(.SignMask, mask, mask)
        let all      = .rowSize >= 16 ? Swag.U32.Max : (1_u32 << .rowSize) - 1
        let expected = .literal(.I32, .valid == NoValue ? 0 : all)
        let holds    = .emit(IrInst{op: .Eq, type: .I32, a: bits, b: expected})
        .code.add(IrInst{op: .Branch, dst: holds, a: commit, b: header, position: .position})
        let size = cast(u32, .code.count)
        function.blocks[row] = {cast(u32, function.code.count), size}

        .code.add(IrInst{op: .Store, type: .V256, dst: NoValue, a: .lanes[store.a], b: .lanes[store.b], position: store.position})
        if second != NoValue
        {
            .code.add(IrInst{op: .Store, type: .V256, dst: NoValue, a: .lanes[store.a], b: second, imm: 32, position: store.position})
        }

        let width = second == NoValue ? .rowSize : .rowSize * 2
        let step  = .literal(.I64, width)
        .code.add(IrInst{op: .Add, type: .I64, dst: .counter, a: .counter, b: step, position: .position})

        let end  = .literal(.I64, exit == NoValue ? .count - width : .count)
        let more = .emit(IrInst{op: .LtU, type: .I64, a: .counter, b: end})
        .code.add(IrInst{op: .Branch, dst: more, a: row, b: exit == NoValue ? header : exit, position: .position})
        function.blocks[commit] = {cast(u32, function.code.count) + size, cast(u32, .code.count) - size}
        function.values.add(.types.toSlice())
        function.code.add(.code.toSlice())
    }
}
