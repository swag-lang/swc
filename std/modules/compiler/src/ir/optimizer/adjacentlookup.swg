#global internal

using Core

// A loop looks up two fields of each of two neighbouring indices.
// The second index becomes the first one on the next turn. Carry both
// fields across the store only when it cannot change any of those reads.
struct AdjacentLookup
{
    private
    {
        index:   u32
        offset:  u32
        limit:   u32
        field:   u32
        omitted: Array!{bool}
    }
}

impl AdjacentLookup
{
    mtd run(f: *IrFunction, graph: *FlowGraph, places: [..] const KeptPlace)->bool
    {
        if f.blocks.count < 8
        {
            return false
        }

        for h in 1 until cast(u32, f.blocks.count) - 6
        {
            if f.blocks[h].count != 10 or
               f.blocks[h + 6].count < 13 or
               f.terminatorOf(h + 6).op != .Branch or
               f.terminatorOf(h + 6).a != h
            {
                continue
            }

            graph.build(f)
            let defs = graph.describeValues(f)
            if .matches(f, graph, defs, places, h)
            {
                .emit(f, h)
                return true
            }
        }

        return false
    }
}

private impl AdjacentLookup
{
    // One arm loads field[index + offset] after comparing with limit.
    // The other gives a default. In a reused pair the load always won.
    mtd fieldOf(f: *IrFunction, defs: *const Definitions, start, key, load: u32)->bool
    {
        let sum    = f.code[start]
        let cmp    = f.code[start + 1]
        let branch = f.code[start + 2]
        let a      = f.blocks[load].first
        let other  = f.code[f.blocks[load + 1].first]
        return sum.op == .Add and
               sum.type == .I32 and
               sum.a == key and
               sum.b == .offset and
               cmp.op == .LtS and
               cmp.a == sum.dst and
               cmp.b == .limit and
               branch.op == .Branch and
               branch.dst == cmp.dst and
               branch.a == load and
               branch.b == load + 1 and
               .read(f, defs, a, sum.dst) and
               other.op == .Copy and
               other.dst == f.code[a + 3].dst and
               defs.writes[other.dst] == 2 and
               f.terminatorOf(load).op == .Jump and
               f.terminatorOf(load).a == load + 2 and
               f.terminatorOf(load + 1).op == .Jump and
               f.terminatorOf(load + 1).a == load + 2
    }

    mtd read(f: *IrFunction, defs: *const Definitions, start, key: u32)->bool
    {
        let widen = f.code[start]
        return widen.op == .ExtendU and
               widen.type == .I64 and
               widen.a == key and
               .atIndex(f, defs, start + 1, .field, widen.dst)
    }

    mtd atIndex(f: *IrFunction, defs: *const Definitions, start, base, index: u32)->bool
    {
        let scale = f.code[start]
        let addr  = f.code[start + 1]
        let load  = f.code[start + 2]
        return scale.op == .Shl and
               scale.type == .I64 and
               scale.a == index and
               defs.numberOf(f, scale.b, 0) == 2 and
               addr.op == .Add and
               addr.a == base and
               addr.b == scale.dst and
               load.op == .Load and
               load.type == .I32 and
               load.a == addr.dst and
               load.imm == 0
    }

    mtd matches(f: *IrFunction, graph: *const FlowGraph, defs: *const Definitions, places: [..] const KeptPlace, h: u32)->bool
    {
        let entry = f.blocks[h - 1]
        let tail  = f.blocks[h + 6]
        if entry.count < 2 or
           f.terminatorOf(h - 1).op != .Jump or
           f.terminatorOf(h - 1).a != h or
           graph.predecessorsOf(h).count != 2 or
           (f.terminatorOf(h + 6).b >= h and f.terminatorOf(h + 6).b <= h + 6)
        {
            return false
        }

        for count, i in [5_u32, 2, 3, 5, 2]
        {
            let at = h + 1 + cast(u32, i)
            if f.blocks[at].count != count or graph.predecessorsOf(at).count != (i == 2 ? 2 : 1)
            {
                return false
            }
        }

        let head  = f.blocks[h].first
        let end   = tail.first + tail.count
        let begin = f.code[entry.first + entry.count - 2]
        let back  = f.code[head]
        let step  = f.code[end - 3]
        let test  = f.code[end - 2]
        .index  = back.a
        .field  = f.code[tail.first + 2].a
        .limit  = f.code[head + 8].b
        .offset = f.code[head + 7].b
        if graph.predecessorsOf(h + 6).count != 2 or
           back.op != .Add or
           defs.numberOf(f, back.b, 0) != Swag.U64.Max or
           begin.op != .Copy or
           begin.dst != .index or
           defs.numberOf(f, begin.a, 0) != 1 or
           step.op != .Add or
           step.a != .index or
           step.dst != .index or
           defs.numberOf(f, step.b, 0) != 1 or
           defs.writes[.index] != 2 or
           test.op != .LtS or
           test.a != .index or
           f.code[end - 1].dst != test.dst
        {
            return false
        }

        let indices = f.code[head + 2].a
        let left    = f.code[head + 3].dst
        let right   = f.code[head + 6].dst
        let dest    = f.code[end - 5]
        let store   = f.code[end - 4]
        if not .atIndex(f, defs, head + 1, indices, back.dst) or
           not .atIndex(f, defs, head + 4, indices, .index) or
           not .fieldOf(f, defs, head + 7, left, h + 1) or
           not .fieldOf(f, defs, f.blocks[h + 3].first, right, h + 4) or
           not .read(f, defs, tail.first, left) or
           not .read(f, defs, tail.first + 4, right) or
           dest.op != .Add or
           dest.b != f.code[tail.first + 5].dst or
           store.op != .Store or
           store.type != .I32 or
           store.a != dest.dst or
           store.imm != 0
        {
            return false
        }

        let n = defs.numberOf(f, .limit, 0)
        if n < 128 or n >= 1 << 31 or defs.numberOf(f, test.b, 0) != n
        {
            return false
        }

        let a = defs.instructionOf(f, indices)
        let b = defs.instructionOf(f, .field)
        let c = defs.instructionOf(f, dest.a)
        if not a or not b or not c
        {
            return false
        }

        let bytes  = 4 * n + 1
        let source = KeptCode.objectAt(places, a, bytes)
        let table  = KeptCode.objectAt(places, b, bytes)
        let output = KeptCode.objectAt(places, c, bytes)
        return source != NoValue and
               table != NoValue and
               output != NoValue and
               output != source and
               output != table and
               .live(f, defs, h)
    }

    // The omitted definitions must not escape. Only the two fields are
    // recreated by the copies at the head of the short path.
    mtd live(f: *IrFunction, defs: *const Definitions, h: u32)->bool
    {
        let start = f.blocks[h].first
        let tail  = f.blocks[h + 6]
        let end   = tail.first + tail.count
        let x     = f.code[f.blocks[h + 1].first + 3].dst
        let y     = f.code[f.blocks[h + 4].first + 3].dst
        let prev  = f.code[tail.first + 3].dst
        reset(ref .omitted, f.values.count, false)
        for block in h until h + 7
        {
            let item = f.blocks[block]
            for i in item.first until item.first + item.count
            {
                let inst = ref f.code[i]
                if block == h + 6 and i >= tail.first + 8 and i < end - 5
                {
                    switch inst.op
                    {
                    case .Xor, .And, .Or, .Eq, .Ne, .Select, .Copy, .Add, .Sub, .LtS, .LtU: break
                    default: return false
                    }
                }

                if not writesValue(inst)
                {
                    continue
                }

                let v = inst.dst
                if v == .offset
                {
                    return false
                }

                if (block < h + 6 or i < tail.first + 8) and v != x and v != y and defs.isVariable[v]
                {
                    return false
                }

                if (block == h and (i < start + 4 or i >= start + 7)) or
                   block == h + 1 or
                   (block == h + 6 and i < tail.first + 4)
                {
                    .omitted[v] = v != x and v != prev
                }
            }
        }

        for block, j in f.blocks
        {
            if j == h or j == h + 1 or j == h + 2
            {
                continue
            }

            let skip = j == h + 6 ? 4_u32 : 0
            for i in block.first + skip until block.first + block.count
            {
                visitReads(f, ref f.code[i])
                {
                    if .omitted[deref operand]
                    {
                        return false
                    }
                }
            }
        }

        return true
    }

    mtd emit(f: *IrFunction, h: u32)
    {
        let start   = f.blocks[h].first
        let last    = f.blocks[h + 6].first
        let pos     = f.code[start].position
        let key     = f.code[start + 6].dst
        let shifted = f.code[f.blocks[h + 3].first].dst
        let x       = f.code[f.blocks[h + 1].first + 3].dst
        let y       = f.code[f.blocks[h + 4].first + 3].dst
        let prev    = f.code[last + 3].dst
        let next    = f.code[last + 7].dst

        // The first turn always runs normally. Before reusing the two
        // reads, prove that both keys were inside the table and that the
        // last store stayed in the separate output array. This also covers
        // a negative key or a sum that wrapped to a negative index.
        let check = f.addBlock()
        let fast  = cast(u32, f.blocks.count)
        for _ in 4
        {
            discard f.addBlock()
        }

        f.terminatorOf(h + 6).a = check
        f.beginBlock(check)
        let both = f.compute(ref f.code, IrInst{op: .Or, type: .I32, a: key, b: shifted, position: pos})
        let can  = f.compute(ref f.code, IrInst{op: .LtU, type: .I32, a: both, b: .limit, position: pos})
        f.code.add(IrInst{op: .Branch, dst: can, a: fast, b: h, position: pos})
        f.blocks[check].count = cast(u32, f.code.count) - f.blocks[check].first

        // Copy the second lookup and the consumer, keeping their order
        // and the original exit. Each back edge goes through the check.
        for j in 4_u32
        {
            let source = h + 3 + j
            let copy   = fast + j
            f.beginBlock(copy)
            if j == 0
            {
                f.code.add(IrInst{op: .Copy, type: .I32, dst: x, a: y, position: pos})
                f.code.add(IrInst{op: .Copy, type: .I32, dst: prev, a: next, position: pos})
                for k in 4_u32 until 7
                {
                    let ins = f.code[start + k]
                    f.code.add(ins)
                }
            }

            let block = f.blocks[source]
            let skip  = j == 3 ? 4_u32 : 0
            for k in block.first + skip until block.first + block.count
            {
                var ins = f.code[k]
                if j != 3 and k == block.first + block.count - 1
                {
                    visitTargets(ref ins)
                    {
                        deref target = fast + (deref target - (h + 3))
                    }
                }

                f.code.add(ins)
            }

            f.blocks[copy].count = cast(u32, f.code.count) - f.blocks[copy].first
        }
    }
}
