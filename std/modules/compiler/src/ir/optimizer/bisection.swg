#global internal

// In a bisection with zero as its lower endpoint, all midpoints are
// nonnegative as long as twice the initial upper endpoint minus one fits.
// Keep the signed division for longer intervals, where addition can wrap.
struct Bisection {}

impl Bisection
{
    mtd run(f: *IrFunction, graph: *FlowGraph)->bool
    {
        var changed = false
        let count   = cast(u32, f.blocks.count)
        for h in 1 until count
        {
            let end = f.terminatorOf(h)
            if h >= 3 and end.op == .Branch and end.a == h - 2 and .checked(f, graph, h - 2)
            {
                graph.forgetValues()
                changed = true
                continue
            }

            if end.op != .Branch or
               end.a != h or
               end.b == h or
               f.blocks[h].count < 11 or
               f.blocks[h].count > 24
            {
                continue
            }

            let enter = f.terminatorOf(h - 1)
            if enter.op != .Branch or enter.a != h or enter.b != end.b or f.blocks[h - 1].count < 3
            {
                continue
            }

            let body = f.blocks[h]
            let add  = f.code[body.first]
            if add.op != .Add or (add.type != .I32 and add.type != .I64) or add.a == add.b
            {
                continue
            }

            graph.build(f)
            let defs = graph.describeValues(f)
            if .matches(f, graph, defs, h, add)
            {
                .split(f, h, add)
                graph.forgetValues()
                changed = true
            }
        }

        return changed
    }
}

private impl Bisection
{
    mtd matches(f: *IrFunction, graph: *FlowGraph, defs: *const Definitions, h: u32, add: IrInst)->bool
    {
        for p in graph.predecessorsOf(h) where p != h and p != h - 1
        {
            return false
        }

        let entry = f.blocks[h - 1]
        let test  = f.code[entry.first + entry.count - 2]
        let low   = add.a
        let high  = add.b
        if test.op != .LtS or
           test.type != add.type or
           test.dst != f.terminatorOf(h - 1).dst or
           test.b != high or
           defs.numberOf(f, test.a, 1) != 0
        {
            return false
        }

        var zero = false
        for k in entry.first until entry.first + entry.count - 1
        {
            let inst = ref f.code[k]
            if writesValue(inst) and inst.dst == low
            {
                zero = inst.op == .Copy and inst.a == test.a
            }
        }

        if not zero
        {
            return false
        }

        return .kernel(f, defs, h, f.blocks[h].first + 1, add)
    }

    mtd kernel(f: *IrFunction, defs: *const Definitions, h, start: u32, add: IrInst)->bool
    {
        let low  = add.a
        let high = add.b
        let body = f.blocks[h]
        let last = add.type == .I32 ? 31_u64 : 63_u64
        let mask = f.code[start]
        let sign = f.code[start + 1]
        let bias = f.code[start + 2]
        let mid  = f.code[start + 3]
        if mask.op != .ShrS or
           mask.a != add.dst or
           mask.b != sign.b or
           sign.op != .ShrU or
           sign.a != mask.dst or
           defs.numberOf(f, sign.b, 0) != last or
           bias.op != .Add or
           bias.a != add.dst or
           bias.b != sign.dst or
           mid.op != .ShrS or
           mid.a != bias.dst or
           defs.numberOf(f, mid.b, 0) != 1
        {
            return false
        }

        let at    = body.first + body.count - 2
        let inc   = f.code[at - 3]
        let lower = f.code[at - 2]
        let upper = f.code[at - 1]
        let again = f.code[at]

        // If 0 <= low < high, then low <= mid < high. On the common
        // branch low becomes mid + 1, otherwise high becomes mid.
        if inc.op != .Add or
           inc.a != mid.dst or
           defs.numberOf(f, inc.b, 0) != 1 or
           lower.op != .Select or
           lower.dst != low or
           lower.a != inc.dst or
           lower.b != low or
           upper.op != .Select or
           upper.imm != lower.imm or
           upper.dst != high or
           upper.a != high or
           upper.b != mid.dst or
           again.op != .LtS or
           again.a != low or
           again.b != high or
           again.dst != f.terminatorOf(h).dst
        {
            return false
        }

        for k in body.first until at + 1
        {
            let inst = ref f.code[k]
            if not writesValue(inst) or
               isCall(inst.op) or
               (k != at - 2 and
                k != at - 1 and
                (inst.dst == low or inst.dst == high or defs.writes[inst.dst] != 1))
            {
                return false
            }
        }

        return true
    }

    mtd split(f: *IrFunction, h: u32, add: IrInst)
    {
        let body = f.blocks[h]
        let gate = f.addBlock()
        let cold = f.addBlock()
        let pos  = add.position
        f.terminatorOf(h - 1).a = gate
        f.beginBlock(gate)
        let limit = f.constant(ref f.code, add.type, add.type == .I32 ? 1_u64 << 30 : 1_u64 << 62, pos)
        let fits  = f.compute(ref f.code, IrInst{op: .LeU, type: add.type, a: add.b, b: limit, position: pos})
        f.code.add(IrInst{op: .Branch, dst: fits, a: h, b: cold, position: pos})
        f.blocks[gate].count = cast(u32, f.code.count) - f.blocks[gate].first
        f.beginBlock(cold)
        for k in body.first until body.first + body.count
        {
            let inst = f.code[k]
            f.code.add(inst)
        }

        f.blocks[cold].count   = body.count
        f.terminatorOf(cold).a = cold

        // Use the original sum without the bias. Any live copy of
        // an intermediate result keeps its original definition.
        f.code[body.first + 4].a = add.dst
    }
}

// Two guards can also separate the midpoint from the update. Test the
// current endpoints at entry, and leave the original guards in place
// for negative, unordered or oversized intervals.
private impl Bisection
{
    mtd checked(f: *IrFunction, graph: *FlowGraph, h: u32)->bool
    {
        let entry  = f.terminatorOf(h - 1)
        let first  = f.terminatorOf(h)
        let second = f.terminatorOf(h + 1)
        let tail   = f.terminatorOf(h + 2)
        if entry.op != .Branch or
           entry.a != h or
           entry.b != tail.b or
           first.op != .Branch or
           first.b != h + 1 or
           second.op != .Branch or
           second.b != h + 2 or
           f.terminatorOf(first.a).op != .Trap or
           f.terminatorOf(second.a).op != .Trap or
           f.blocks[h].count != 6 or
           f.blocks[h + 1].count != 7 or
           f.blocks[h + 2].count < 5 or
           f.blocks[h + 2].count > 20
        {
            return false
        }

        let i        = f.blocks[h].first
        let add      = f.code[i]
        let x        = f.code[i + 1]
        let y        = f.code[i + 2]
        let both     = f.code[i + 3]
        let negative = f.code[i + 4]
        if add.op != .Add or
           add.type != .I32 or
           add.a == add.b or
           x.op != .Xor or
           x.a != add.a or
           x.b != add.dst or
           y.op != .Xor or
           y.a != add.b or
           y.b != add.dst or
           both.op != .And or
           both.a != x.dst or
           both.b != y.dst or
           negative.op != .LtS or
           negative.a != both.dst or
           negative.dst != first.dst
        {
            return false
        }

        let j      = f.blocks[h + 1].first
        let extend = f.code[j + 4]
        let out    = f.code[j + 5]
        if (extend.op != .ExtendU and extend.op != .ExtendS) or
           extend.type != .I64 or
           extend.a != f.code[j + 3].dst or
           out.op != .LeU or
           out.b != extend.dst or
           out.dst != second.dst
        {
            return false
        }

        graph.build(f)
        let defs  = graph.describeValues(f)
        let limit = defs.numberOf(f, out.a, 0)
        if limit == 0 or
           limit > 1 << 30 or
           defs.numberOf(f, negative.b, 1) != 0 or
           not .kernel(f, defs, h + 2, j, add)
        {
            return false
        }

        for block in h until h + 3
        {
            for p in graph.predecessorsOf(block)
            {
                if p != block - 1 and (block != h or p != h + 2)
                {
                    return false
                }
            }

            if block != h + 2
            {
                let b = f.blocks[block]
                for k in b.first until b.first + b.count - 1
                {
                    let inst = ref f.code[k]
                    if inst.dst == add.a or inst.dst == add.b or defs.writes[inst.dst] != 1
                    {
                        return false
                    }
                }
            }
        }

        let gate = f.addBlock()
        let fast = f.addBlock()
        let pos  = add.position
        f.terminatorOf(h - 1).a = gate
        f.beginBlock(gate)
        let bound  = f.constant(ref f.code, .I32, limit, pos)
        let sorted = f.compute(ref f.code, IrInst{op: .LtU, type: .I32, a: add.a, b: add.b, position: pos})
        let small  = f.compute(ref f.code, IrInst{op: .LeU, type: .I32, a: add.b, b: bound, position: pos})
        let inside = f.compute(ref f.code, IrInst{op: .And, type: .I8, a: sorted, b: small, position: pos})
        f.code.add(IrInst{op: .Branch, dst: inside, a: fast, b: h, position: pos})
        f.blocks[gate].count = cast(u32, f.code.count) - f.blocks[gate].first
        f.beginBlock(fast)
        for block in h until h + 3
        {
            let b = f.blocks[block]
            for k in b.first until b.first + b.count - 1
            {
                var inst = f.code[k]
                if k == j + 3
                {
                    inst.a = add.dst
                }

                f.code.add(inst)
            }
        }

        var next = deref f.terminatorOf(h + 2)
        next.a = fast
        f.code.add(next)
        f.blocks[fast].count = cast(u32, f.code.count) - f.blocks[fast].first
        return true
    }
}
