#global internal

using Core

// Accumulate a dot product as each row is committed. A row is written
// once, and the other vector is a separate array that stays unchanged.
// The operations of the reduction stay scalar and in index order.
struct RowDot
{
    private
    {
        code:   Array!{IrInst}
        rows:   RowCounter
        input:  u32
        output: u32
        starts: u32
        next:   u32
        entry:  u32
        head:   u32
        tail:   u32
    }
}

impl RowDot
{
    mtd run(f: *IrFunction, graph: *FlowGraph, places: [..] const KeptPlace)->bool
    {
        if places.count < 3 or f.isStrictFloat or f.blocks.count < 7
        {
            return false
        }

        for h in 5 until cast(u32, f.blocks.count)
        {
            let last = f.terminatorOf(h)
            if last.op != .Branch or
               last.a != h or
               last.b == h or
               f.blocks[h].count != 10 or
               f.code[f.blocks[h].first + 5].op != .MulF
            {
                continue
            }

            graph.build(f)
            graph.findLoops()
            let defs = graph.describeValues(f)
            if .flow(f, graph, h) and
               .consumer(f, defs, h) and
               .producer(f, defs) and
               .memory(f, graph, defs, places, .entry)
            {
                .replace(f, h)
                return true
            }
        }

        return false
    }
}

private impl RowDot
{
    // One entry, one row loop containing a scan that can be empty, then
    // a separate pass over all the rows in the same order.
    mtd flow(f: *IrFunction, graph: *const FlowGraph, h: u32)->bool
    {
        let enter = f.terminatorOf(h - 1)
        if enter.op != .Jump or
           enter.a != h or
           graph.predecessorsOf(h).count != 2 or
           graph.predecessorsOf(h - 1).count != 1
        {
            return false
        }

        .tail = graph.predecessorsOf(h - 1)[0]
        let store = f.terminatorOf(.tail)
        if store.op != .Branch or
           store.b != h - 1 or
           store.a == 0 or
           store.a >= .tail or
           .tail >= h - 1
        {
            return false
        }

        .head  = store.a
        .entry = .head - 1
        let start = f.terminatorOf(.entry)
        let loop  = graph.loopOf[.head]
        if start.op != .Jump or
           start.a != .head or
           graph.predecessorsOf(.head).count != 2 or
           loop == NoValue or
           graph.loops[loop].header != .head or
           not graph.isInLoop(.tail, loop) or
           graph.isInLoop(.entry, loop) or
           graph.isInLoop(h - 1, loop)
        {
            return false
        }

        // Both versions of a checked scan can reach the same store. No
        // other exit may leave the loop except for an existing trap.
        for i in cast(u32, f.blocks.count) where graph.isInLoop(i, loop)
        {
            for source in graph.predecessorsOf(i) where not graph.isInLoop(source, loop)
            {
                if i != .head or source != .entry
                {
                    return false
                }
            }

            if i == .tail
            {
                continue
            }

            let term = f.terminatorOf(i)
            if term.op != .Jump and term.op != .Branch
            {
                return false
            }

            for target in successorsOf(term)
            {
                if not graph.isInLoop(target, loop) and (f.blocks[target].count != 1 or f.terminatorOf(target).op != .Trap)
                {
                    return false
                }
            }

            let body = f.blocks[i]
            for at in body.first until body.first + body.count - 1
            {
                let op = f.code[at].op
                if op != .Load and traitsOf(op) & (.LoadsMemory | .Effect)
                {
                    return false
                }
            }
        }

        return true
    }

    mtd consumer(f: *IrFunction, defs: *const Definitions, h: u32)->bool
    {
        let init = f.blocks[h - 1]
        if init.count != 3 or not .rows.find(f, defs, h, h) or .rows.limit < 64
        {
            return false
        }

        let base = f.code[init.first]
        if base.op != .Copy or base.type != .F64 or defs.numberOf(f, base.a, 1) != 0
        {
            return false
        }

        let at      = f.blocks[h].first
        let scale   = f.code[at]
        let left    = f.code[at + 1]
        let a       = f.code[at + 2]
        let right   = f.code[at + 3]
        let b       = f.code[at + 4]
        let product = f.code[at + 5]
        let sum     = f.code[at + 6]
        if scale.op != .Shl or
           scale.a != .rows.value or
           defs.numberOf(f, scale.b, 0) != 3 or
           left.op != .Add or
           left.b != scale.dst or
           right.op != .Add or
           right.b != scale.dst or
           a.op != .Load or
           a.a != left.dst or
           a.type != .F64 or
           a.imm != 0 or
           b.op != .Load or
           b.a != right.dst or
           b.type != .F64 or
           b.imm != 0 or
           product.a != a.dst or
           product.b != b.dst or
           sum.op != .AddF or
           sum.a != base.dst or
           sum.b != product.dst or
           sum.dst != base.dst or
           defs.writes[base.dst] != 2
        {
            return false
        }

        .input  = left.a
        .output = right.a
        for i in at until at + 9
        {
            let v = f.code[i].dst
            if v != base.dst and v != .rows.value and defs.isVariable[v]
            {
                return false
            }
        }

        for ref inst, i in f.code where i < at or i >= at + 10
        {
            var escaped = false
            visitReads(f, inst)
            {
                let v = deref operand
                if v != base.dst and v != .rows.value and defs.block[v] == h
                {
                    escaped = true
                }
            }

            if escaped
            {
                return false
            }
        }

        return true
    }

    // Only the row store may affect memory. The two offsets read on
    // each turn are adjacent, so carry the second one to the next turn.
    mtd producer(f: *IrFunction, defs: *const Definitions)->bool
    {
        let init = f.blocks[.entry]
        let head = f.blocks[.head]
        let tail = f.blocks[.tail]
        if init.count != 2 or head.count < 10 or tail.count != 6
        {
            return false
        }

        let zero = f.code[init.first]
        let i    = zero.dst
        if zero.op != .Copy or
           zero.type != .I64 or
           defs.numberOf(f, zero.a, 1) != 0 or
           defs.writes[i] != 2
        {
            return false
        }

        let at   = head.first
        let step = f.code[at + 4]
        let next = f.code[at + 7]
        if f.code[at].op != .Copy or
           step.op != .Add or
           step.a != i or
           defs.numberOf(f, step.b, 0) != 1 or
           defs.writes[step.dst] != 1 or
           not offset(f, defs, at + 1, i) or
           not offset(f, defs, at + 5, step.dst) or
           f.code[at + 2].a != f.code[at + 6].a or
           defs.writes[next.dst] != 1
        {
            return false
        }

        .starts = f.code[at + 2].a
        .next   = next.dst
        let scale   = f.code[tail.first]
        let address = f.code[tail.first + 1]
        let store   = f.code[tail.first + 2]
        let copy    = f.code[tail.first + 3]
        let more    = f.code[tail.first + 4]
        return scale.op == .Shl and
               scale.a == i and
               defs.writes[scale.dst] == 1 and
               defs.numberOf(f, scale.b, 0) == 3 and
               address.op == .Add and
               address.a == .output and
               address.b == scale.dst and
               store.op == .Store and
               store.type == .F64 and
               store.a == address.dst and
               store.imm == 0 and
               copy.op == .Copy and
               copy.dst == i and
               copy.a == step.dst and
               more.op == .LtS and
               more.a == step.dst and
               defs.numberOf(f, more.b, 0) == .rows.limit and
               more.dst == f.terminatorOf(.tail).dst
    }

    func offset(f: *IrFunction, defs: *const Definitions, at, index: u32)->bool
    {
        let scale   = f.code[at]
        let address = f.code[at + 1]
        let load    = f.code[at + 2]
        return scale.op == .Shl and
               scale.a == index and
               defs.numberOf(f, scale.b, 0) == 2 and
               address.op == .Add and
               address.b == scale.dst and
               load.op == .Load and
               load.type == .I32 and
               load.a == address.dst and
               load.imm == 0
    }

    mtd memory(f: *IrFunction, graph: *const FlowGraph, defs: *const Definitions, places: [..] const KeptPlace, entry: u32)->bool
    {
        let x = defs.instructionOf(f, .input)
        let y = defs.instructionOf(f, .output)
        let z = defs.instructionOf(f, .starts)
        if x == null or
           y == null or
           z == null or
           not graph.dominates(defs.block[.input], entry) or
           not graph.dominates(defs.block[.starts], entry)
        {
            return false
        }

        // Keep the entire arrays within their respective objects, including
        // the extra offset at the end and the sentinel of each kept place.
        let a = KeptCode.objectAt(places, x, .rows.limit * 8 + 1)
        let b = KeptCode.objectAt(places, y, .rows.limit * 8 + 1)
        let c = KeptCode.objectAt(places, z, (.rows.limit + 1) * 4 + 1)
        return a != NoValue and b != NoValue and c != NoValue and b != a and b != c
    }

    mtd replace(f: *IrFunction, h: u32)
    {
        let at       = f.blocks[h].first
        let sum      = f.code[at + 6].dst
        let position = f.code[at + 5].position
        let acc      = f.addValue(.F64)
        let saved    = f.addValue(.I32)
        .code.clear()
        rewriteBlocks(f, ref .code)
        {
            let end = block.first + block.count - 1
            if index == h - 1
            {
                .code.add(IrInst{op: .Copy, type: .F64, dst: sum, a: acc, position: position})
                .code.add(IrInst{op: .Copy, type: .I64, dst: .rows.value, a: f.code[at + 8].b, position: position})
                .code.add(IrInst{op: .Jump, dst: NoValue, a: f.code[at + 9].b, position: position})
            }
            else
            {
                for j in block.first until end
                {
                    let inst = f.code[j]
                    if index == .head and j == block.first + 3
                    {
                        .code.add(IrInst{op: .Copy, type: .I32, dst: inst.dst, a: saved, position: inst.position})
                    }
                    else if index == .tail and j == block.first + 2
                    {
                        // Read the left operand before the store so it
                        // remains first in the product. Keep both roundings.
                        let address = f.compute(ref .code, IrInst{op: .Add, type: .I64, a: .input, b: f.code[block.first].dst, position: position})
                        let left    = f.compute(ref .code, IrInst{op: .Load, type: .F64, a: address, position: position})
                        .code.add(inst)
                        let product = f.compute(ref .code, IrInst{op: .MulF, type: .F64, a: left, b: inst.b, imm: RoundedFloat, position: position})
                        .code.add(IrInst{op: .AddF, type: .F64, dst: acc, a: acc, b: product, imm: RoundedFloat, position: position})
                        .code.add(IrInst{op: .Copy, type: .I32, dst: saved, a: .next, position: position})
                    }
                    else
                    {
                        .code.add(inst)
                    }
                }

                // The first row is unconditional, so this is still the
                // first read of the scan, with no intervening effects.
                if index == .entry
                {
                    .code.add(IrInst{op: .Const, type: .F64, dst: acc, imm: 0, position: position})
                    .code.add(IrInst{op: .Load, type: .I32, dst: saved, a: .starts, position: position})
                }

                .code.add(f.code[end])
            }
        }
    }
}
