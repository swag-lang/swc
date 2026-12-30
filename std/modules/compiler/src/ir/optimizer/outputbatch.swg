#global internal

using Core

// Separate a small buffer producer from a read-only walk over that buffer.
// Produce a batch on the stack, then replay each complete buffer and the
// corresponding global state before entering the original consumer.
struct OutputBatch
{
    private
    {
        writes: Array!{u8}
        local:  Array!{bool}
        first:  u32
        state:  u32
        source: u32
        bytes:  u32
    }
}

private const Batch  = 16_u32
private const Writer = 1_u8
private const Reader = 2_u8

impl OutputBatch
{
    mtd run(f: *IrFunction, graph: *FlowGraph, places: [..] const KeptPlace)->bool
    {
        if places.count == 0 or f.slots.isEmpty() or f.blocks.count < 8 or f.isStrictFloat
        {
            return false
        }

        for t in 6 until cast(u32, f.blocks.count)
        {
            let outer = f.terminatorOf(t)
            if outer.op != .Branch or outer.a == 0 or outer.a > t - 5 or outer.b <= t
            {
                continue
            }

            let h     = outer.a
            let inner = f.terminatorOf(h + 1)
            if inner.op != .Branch or
               inner.a != h + 1 or
               inner.b != h + 2 or
               f.terminatorOf(h).op != .Branch or
               f.terminatorOf(h).a != h + 1 or
               f.terminatorOf(h).b != h + 3 or
               f.terminatorOf(h - 1).op != .Jump or
               f.terminatorOf(h - 1).a != h or
               f.blocks[h + 2].count != 2 or
               f.terminatorOf(h + 2).op != .Jump or
               f.terminatorOf(h + 2).a != h + 3 or
               f.blocks[h + 3].count < 3
            {
                continue
            }

            if .matches(f, graph, places, h, t)
            {
                .emit(f, h, t)
                return true
            }
        }

        return false
    }
}

private impl OutputBatch
{
    mtd matches(f: *IrFunction, graph: *FlowGraph, places: [..] const KeptPlace, h, t: u32)->bool
    {
        graph.build(f)
        graph.forgetValues()
        let defs = graph.describeValues(f)
        var loop: RowCounter
        if not loop.find(f, defs, h, t, maximum: 1 << 30, type: .I32) or
           loop.limit < 256 or
           loop.limit % Batch != 0
        {
            return false
        }

        // A consumer may end in a trap. Replay restores its state before
        // evaluating any guard, even when a later turn is already saved.
        graph.findLoops()
        let owner = graph.loopOf[h]
        if owner == NoValue or
           graph.loops[owner].header != h or
           not graph.isInLoop(t, owner) or
           graph.isInLoop(f.terminatorOf(t).b, owner)
        {
            return false
        }

        for i in h until h + 4 where not graph.isInLoop(i, owner)
        {
            return false
        }

        for i in graph.order where graph.isInLoop(i, owner)
        {
            if i < h
            {
                return false
            }

            for p in graph.predecessorsOf(i)
            {
                if i == h ? p != h - 1 and p != t : not graph.isInLoop(p, owner) or (i <= h + 3 and p >= h + 3)
                {
                    return false
                }
            }

            if i >= h + 3 and i != t
            {
                let last = f.terminatorOf(i)
                if last.op != .Jump and last.op != .Branch
                {
                    return false
                }

                visitTargets(last)
                {
                    if not graph.isInLoop(deref target, owner) and
                       (f.blocks[deref target].count != 1 or f.terminatorOf(deref target).op != .Trap)
                    {
                        return false
                    }
                }
            }
        }

        let finish = f.blocks[h + 3].first
        let end    = f.code[finish]
        let close  = f.code[finish + 1]
        if end.op != .Add or
           end.type != .I64 or
           close.op != .Store or
           close.type != .I8 or
           close.imm != 0 or
           close.a != end.dst
        {
            return false
        }

        let base = defs.instructionOf(f, end.a)
        if base == null or
           base.op != .SlotAddress or
           base.imm != 0 or
           f.slots[base.a].isShown or
           not .privateBuffer(f, defs, base)
        {
            return false
        }

        .source = end.a
        .bytes  = f.slots[base.a].size
        if .bytes < 2 or .bytes > 16 or not .bounded(f, defs, end.b)
        {
            return false
        }

        // From zero, the loop writes at most the bytes before its terminator.
        let body = f.blocks[h + 1]
        if body.count < 5
        {
            return false
        }

        let at    = body.first + body.count - 2
        let test  = f.code[at]
        let step  = f.code[at - 1]
        let store = f.code[at - 2]
        let index = step.a
        if not isIntegerLess(test.op) or
           test.type != .I64 or
           test.a != index or
           test.b != end.b or
           test.dst != f.terminatorOf(h + 1).dst or
           step.op != .Add or
           step.dst != index or
           defs.numberOf(f, step.b, 0) != 1 or
           defs.writes[index] != 2 or
           store.op != .Store or
           store.type != .I8 or
           store.imm != 0
        {
            return false
        }

        let address = defs.instructionOf(f, store.a)
        if address == null or
           address.op != .Add or
           address.a != .source or
           address.b != index or
           defs.block[store.a] != h + 1
        {
            return false
        }

        let final = f.code[f.blocks[h + 2].first]
        if final.op != .Store or final.type != .I32 or final.imm != 0
        {
            return false
        }

        .state = final.a
        let home = defs.instructionOf(f, .state)
        if home == null or KeptCode.objectAt(places, home, 5) == NoValue
        {
            return false
        }

        .first = NoValue
        var resetIndex = false
        reset(ref .writes, f.values.count, 0_u8)
        for i in graph.order where graph.isInLoop(i, owner)
        {
            let block = f.blocks[i]
            for k in block.first until block.first + block.count
            {
                let inst = ref f.code[k]
                if i == h and
                   inst.op == .Copy and
                   inst.dst == index and
                   defs.numberOf(f, inst.a, 1) == 0
                {
                    resetIndex = true
                }

                let producer = i < h + 3 or (i == h + 3 and k < finish + 2)
                if writesValue(inst)
                {
                    .writes[inst.dst] |= producer ? Writer : Reader
                    if .writes[inst.dst] == (Writer | Reader)
                    {
                        return false
                    }
                }

                if inst.op == .Store
                {
                    if k == at - 2 or k == finish + 1 or k == f.blocks[h + 2].first
                    {
                        continue
                    }

                    if i != h or
                       .first != NoValue or
                       inst.a != .state or
                       inst.type != .I32 or
                       inst.imm != 0
                    {
                        return false
                    }

                    .first = k
                    continue
                }

                if inst.op == .Branch or inst.op == .Jump or (not producer and inst.op == .Load)
                {
                    continue
                }

                switch inst.op
                {
                case .Const, .Copy, .Add, .Sub, .Mul, .ShrU, .Shl, .And, .Or, .Xor,
                     .LtS, .LtU, .LeU, .Eq, .Ne, .ExtendU, .ExtendS, .Truncate:
                    break

                case .DivU, .RemU:
                    if defs.numberOf(f, inst.b, 0) == 0
                    {
                        return false
                    }

                default:
                    return false
                }
            }
        }

        if .first == NoValue or not resetIndex
        {
            return false
        }

        // Only the two memory writes pass data to the consumer. Neither
        // side sees temporary values computed by the other.
        for i in graph.order where graph.isInLoop(i, owner)
        {
            let block = f.blocks[i]
            for k in block.first until block.first + block.count
            {
                let opposite = i < h + 3 or (i == h + 3 and k < finish + 2) ? Reader : Writer
                visitReads(f, ref f.code[k])
                {
                    if .writes[deref operand] & opposite != 0
                    {
                        return false
                    }
                }
            }
        }

        return true
    }

    mtd bounded(f: *IrFunction, defs: *const Definitions, value: u32)->bool
    {
        let sum = defs.instructionOf(f, value)
        if sum == null or sum.op != .Add
        {
            return false
        }

        let extend = defs.instructionOf(f, sum.a)
        if extend == null or extend.op != .ExtendU
        {
            return false
        }

        let rem = defs.instructionOf(f, extend.a)
        if rem == null or rem.op != .RemU
        {
            return false
        }

        let limit = defs.numberOf(f, rem.b, 0)
        let extra = defs.numberOf(f, sum.b, 17)
        if limit == 0 or limit > .bytes or extra > .bytes - limit
        {
            return false
        }

        // Very short walks are cheaper than saving and restoring a buffer.
        return limit + extra - 1 >= 6
    }

    mtd privateBuffer(f: *IrFunction, defs: *const Definitions, base: *const IrInst)->bool
    {
        let at = defs.at[base.dst]
        if at + 1 >= f.code.count or
           f.code[at + 1].op != .MemZero or
           f.code[at + 1].a != base.dst or
           f.code[at + 1].imm != f.slots[base.a].size
        {
            return false
        }

        reset(ref .local, f.values.count, false)
        for ref inst in f.code where inst.op == .SlotAddress and inst.a == base.a
        {
            .local[inst.dst] = true
        }

        var changed = true
        while changed
        {
            changed = false
            for ref inst in f.code
            {
                visitReads(f, inst)
                {
                    if .local[deref operand]
                    {
                        if inst.op == .Copy or inst.op == .Add
                        {
                            if not .local[inst.dst]
                            {
                                .local[inst.dst] = true
                                changed = true
                            }
                        }
                        else if inst.op != .Load and
                                inst.op != .MemZero and
                                (inst.op != .Store or inst.b == deref operand)
                        {
                            return false
                        }
                    }
                }
            }
        }

        return true
    }
}

private impl OutputBatch
{
    mtd emit(f: *IrFunction, h, t: u32)
    {
        let finish = f.blocks[h + 3].first
        let pos    = f.code[finish].position
        let slot   = f.addSlot(Batch * 32, 16)
        let start  = f.addBlock()
        let put    = f.addBlock()
        let save   = f.addBlock()
        let replay = f.addBlock()
        let get    = f.addBlock()
        let more   = f.addBlock()
        let i      = f.addValue(.I64)
        let j      = f.addValue(.I64)
        f.terminatorOf(h - 1).a = start
        f.terminatorOf(h).b     = save
        f.terminatorOf(h + 2).a = save
        f.terminatorOf(t).a     = more

        f.beginBlock(start)
        let zero   = f.constant(ref f.code, .I64, 0, pos)
        let one    = f.constant(ref f.code, .I64, 1, pos)
        let limit  = f.constant(ref f.code, .I64, Batch, pos)
        let scale  = f.constant(ref f.code, .I64, 5, pos)
        let offset = f.constant(ref f.code, .I64, 16, pos)
        let base   = f.compute(ref f.code, IrInst{op: .SlotAddress, type: .I64, a: slot, position: pos})
        f.code.add(IrInst{op: .Copy, type: .I64, dst: i, a: zero, position: pos})
        f.code.add(IrInst{op: .Jump, dst: NoValue, a: put, position: pos})
        f.blocks[start].count = cast(u32, f.code.count) - f.blocks[start].first

        f.beginBlock(put)
        let ix   = f.compute(ref f.code, IrInst{op: .Shl, type: .I64, a: i, b: scale, position: pos})
        let dest = f.compute(ref f.code, IrInst{op: .Add, type: .I64, a: base, b: ix, position: pos})
        f.code[.first].a = dest
        f.code[f.blocks[h + 2].first].a = dest
        f.code.add(IrInst{op: .Jump, dst: NoValue, a: h, position: pos})
        f.blocks[put].count = cast(u32, f.code.count) - f.blocks[put].first

        f.beginBlock(save)
        for k in finish until finish + 2
        {
            let inst = f.code[k]
            f.code[k] = IrInst{op: .Nop, dst: NoValue}
            f.code.add(inst)
        }

        let buffer = f.compute(ref f.code, IrInst{op: .Add, type: .I64, a: dest, b: offset, position: pos})
        f.code.add(IrInst{op: .MemCopy, dst: NoValue, a: buffer, b: .source, imm: .bytes, position: pos})
        f.code.add(IrInst{op: .Add, type: .I64, dst: i, a: i, b: one, position: pos})
        let again = f.compute(ref f.code, IrInst{op: .LtU, type: .I64, a: i, b: limit, position: pos})
        f.code.add(IrInst{op: .Branch, dst: again, a: put, b: replay, position: pos})
        f.blocks[save].count = cast(u32, f.code.count) - f.blocks[save].first

        f.beginBlock(replay)
        f.code.add(IrInst{op: .Copy, type: .I64, dst: j, a: zero, position: pos})
        f.code.add(IrInst{op: .Jump, dst: NoValue, a: get, position: pos})
        f.blocks[replay].count = cast(u32, f.code.count) - f.blocks[replay].first

        f.beginBlock(get)
        let iy    = f.compute(ref f.code, IrInst{op: .Shl, type: .I64, a: j, b: scale, position: pos})
        let from  = f.compute(ref f.code, IrInst{op: .Add, type: .I64, a: base, b: iy, position: pos})
        let state = f.compute(ref f.code, IrInst{op: .Load, type: .I32, a: from, position: pos})
        f.code.add(IrInst{op: .Store, type: .I32, dst: NoValue, a: .state, b: state, position: pos})
        let saved = f.compute(ref f.code, IrInst{op: .Add, type: .I64, a: from, b: offset, position: pos})
        f.code.add(IrInst{op: .MemCopy, dst: NoValue, a: .source, b: saved, imm: .bytes, position: pos})
        f.code.add(IrInst{op: .Jump, dst: NoValue, a: h + 3, position: pos})
        f.blocks[get].count = cast(u32, f.code.count) - f.blocks[get].first

        f.beginBlock(more)
        f.code.add(IrInst{op: .Add, type: .I64, dst: j, a: j, b: one, position: pos})
        let next = f.compute(ref f.code, IrInst{op: .LtU, type: .I64, a: j, b: limit, position: pos})
        f.code.add(IrInst{op: .Branch, dst: next, a: get, b: start, position: pos})
        f.blocks[more].count = cast(u32, f.code.count) - f.blocks[more].first
    }
}
