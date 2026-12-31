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
