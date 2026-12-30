#global internal

using Core

// In a binary heap, a descent chooses between two adjacent children. Use
// their index to hint at a cache line of descendants while the children
// are being compared. All reads and all guard edges remain in place.
struct HeapRead
{
    private
    {
        code:   Array!{IrInst}
        reads:  Array!{u32}
        base:   u32
        bits:   u64
        mask:   u64
        offset: u32
        pair:   u32
    }
}

impl HeapRead
{
    mtd run(f: *IrFunction, graph: *FlowGraph, places: [..] const KeptPlace)->bool
    {
        if places.count == 0 or f.isStrictFloat
        {
            return false
        }

        for h in 1 until cast(u32, f.blocks.count)
        {
            let block = f.blocks[h]
            if block.count != 3 or
               f.code[block.first].op != .Add or
               f.code[block.first].type != .I32 or
               f.code[block.first + 1].op != .LtS or
               f.code[block.first + 2].op != .Branch
            {
                continue
            }

            graph.build(f)
            graph.findLoops()
            for loop in graph.loops where loop.header == h
            {
                let defs  = graph.describeValues(f)
                let child = f.code[block.first]
                if defs.numberOf(f, child.b, 0) != 2 or f.code[block.first + 1].a != child.dst
                {
                    continue
                }

                for tail in graph.predecessorsOf(h) where tail > h and graph.dominates(h, tail)
                {
                    if .descent(f, defs, tail, child.a, places) and
                       .children(f, defs, graph, h, tail) and
                       .preferOrder(f, graph, defs, tail)
                    {
                        .insert(f)
                        return true
                    }
                }
            }
        }

        return false
    }
}

private impl HeapRead
{
    // At the latch, a child is copied to the parent and becomes the
    // parent of the next pair, at twice its index plus one and two.
    mtd descent(f: *IrFunction, defs: *const Definitions, tail, twice: u32, places: [..] const KeptPlace)->bool
    {
        let block = f.blocks[tail]
        if block.count < 9
        {
            return false
        }

        let end   = block.first + block.count
        let child = f.code[end - 4]
        if child.op != .Add or
           child.type != .I32 or
           child.a != twice or
           defs.numberOf(f, child.b, 0) != 1
        {
            return false
        }

        let step = f.code[end - 5]
        if step.dst != twice or (step.op != .Truncate and step.op != .Shl)
        {
            return false
        }

        let at = step.op == .Truncate ? end - 6 : end - 5
        if at < block.first + 4
        {
            return false
        }

        let scale  = f.code[at]
        let move   = f.code[at - 1]
        let copy   = f.code[at - 2]
        let dest   = f.code[at - 3]
        let stride = f.code[at - 4]
        if scale.op != .Shl or
           defs.numberOf(f, scale.b, 0) != 1 or
           (step.op == .Truncate and step.a != scale.dst) or
           move.op != .Copy or
           move.a != scale.a or
           copy.op != .MemCopy or
           dest.op != .Add or
           dest.dst != copy.a or
           stride.op != .Shl or
           stride.dst != dest.b
        {
            return false
        }

        .bits = defs.numberOf(f, stride.b, 0)
        if .bits < 3 or .bits > 5 or copy.imm != 1_u64 << .bits
        {
            return false
        }

        .base = dest.a
        let root   = defs.instructionOf(f, .base)
        let source = defs.instructionOf(f, copy.b)
        if root == null or source == null or source.op != .Add or source.a != .base
        {
            return false
        }

        let selected = defs.instructionOf(f, source.b)
        if selected == null or
           selected.op != .Shl or
           defs.numberOf(f, selected.b, 0) != .bits or
           not .sameIndex(f, defs, selected.a, move.a) or
           not .sameIndex(f, defs, stride.a, move.dst)
        {
            return false
        }

        const MinBytes = 1_u64 << 20
        let place = KeptCode.objectAt(places, root, MinBytes + 1)
        if place == NoValue
        {
            return false
        }

        // Even a negative or overflowing index must produce a valid
        // hint. Four times the masked byte offset stays within the
        // largest power of two covered by the object itself.
        let quarter = (places[place].size - 1) >> 2
        .mask = (1_u64 << (63 - Swag.leadingZeros(quarter))) - 1
        return true
    }

    mtd sameIndex(f: *IrFunction, defs: *const Definitions, wide, index: u32)->bool
    {
        if wide == index
        {
            return true
        }

        let extend = defs.instructionOf(f, wide)
        return extend != null and extend.op == .ExtendU and extend.a == index
    }

    mtd children(f: *IrFunction, defs: *const Definitions, graph: *const FlowGraph, h, tail: u32)->bool
    {
        for other in h + 1 until tail
        {
            let fields = f.blocks[other]
            let end    = fields.first + fields.count
            if fields.count < 4 or
               f.code[end - 4].op != .Load or
               f.code[end - 3].op != .Load or
               f.code[end - 2].op != .EqF or
               not graph.dominates(h, other)
            {
                continue
            }

            let addr  = defs.instructionOf(f, f.code[end - 3].a)
            let first = defs.instructionOf(f, f.code[end - 4].a)
            if addr == null or
               addr.op != .Add or
               addr.a != .base or
               first == null or
               first.op != .Add or
               first.a != .base
            {
                continue
            }

            let shifted = defs.instructionOf(f, addr.b)
            if shifted != null and
               shifted.op == .Shl and
               shifted.type == .I64 and
               defs.numberOf(f, shifted.b, 0) == .bits
            {
                .pair   = other
                .offset = addr.b
                return true
            }
        }

        return false
    }

    // Test the common descent before the tie. Both comparisons are
    // ordered and false for NaNs. Keeping the operands in the same
    // machine order lets the second branch reuse the first flags.
    mtd preferOrder(f: *IrFunction, graph: *const FlowGraph, defs: *const Definitions, tail: u32)->bool
    {
        for b in .pair + 1 until tail
        {
            let choose = f.terminatorOf(b)
            if choose.op != .Branch or
               choose.a != b + 1 or
               choose.b != b + 2 or
               choose.b >= tail or
               f.blocks[b].count < 2 or
               f.blocks[choose.b].count != 2 or
               graph.predecessorsOf(choose.b).count != 1 or
               graph.predecessorsOf(choose.a).count != 1
            {
                continue
            }

            let order = f.terminatorOf(choose.b)
            let i     = f.blocks[b].first + f.blocks[b].count - 2
            let j     = f.blocks[choose.b].first
            let eq    = f.code[i]
            let lt    = f.code[j]
            if eq.op != .EqF or
               lt.op != .LtF or
               eq.a != lt.a or
               eq.b != lt.b or
               choose.dst != eq.dst or
               order.op != .Branch or
               order.dst != lt.dst or
               order.a != tail or
               defs.isVariable[eq.dst] or
               defs.isVariable[lt.dst]
            {
                continue
            }

            countReads(f, ref .reads)
            if .reads[eq.dst] != 1 or .reads[lt.dst] != 1
            {
                continue
            }

            let tie = choose.a
            f.code[i]   = lt
            f.code[j]   = eq
            f.code[j].a = eq.b
            f.code[j].b = eq.a
            choose.dst  = lt.dst
            order.dst   = eq.dst
            choose.a    = tail
            order.a     = choose.b
            swap(ref f.blocks[tie], ref f.blocks[choose.b])
            choose.b = tie
            return true
        }

        return false
    }

    mtd insert(f: *IrFunction)
    {
        let at = f.blocks[.pair].first + f.blocks[.pair].count - 3
        .code.clear()
        rewriteBlocks(f, ref .code)
        {
            for j in block.first until block.first + block.count
            {
                .code.add(f.code[j])
                if j == at
                {
                    let pos     = f.code[j].position
                    let mask    = f.constant(ref .code, .I64, .mask, pos)
                    let part    = f.compute(ref .code, IrInst{op: .And, type: .I64, a: .offset, b: mask, position: pos})
                    let amount  = f.constant(ref .code, .I64, 2, pos)
                    let offset  = f.compute(ref .code, IrInst{op: .Shl, type: .I64, a: part, b: amount, position: pos})
                    let address = f.compute(ref .code, IrInst{op: .Add, type: .I64, a: .base, b: offset, position: pos})
                    .code.add(IrInst{op: .Prefetch, dst: NoValue, a: address, b: NoValue, position: pos})
                }
            }
        }
    }
}
