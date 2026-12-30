#global internal

using Core

// Fold the part of an integer reduction that remains unchanged between
// turns. The combiner must be associative and the only writes between
// sweeps must be to a bounded initial part of the arrays.
struct ReductionSuffix
{
    private
    {
        parts:  Array!{ReductionPart}
        locals: Array!{bool}
        map:    Array!{u32}
        code:   Array!{IrInst}
    }
}

private struct ReductionPart
{
    value:   u32
    test:    u32
    update:  u32
    add:     bool
    maximum: bool
    order:   IrOp
}

impl ReductionSuffix
{
    mtd run(f: *IrFunction, graph: *FlowGraph, places: [..] const KeptPlace)->bool
    {
        if places.count == 0 or f.blocks.count < 5
        {
            return false
        }

        for h in 1 until cast(u32, f.blocks.count) - 2
        {
            let outer = f.terminatorOf(h + 2)
            let inner = f.terminatorOf(h + 1)
            let entry = f.terminatorOf(h - 1)
            let seed  = f.terminatorOf(h)
            if outer.op != .Branch or outer.a != h or (outer.b >= h and outer.b <= h + 2) or
               inner.op != .Branch or inner.a != h + 1 or inner.b != h + 2 or
               entry.op != .Jump or entry.a != h or seed.op != .Jump or seed.a != h + 1
            {
                continue
            }

            graph.build(f)
            if graph.predecessorsOf(h).count != 2 or
               graph.predecessorsOf(h + 1).count != 2 or
               graph.predecessorsOf(h + 2).count != 1
            {
                continue
            }

            let defs = graph.describeValues(f)
            var counter: RowCounter
            if not counter.find(f, defs, h + 1, h + 1) or counter.limit < 512
            {
                continue
            }

            let prefix = .prefix(f, defs, places, h + 2, counter.limit)
            if prefix and .matches(f, defs, places, h, counter)
            {
                .emit(f, h, counter, prefix)
                return true
            }
        }

        return false
    }
}

private impl ReductionSuffix
{
    // Round up the recomputed prefix to a whole vector. Even stores into
    // other globals must name valid bytes and have an independent bound.
    mtd prefix(f: *IrFunction, defs: *const Definitions, places: [..] const KeptPlace, t: u32, limit: u64)->u64
    {
        let block = f.blocks[t]
        var count = 0_u64
        for at in block.first until block.first + block.count - 1
        {
            let inst = ref f.code[at]
            if inst.op != .Store
            {
                if not isTotalInteger(inst) and not isIntegerLess(inst.op)
                {
                    return 0
                }

                continue
            }

            let address = defs.instructionOf(f, inst.a)
            if inst.type != .I32 or inst.imm != 0 or not address or address.op != .Add
            {
                return 0
            }

            let base  = defs.instructionOf(f, address.a)
            let shift = defs.instructionOf(f, address.b)
            if not base or not shift or shift.op != .Shl or defs.numberOf(f, shift.b, 0) != 2
            {
                return 0
            }

            let offset = defs.instructionOf(f, shift.a)
            let mask   = offset and offset.op == .ExtendU ? defs.instructionOf(f, offset.a) : offset
            if not mask or mask.op != .And
            {
                return 0
            }

            let largest = defs.numberOf(f, mask.b, NoValue)
            if largest >= limit / 16 or KeptCode.objectAt(places, base, (largest + 1) * 4 + 1) == NoValue
            {
                return 0
            }

            count = Math.max(count, (largest + 32) & ~31_u64)
        }

        return count
    }

    mtd matches(f: *IrFunction, defs: *const Definitions, places: [..] const KeptPlace, h: u32, counter: RowCounter)->bool
    {
        let seed = f.blocks[h]
        for at in seed.first until seed.first + seed.count - 1
        {
            let item = ref f.code[at]
            if item.op == .Load
            {
                let base = defs.instructionOf(f, item.a)
                if item.type != .I32 or item.imm > 1 << 20 or not base or
                   KeptCode.objectAt(places, base, item.imm + 5) == NoValue
                {
                    return false
                }
            }
            else if not isTotalInteger(item)
            {
                return false
            }
        }

        .parts.clear()
        reset(ref .locals, f.values.count, false)
        let body = f.blocks[h + 1]
        for at in body.first until body.first + body.count - 1
        {
            let inst = ref f.code[at]
            if inst.op == .Load
            {
                if inst.type != .I32 or sweepPlace(f, defs, places, h + 1, counter, inst) == NoValue
                {
                    return false
                }
            }
            else if not isTotalInteger(inst) and not isIntegerLess(inst.op) and inst.op != .Select
            {
                return false
            }

            .locals[inst.dst] = true
            if at < counter.step and defs.isVariable[inst.dst] and not .addPart(f, defs, h, at)
            {
                return false
            }
        }

        if .parts.count == 0
        {
            return false
        }

        for block, index in f.blocks
        {
            for at in block.first until block.first + block.count
            {
                visitReads(f, ref f.code[at])
                {
                    let v = deref operand
                    if index == h + 1
                    {
                        if not .locals[v] and (defs.isVariable[v] or defs.block[v] >= h)
                        {
                            return false
                        }

                        for part in .parts where v == part.value and at != part.test and at != part.update
                        {
                            return false
                        }
                    }
                    else if .locals[v]
                    {
                        var keeps = false
                        for part in .parts
                        {
                            keeps = keeps or v == part.value or (part.add and v == f.code[part.test].dst)
                        }

                        if not keeps
                        {
                            return false
                        }
                    }
                }
            }
        }

        return true
    }

    mtd addPart(f: *IrFunction, defs: *const Definitions, h, at: u32)->bool
    {
        let inst  = f.code[at]
        let value = inst.dst
        if inst.type != .I32 or defs.writes[value] != 2
        {
            return false
        }

        var initialized = false
        let seed = f.blocks[h]
        for i in seed.first until seed.first + seed.count - 1
        {
            let init = f.code[i]
            if init.op == .Copy and init.dst == value
            {
                initialized = true
            }
        }

        if not initialized
        {
            return false
        }

        let input = inst.op == .Copy ? inst.a : cast(u32, inst.imm)
        let test  = defs.instructionOf(f, input)
        if not test or defs.block[input] != h + 1 or defs.at[input] >= at
        {
            return false
        }

        if inst.op == .Copy and test.op == .Add and (test.a == value) != (test.b == value)
        {
            .parts.add({value: value, test: defs.at[input], update: at, add: true})
            return true
        }

        if inst.op != .Select or not isIntegerLess(test.op) or
           not ((test.a == inst.a and test.b == inst.b) or (test.a == inst.b and test.b == inst.a)) or
           (inst.a == value) == (inst.b == value)
        {
            return false
        }

        .parts.add({value: value, test: defs.at[input], update: at, maximum: test.a == inst.b, order: test.op})
        return true
    }

    mtd emit(f: *IrFunction, h: u32, counter: RowCounter, prefix: u64)
    {
        reset(ref .map, f.values.count, NoValue)
        let body = f.blocks[h + 1]
        let last = body.first + body.count - 1
        let pos  = f.code[last].position
        for at in body.first until last
        {
            let old = f.code[at].dst
            .map[old] = f.addValue(f.values[old])
        }

        let setup = f.addBlock()
        let sweep = f.addBlock()
        f.terminatorOf(h - 1).a = setup
        f.beginBlock(setup)
        f.code.add({op: .Const, dst: .map[counter.value], type: .I64, imm: prefix, position: pos})
        for part in .parts
        {
            var identity = 0_u64
            if not part.add
            {
                if part.order == .LtS
                {
                    identity = part.maximum ? 0x80000000_u64 : 0x7fffffff_u64
                }
                else if not part.maximum
                {
                    identity = 0xffffffff_u64
                }
            }

            f.code.add({op: .Const, dst: .map[part.value], type: .I32, imm: identity, position: pos})
        }

        f.code.add({op: .Jump, dst: NoValue, a: sweep, position: pos})
        f.blocks[setup].count = cast(u32, f.code.count) - f.blocks[setup].first

        f.beginBlock(sweep)
        for at in body.first until last + 1
        {
            var inst = f.code[at]
            visitReads(f, ref inst)
            {
                let name = .map[deref operand]
                if name != NoValue
                {
                    deref operand = name
                }
            }

            if at == last
            {
                inst.a = sweep
                inst.b = h
            }
            else
            {
                inst.dst = .map[inst.dst]
            }

            f.code.add(inst)
        }

        f.blocks[sweep].count = cast(u32, f.code.count) - f.blocks[sweep].first
        .code.clear()
        var shorter = NoValue
        rewriteBlocks(f, ref .code)
        {
            let stop = block.first + block.count
            for at in block.first until stop
            {
                var inst = f.code[at]
                if index == h and at + 1 == stop
                {
                    shorter = f.constant(ref .code, .I64, prefix, pos)
                    for part in .parts
                    {
                        let lhs = part.value
                        let rhs = .map[lhs]
                        if part.add
                        {
                            .code.add({op: .Add, type: .I32, dst: lhs, a: lhs, b: rhs, position: pos})
                        }
                        else
                        {
                            let yes = f.compute(ref .code, IrInst{op: part.order, type: .I32, a: lhs, b: rhs, position: pos})
                            .code.add({op: .Select, type: .I32, dst: lhs, a: part.maximum ? rhs : lhs, b: part.maximum ? lhs : rhs, imm: yes, position: pos})
                        }
                    }
                }
                else if at + 1 == last
                {
                    inst.b = shorter
                }

                .code.add(inst)
            }
        }
    }
}
