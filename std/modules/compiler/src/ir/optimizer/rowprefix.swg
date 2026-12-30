#global internal

// Enter a row update on a vector boundary. Leave the leading scalar
// iterations in their original order, with the original exit check.
// Both rows have the same alignment, so the vector loop avoids split
// cache lines even when each row starts at a different column.
struct RowPrefix {}

impl RowPrefix
{
    mtd run(f: *IrFunction, graph: *FlowGraph)->bool
    {
        if f.isStrictFloat
        {
            return false
        }

        for h in 1 until cast(u32, f.blocks.count)
        {
            let block = f.blocks[h]
            if block.count != 10 or
               f.code[block.first].op != .Shl or
               f.code[block.first + 5].op != .MulAddF
            {
                continue
            }

            let enter = f.terminatorOf(h - 1)
            let last  = f.terminatorOf(h)
            if enter.op != .Jump or enter.a != h or last.op != .Branch or last.a != h or last.b == h
            {
                continue
            }

            graph.build(f)
            let defs = graph.describeValues(f)
            if graph.predecessorsOf(h).count == 2 and .rows(f, defs, block.first)
            {
                .peel(f, h, 32 / sizeOf(f.code[block.first + 5].type))
                return true
            }
        }

        return false
    }
}

private impl RowPrefix
{
    mtd rows(f: *IrFunction, defs: *const Definitions, first: u32)->bool
    {
        let update = f.code[first + 5]
        if update.type != .F32 and update.type != .F64
        {
            return false
        }

        let bytes = sizeOf(update.type)
        let scale = f.code[first]
        let step  = f.code[first + 7]
        let test  = f.code[first + 8]
        if scale.type != .I64 or
           defs.numberOf(f, scale.b, 0) != (bytes == 8 ? 3 : 2) or
           step.op != .Add or
           step.a != scale.a or
           step.dst != scale.a or
           defs.numberOf(f, step.b, 0) != 1 or
           (test.op != .LtS and test.op != .LtU) or
           test.a != scale.a or
           f.code[first + 9].dst != test.dst
        {
            return false
        }

        let limit = defs.numberOf(f, test.b, 0)
        if limit < 128 or limit & (32 / bytes - 1) != 0
        {
            return false
        }

        for i in [first + 1, first + 2]
        {
            let addr = f.code[i]
            if addr.op != .Add or addr.b != scale.dst
            {
                return false
            }

            let base = defs.instructionOf(f, addr.a)
            if base == null or base.op != .Add
            {
                return false
            }

            let root = defs.instructionOf(f, base.a)
            let row  = defs.instructionOf(f, base.b)
            if root == null or
               root.op != .GlobalAddress or
               root.detail != 0 or
               root.imm & 31 != 0 or
               row == null or
               not .aligned(f, defs, row)
            {
                return false
            }
        }

        let source = f.code[first + 3]
        let old    = f.code[first + 4]
        let store  = f.code[first + 6]
        return source.op == .Load and
               old.op == .Load and
               store.op == .Store and
               source.type == update.type and
               old.type == update.type and
               source.a == f.code[first + 2].dst and
               old.a == f.code[first + 1].dst and
               source.imm == 0 and
               old.imm == 0 and
               store.imm == 0 and
               (source.dst == update.a or source.dst == update.b) and
               old.dst == update.imm and
               store.a == old.a and
               store.b == update.dst
    }

    mtd aligned(f: *IrFunction, defs: *const Definitions, row: *const IrInst)->bool
    {
        if row.op != .Mul and row.op != .Shl
        {
            return false
        }

        let stride = defs.numberOf(f, row.b, 0)
        if row.op == .Shl
        {
            return stride >= 5 and stride < 64
        }

        return stride >= 32 and stride & 31 == 0
    }

    // The only new edge to the original loop comes from the alignment
    // test. On every other turn, copy one whole iteration and retest
    // alignment only if the original back edge would have been taken.
    mtd peel(f: *IrFunction, h: u32, lanes: u64)
    {
        let body   = f.blocks[h]
        let pos    = f.code[body.first].position
        let cursor = f.code[body.first].a
        let gate   = f.addBlock()
        let prefix = f.addBlock()
        f.terminatorOf(h - 1).a = gate
        f.beginBlock(gate)
        let mask  = f.constant(ref f.code, .I64, lanes - 1, pos)
        let low   = f.compute(ref f.code, IrInst{op: .And, type: .I64, a: cursor, b: mask, position: pos})
        let zero  = f.constant(ref f.code, .I64, 0, pos)
        let ready = f.compute(ref f.code, IrInst{op: .Eq, type: .I64, a: low, b: zero, position: pos})
        f.code.add(IrInst{op: .Branch, dst: ready, a: h, b: prefix, position: pos})
        f.blocks[gate].count = cast(u32, f.code.count) - f.blocks[gate].first
        f.beginBlock(prefix)
        for j in body.first until body.first + body.count
        {
            var inst = f.code[j]
            if inst.op == .Branch
            {
                inst.a = gate
            }

            f.code.add(inst)
        }

        f.blocks[prefix].count = body.count
    }
}
