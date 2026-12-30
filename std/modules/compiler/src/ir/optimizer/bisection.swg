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

        let body = f.blocks[h]
        let last = add.type == .I32 ? 31_u64 : 63_u64
        let mask = f.code[body.first + 1]
        let sign = f.code[body.first + 2]
        let bias = f.code[body.first + 3]
        let mid  = f.code[body.first + 4]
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
