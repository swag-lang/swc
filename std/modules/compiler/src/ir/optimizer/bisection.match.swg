#global #[Swag.StrictSafety]
#global internal

using Core

impl Bisection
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
}
