#global internal

using Core

// Follow a loop-carried sequence of shift/xor steps ahead of the loop.
// Only a hint is issued for the future address. The actual loads, stores,
// dependent choices and checks keep their original order.
struct ReadHint
{
    private
    {
        code:   Array!{IrInst}
        steps:  Array!{IrInst}
        rounds: u32
        state:  u32
        base:   u32
    }
}

impl ReadHint
{
    mtd run(f: *IrFunction, graph: *FlowGraph, places: [..] const KeptPlace)->bool
    {
        if places.count == 0
        {
            return false
        }

        for h in 1 until cast(u32, f.blocks.count)
        {
            let block = f.blocks[h]
            if block.count < 10 or
               (f.code[block.first].op != .Shl and f.code[block.first].op != .ShrU) or
               f.code[block.first + 1].op != .Xor
            {
                continue
            }

            let jump = f.terminatorOf(h - 1)
            if jump.op != .Jump or jump.a != h
            {
                continue
            }

            graph.build(f)
            graph.findLoops()
            for loop in graph.loops where loop.header == h
            {
                let defs = graph.describeValues(f)
                if graph.dominates(h - 1, h) and
                   .match(f, defs, h, places) and
                   .available(defs, graph, h - 1)
                {
                    .replace(f, h)
                    return true
                }
            }
        }

        return false
    }
}

private impl ReadHint
{
    // Every input of the extra instructions, including the constants
    // of the warm-up loop, must be available before entering the loop.
    mtd available(defs: *const Definitions, graph: *const FlowGraph, entry: u32)->bool
    {
        if not graph.dominates(defs.block[.base], entry)
        {
            return false
        }

        for inst in .steps where not graph.dominates(defs.block[inst.b], entry)
        {
            return false
        }

        return true
    }

    mtd match(f: *IrFunction, defs: *const Definitions, h: u32, places: [..] const KeptPlace)->bool
    {
        let block = f.blocks[h]
        .state = f.code[block.first].a
        let prev = f.blocks[h - 1]
        if defs.writes[.state] != 2 or
           prev.count < 2 or
           f.code[prev.first + prev.count - 2].op != .Load or
           f.code[prev.first + prev.count - 2].dst != .state
        {
            return false
        }

        let end = block.first + block.count - 1
        if not .recurrence(f, defs, block.first, end)
        {
            return false
        }

        return .address(f, defs, block.first + 2 * .rounds, end, places)
    }

    mtd recurrence(f: *IrFunction, defs: *const Definitions, first, end: u32)->bool
    {
        var at    = first
        var value = .state
        .steps.clear()
        while at + 1 < end
        {
            let shift = f.code[at]
            let mix   = f.code[at + 1]
            if (shift.op != .Shl and shift.op != .ShrU) or
               shift.type != .I64 or
               shift.a != value or
               defs.numberOf(f, shift.b, 64) >= 64 or
               mix.op != .Xor or
               mix.type != .I64 or
               mix.a != value or
               mix.b != shift.dst
            {
                return false
            }

            if defs.isVariable[shift.dst] or (mix.dst != .state and defs.isVariable[mix.dst])
            {
                return false
            }

            .steps.add(shift)
            value = mix.dst
            at    += 2
            if value == .state
            {
                break
            }
        }

        .rounds = cast(u32, .steps.count)
        return value == .state and .rounds >= 2 and .rounds <= 6
    }

    // Follow the single-input chain from the new state to the table.
    // Unsigned remainder is allowed only with a known nonzero divisor.
    mtd address(f: *IrFunction, defs: *const Definitions, at, end: u32, places: [..] const KeptPlace)->bool
    {
        var value = .state
        for j in at until end - 1
        {
            let inst = f.code[j]
            if inst.op == .Add and
               inst.type == .I64 and
               inst.b == value and
               .steps.count >= .rounds + 2
            {
                let load = f.code[j + 1]
                if load.op != .Load or load.a != inst.dst
                {
                    return false
                }

                .base = inst.a
                return .bounded(f, defs, places)
            }

            if inst.a != value or inst.type != .I64
            {
                continue
            }

            switch inst.op
            {
            case .ShrU, .Shl:
                if defs.numberOf(f, inst.b, 64) >= 64
                {
                    return false
                }

            case .RemU:
                if defs.numberOf(f, inst.b, 0) == 0
                {
                    return false
                }

            case .Add, .Mul:
                if defs.constantOf(f, inst.b) == null
                {
                    return false
                }

            default:
                continue
            }

            if defs.isVariable[inst.dst] or .steps.count >= .rounds + 10
            {
                return false
            }

            .steps.add(inst)
            value = inst.dst
        }

        return false
    }

    // The last two shifts bound every predicted byte offset, regardless
    // of the state, even beyond the last iteration. Avoid small tables.
    mtd bounded(f: *IrFunction, defs: *const Definitions, places: [..] const KeptPlace)->bool
    {
        let stride = .steps[.steps.count - 1]
        let index  = .steps[.steps.count - 2]
        if stride.op != .Shl or index.op != .ShrU
        {
            return false
        }

        let bits  = 64 - defs.numberOf(f, index.b, 64)
        let scale = defs.numberOf(f, stride.b, 64)
        if bits < 19 or bits + scale < 22 or bits + scale > 47 or not .wideKeys(f, defs)
        {
            return false
        }

        let base = defs.instructionOf(f, .base)
        return base != null and KeptCode.objectAt(places, base, (1_u64 << (bits + scale)) + 1) != NoValue
    }

    // A table that fits in cache, or one addressed by only a few keys,
    // costs more to prefetch than to read directly. Prefer a direct slice
    // of the state or many keys spread by a wide odd multiplier.
    mtd wideKeys(f: *IrFunction, defs: *const Definitions)->bool
    {
        let end = cast(u32, .steps.count) - 2
        if end == .rounds
        {
            return true
        }

        let mix = .steps[end - 1]
        if mix.op != .Mul
        {
            return false
        }

        let factor = defs.numberOf(f, mix.b, 0)
        if factor & 1 == 0 or factor < (1_u64 << 48)
        {
            return false
        }

        var at = .rounds
        if at < end - 1 and .steps[at].op == .ShrU and defs.numberOf(f, .steps[at].b, 64) <= 45
        {
            at += 1
        }

        if at < end - 1 and
           .steps[at].op == .RemU and
           defs.numberOf(f, .steps[at].b, 0) >= (1_u64 << 19)
        {
            at += 1
        }

        if at < end - 1 and .steps[at].op == .Add
        {
            at += 1
        }

        return at == end - 1
    }

    mtd advance(f: *IrFunction, state: u32)
    {
        for i in .rounds
        {
            var inst = .steps[i]
            inst.a = state
            let shifted = f.compute(ref .code, inst)
            .code.add(IrInst{op: .Xor, type: .I64, dst: state, a: state, b: shifted, position: inst.position})
        }
    }

    mtd replace(f: *IrFunction, h: u32)
    {
        // Cover a long miss with work from several independent iterations.
        // Keep the warm-up compact by emitting the recurrence just once.
        const Distance = 16
        let pos   = .steps[0].position
        let ahead = f.addValue(.I64)
        let count = f.addValue(.I64)
        let warm  = cast(u32, f.blocks.count)
        .code.clear()
        rewriteBlocks(f, ref .code)
        {
            let end = block.first + block.count - 1
            if index == h
            {
                .advance(f, ahead)
                var value = ahead
                for j in .rounds until cast(u32, .steps.count)
                {
                    var inst = .steps[j]
                    inst.a = value
                    value  = f.compute(ref .code, inst)
                }

                let address = f.compute(ref .code, IrInst{op: .Add, type: .I64, a: .base, b: value, position: pos})
                .code.add(IrInst{op: .Prefetch, dst: NoValue, a: address, b: NoValue, position: pos})
            }

            for j in block.first until end
            {
                .code.add(f.code[j])
            }

            if index == h - 1
            {
                .code.add(IrInst{op: .Copy, type: .I64, dst: ahead, a: .state, position: pos})
                .code.add(IrInst{op: .Const, type: .I64, dst: count, imm: Distance, position: pos})
                .code.add(IrInst{op: .Jump, dst: NoValue, a: warm, position: pos})
            }
            else
            {
                .code.add(f.code[end])
            }
        }

        discard f.addBlock()
        f.beginBlock(warm)
        .code.clear()
        .advance(f, ahead)
        for inst in .code
        {
            f.code.add(inst)
        }

        let one = f.constant(ref f.code, .I64, 1, pos)
        f.code.add(IrInst{op: .Sub, type: .I64, dst: count, a: count, b: one, position: pos})
        let zero = f.constant(ref f.code, .I64, 0, pos)
        let more = f.compute(ref f.code, IrInst{op: .Ne, type: .I64, a: count, b: zero, position: pos})
        f.code.add(IrInst{op: .Branch, dst: more, a: warm, b: h, position: pos})
        f.blocks[warm].count = cast(u32, f.code.count) - f.blocks[warm].first
    }
}
