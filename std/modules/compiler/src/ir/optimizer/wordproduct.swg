#global internal

using Core

// Multiply an array of 32-bit words by one word, with a carry from
// low to high. Two successive steps are one wide product and an add.
struct WordProduct
{
    private
    {
        base:      u32
        factor:    u32
        index:     u32
        carry:     u32
        limit:     u32
        capacity:  u64
        temporary: Array!{bool}
    }
}

impl WordProduct
{
    mtd run(f: *IrFunction, graph: *FlowGraph, places: [..] const KeptPlace)->bool
    {
        for h in 1 until cast(u32, f.blocks.count)
        {
            if f.blocks[h].count != 12 or
               f.terminatorOf(h).op != .Branch or
               f.terminatorOf(h).a != h or
               f.terminatorOf(h).b == h
            {
                continue
            }

            graph.build(f)

            // The original loop gains separate inputs for the slow case
            // and the odd word. Leave it alone on subsequent runs.
            if graph.predecessorsOf(h).count != 2
            {
                continue
            }

            let defs = graph.describeValues(f)
            if not .matches(f, defs, places, h)
            {
                continue
            }

            for p in graph.predecessorsOf(h) where p != h
            {
                let term = f.terminatorOf(p)
                if (term.op == .Branch or term.op == .Jump) and term.a == h
                {
                    .emit(f, h, p)
                    return true
                }
            }
        }

        return false
    }
}

private impl WordProduct
{
    mtd matches(f: *IrFunction, defs: *const Definitions, places: [..] const KeptPlace, h: u32)->bool
    {
        let start = f.blocks[h].first
        let code  = f.code.toSlice()[start until start + 12]
        const Ops = [IrOp.Shl, .Add, .Load, .ExtendU, .Mul, .Add, .Truncate, .Store, .ShrU, .Add, .LtU, .Branch]
        for op, i in Ops where code[i].op != op
        {
            return false
        }

        .index  = code[0].a
        .base   = code[1].a
        .factor = code[4].b
        .carry  = code[5].a
        .limit  = code[10].b
        if .index == .carry or
           code[0].type != .I64 or
           defs.numberOf(f, code[0].b, 0) != 2 or
           code[1].b != code[0].dst or
           code[2].a != code[1].dst or
           code[2].type != .I32 or
           code[2].imm != 0 or
           code[3].a != code[2].dst or
           code[3].type != .I64 or
           code[4].a != code[3].dst or
           code[5].b != code[4].dst or
           code[6].a != code[5].dst or
           code[6].type != .I32 or
           code[7].a != code[1].dst or
           code[7].imm != 0 or
           code[7].b != code[6].dst or
           code[8].a != code[5].dst or
           code[8].dst != .carry or
           defs.numberOf(f, code[8].b, 0) != 32 or
           code[9].a != .index or
           code[9].dst != .index or
           defs.numberOf(f, code[9].b, 0) != 1 or
           code[10].a != .index or
           code[11].dst != code[10].dst
        {
            return false
        }

        let root = defs.instructionOf(f, .base)
        if not root
        {
            return false
        }

        let place = KeptCode.objectAt(places, root, 9)
        if place == NoValue
        {
            return false
        }

        .capacity = (places[place].size - 1) / 4

        // Only the carry and the index are available at the new exit.
        reset(ref .temporary, f.values.count, false)
        for k in 11_u32 where k != 7 and k != 8 and k != 9
        {
            let v = code[k].dst
            if defs.isVariable[v] or v == .carry or v == .index
            {
                return false
            }

            .temporary[v] = true
        }

        for v in [.base, .factor, .limit, code[0].b, code[8].b, code[9].b] where v == .index or v == .carry or .temporary[v]
        {
            return false
        }

        for block, i in f.blocks where i != h
        {
            for k in block.first until block.first + block.count
            {
                visitReads(f, ref f.code[k])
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

    mtd emit(f: *IrFunction, h, entry: u32)
    {
        let pos   = f.code[f.blocks[h].first].position
        let first = f.addBlock()
        let run   = f.addBlock()
        let tail  = f.addBlock()
        let done  = f.terminatorOf(h).b
        f.terminatorOf(entry).a = first
        f.beginBlock(first)

        // A 32-bit product plus the carry fits in 64 bits, with a
        // carry of at most 32 bits for the next step. Otherwise leave
        // the original modular operations and their order intact.
        let two      = f.constant(ref f.code, .I64, 2, pos)
        let zero     = f.constant(ref f.code, .I64, 0, pos)
        let max      = f.constant(ref f.code, .I64, 0xFFFFFFFF, pos)
        let capacity = f.constant(ref f.code, .I64, .capacity, pos)
        let mask     = f.constant(ref f.code, .I64, Swag.U64.Max - 1, pos)
        let end      = f.compute(ref f.code, IrInst{op: .And, type: .I64, a: .limit, b: mask, position: pos})
        let both     = f.compute(ref f.code, IrInst{op: .Or, type: .I64, a: .factor, b: .carry, position: pos})
        let fits     = f.compute(ref f.code, IrInst{op: .LeU, type: .I64, a: both, b: max, position: pos})
        let starts   = f.compute(ref f.code, IrInst{op: .Eq, type: .I64, a: .index, b: zero, position: pos})
        let long     = f.compute(ref f.code, IrInst{op: .LeU, type: .I64, a: two, b: .limit, position: pos})
        let inside   = f.compute(ref f.code, IrInst{op: .LeU, type: .I64, a: .limit, b: capacity, position: pos})
        let full     = f.compute(ref f.code, IrInst{op: .And, type: .I8, a: long, b: inside, position: pos})
        let ready    = f.compute(ref f.code, IrInst{op: .And, type: .I8, a: starts, b: fits, position: pos})
        let can      = f.compute(ref f.code, IrInst{op: .And, type: .I8, a: ready, b: full, position: pos})
        f.code.add(IrInst{op: .Branch, dst: can, a: run, b: h, position: pos})
        f.blocks[first].count = cast(u32, f.code.count) - f.blocks[first].first

        // Two consecutive words make one little-endian 64-bit value.
        // The high half gets exactly the carry out of the low addition.
        f.beginBlock(run)
        let off    = f.compute(ref f.code, IrInst{op: .Shl, type: .I64, a: .index, b: two, position: pos})
        let addr   = f.compute(ref f.code, IrInst{op: .Add, type: .I64, a: .base, b: off, position: pos})
        let word   = f.compute(ref f.code, IrInst{op: .Load, type: .I64, a: addr, b: NoValue, position: pos})
        let high   = f.compute(ref f.code, IrInst{op: .MulHigh, type: .I64, a: word, b: .factor, position: pos})
        let low    = f.compute(ref f.code, IrInst{op: .Mul, type: .I64, a: word, b: .factor, position: pos})
        let result = f.compute(ref f.code, IrInst{op: .Add, type: .I64, a: low, b: .carry, position: pos})
        let extra  = f.compute(ref f.code, IrInst{op: .LtU, type: .I64, a: result, b: .carry, position: pos})
        let up     = f.compute(ref f.code, IrInst{op: .ExtendU, type: .I64, a: extra, position: pos})
        f.code.add(IrInst{op: .Add, type: .I64, dst: .carry, a: high, b: up, position: pos})
        f.code.add(IrInst{op: .Store, type: .I64, dst: NoValue, a: addr, b: result, position: pos})
        f.code.add(IrInst{op: .Add, type: .I64, dst: .index, a: .index, b: two, position: pos})
        let more = f.compute(ref f.code, IrInst{op: .LtU, type: .I64, a: .index, b: end, position: pos})
        f.code.add(IrInst{op: .Branch, dst: more, a: run, b: tail, position: pos})
        f.blocks[run].count = cast(u32, f.code.count) - f.blocks[run].first

        f.beginBlock(tail)
        let last = f.compute(ref f.code, IrInst{op: .LtU, type: .I64, a: .index, b: .limit, position: pos})
        f.code.add(IrInst{op: .Branch, dst: last, a: h, b: done, position: pos})
        f.blocks[tail].count = cast(u32, f.code.count) - f.blocks[tail].first
    }
}
