#global internal

using Core

// Two scans stop on opposite sides of a pivot and exchange the two words.
// A bit marks every word that stops its scan, including an equal word.
// Take the marks in scan order while the two windows are disjoint.
struct PartitionScan
{
    private
    {
        base:    u32
        pivot:   u32
        limit:   u64
        left:    ScanSide
        right:   ScanSide
        written: Array!{u32}
    }
}

private struct ScanSide
{
    cursor:    u32
    address:   u32
    word:      u32
    backwards: bool
}

impl PartitionScan
{
    mtd run(f: *IrFunction, graph: *FlowGraph, places: [..] const KeptPlace)->bool
    {
        if f.blocks.count < 8
        {
            return false
        }

        for h in 1 until cast(u32, f.blocks.count) - 6
        {
            let checked = f.blocks[h].count == 2
            let width   = checked ? 3_u32 : 2
            let last    = h + 2 * width + 2
            if last >= f.blocks.count or
               not scanSize(f, h, checked) or
               not scanSize(f, h + width, checked) or
               f.terminatorOf(h - 1).op != .Branch or
               f.terminatorOf(h - 1).a != h or
               f.terminatorOf(last).op != .Branch or
               f.terminatorOf(last).a != h
            {
                continue
            }

            graph.build(f)
            let defs = graph.describeValues(f)
            if .matches(f, graph, defs, places, h, width)
            {
                .emit(f, h)
                return true
            }
        }

        return false
    }
}

private func scanSize(f: *IrFunction, h: u32, checked: bool)->bool
{
    if checked
    {
        return f.blocks[h].count == 2 and f.blocks[h + 1].count == 5 and f.blocks[h + 2].count == 4
    }

    return f.blocks[h].count == 5 and f.blocks[h + 1].count == 7
}

private impl ScanSide
{
    mtd init(f: *IrFunction, first: u32)
    {
        .cursor  = f.code[first].a
        .address = f.code[first + 1].dst
        .word    = f.code[first + 2].dst
    }

    mtd step(f: *IrFunction, defs: *const Definitions, start: u32)->bool
    {
        let add  = f.code[start]
        let copy = f.code[start + 1]
        return add.op == .Add and
               add.type == .I64 and
               add.a == .cursor and
               defs.numberOf(f, add.b, 0) == (.backwards ? Swag.U64.Max : 1) and
               copy.op == .Copy and
               copy.a == add.dst and
               copy.dst == .cursor
    }

    mtd reads(f: *IrFunction, defs: *const Definitions, first, index, base, pivot, again, done: u32)->bool
    {
        let scale  = f.code[first]
        let addr   = f.code[first + 1]
        let load   = f.code[first + 2]
        let test   = f.code[first + 3]
        let branch = f.code[first + 4]
        return scale.op == .Shl and
               scale.a == index and
               defs.numberOf(f, scale.b, 0) == 2 and
               addr.op == .Add and
               addr.a == base and
               addr.b == scale.dst and
               addr.dst == .address and
               load.op == .Load and
               load.type == .I32 and
               load.a == .address and
               load.imm == 0 and
               load.dst == .word and
               test.op == .LtU and
               test.a == (.backwards ? pivot : .word) and
               test.b == (.backwards ? .word : pivot) and
               branch.op == .Branch and
               branch.dst == test.dst and
               branch.a == again and
               branch.b == done
    }

    // Keep the original bounds failure and the order in which the
    // scans can reach it. Each vector window fits both these guards.
    mtd guard(f: *IrFunction, defs: *const Definitions, at, index, block: u32, limit: u64)->bool
    {
        let test = f.code[at]
        let jump = f.code[at + 1]
        return test.op == .LeU and
               test.type == .I64 and
               test.b == index and
               defs.numberOf(f, test.a, 0) == limit and
               jump.op == .Branch and
               jump.dst == test.dst and
               jump.b == block and
               f.blocks[jump.a].count == 1 and
               f.terminatorOf(jump.a).op == .Trap
    }

    mtd scan(f: *IrFunction, defs: *const Definitions, h, base, pivot, width: u32, limit: u64)->bool
    {
        let first = f.blocks[h + width - 2].first
        let again = f.blocks[h + width - 1].first
        .init(f, first)
        if width == 3
        {
            return .guard(f, defs, f.blocks[h].first, .cursor, h + 1, limit) and
                   .reads(f, defs, first, .cursor, base, pivot, h + 2, h + 3) and
                   .step(f, defs, again) and
                   .guard(f, defs, again + 2, f.code[again].dst, h + 1, limit)
        }

        return .reads(f, defs, first, .cursor, base, pivot, h + 1, h + 2) and
               .step(f, defs, again) and
               .reads(f, defs, again + 2, f.code[again].dst, base, pivot, h + 1, h + 2)
    }
}

private impl PartitionScan
{
    mtd ordered(f: *IrFunction, block: u32)->bool
    {
        let at   = f.blocks[block].first
        let test = f.code[at]
        return f.blocks[block].count == 2 and
               test.op == .LeS and
               test.type == .I64 and
               test.a == .left.cursor and
               test.b == .right.cursor and
               f.code[at + 1].op == .Branch and
               f.code[at + 1].dst == test.dst
    }

    mtd exchange(f: *IrFunction, defs: *const Definitions, at: u32)->bool
    {
        let first = f.blocks[at].first
        let a     = f.code[first]
        let b     = f.code[first + 1]
        return a.op == .Store and
               a.type == .I32 and
               a.a == .left.address and
               a.b == .right.word and
               a.imm == 0 and
               b.op == .Store and
               b.type == .I32 and
               b.a == .right.address and
               b.b == .left.word and
               b.imm == 0 and
               .left.step(f, defs, first + 2) and
               .right.step(f, defs, first + 4) and
               f.terminatorOf(at).op == .Jump and
               f.terminatorOf(at).a == at + 1
    }

    mtd matches(f: *IrFunction, graph: *const FlowGraph, defs: *const Definitions, places: [..] const KeptPlace, h, width: u32)->bool
    {
        let first = f.blocks[h + width - 2].first
        if f.code[first + 1].op != .Add or f.code[first + 3].op != .LtU
        {
            return false
        }

        .base  = f.code[first + 1].a
        .pivot = f.code[first + 3].b
        let root = defs.instructionOf(f, .base)
        if not root
        {
            return false
        }

        let place = KeptCode.objectAt(places, root, 4 * 65 + 1)
        if place == NoValue
        {
            return false
        }

        .limit = (places[place].size - 1) / 4

        .left.backwards  = false
        .right.backwards = true
        if not .left.scan(f, defs, h, .base, .pivot, width, .limit) or not .right.scan(f, defs, h + width, .base, .pivot, width, .limit)
        {
            return false
        }

        let end = h + 2 * width + 2
        if f.blocks[end - 1].count != 7 or
           not .ordered(f, end - 2) or
           not .ordered(f, end) or
           f.terminatorOf(end - 2).a != end - 1 or
           f.terminatorOf(end - 2).b != end or
           not .exchange(f, defs, end - 1) or
           (f.terminatorOf(end).b >= h and f.terminatorOf(end).b <= end)
        {
            return false
        }

        for i in h to end
        {
            let pair = width == 2 ? i != end - 1 : i == h or i == h + 1 or i == h + 4 or i == end
            if graph.predecessorsOf(i).count != (pair ? 2 : 1)
            {
                return false
            }
        }

        return .live(f, h, end, width == 3)
    }

    // Only the two cursors cross from the fast path to the scalar scans.
    // The addresses and words must not share a temporary with a step,
    // a test or the other scan. Both pivot and array must stay put.
    mtd live(f: *IrFunction, h, end: u32, checked: bool)->bool
    {
        reset(ref .written, f.values.count, 0)
        for k in h to end
        {
            let block = f.blocks[k]
            for i in block.first until block.first + block.count where writesValue(ref f.code[i])
            {
                .written[f.code[i].dst] += 1
            }
        }

        if .written[.base] != 0 or .written[.pivot] != 0
        {
            return false
        }

        if .written[.left.cursor] != 2 or .written[.right.cursor] != 2 or .left.cursor == .right.cursor
        {
            return false
        }

        for v in [.left.address, .right.address, .left.word, .right.word] where .written[v] != (checked ? 1 : 2)
        {
            return false
        }

        .written[.left.cursor]  = 0
        .written[.right.cursor] = 0
        for block, i in f.blocks where i < h or i > end
        {
            for at in block.first until block.first + block.count
            {
                visitReads(f, ref f.code[at])
                {
                    if .written[deref operand] != 0
                    {
                        return false
                    }
                }
            }
        }

        return true
    }
}

private impl PartitionScan
{
    mtd vec(f: *IrFunction, pos: u32, op: IrVector, a, b: u32, type: IrType = .I32, selector: u8 = 0)->u32
    {
        return f.compute(ref f.code, packedInst(packedDetail(op, type, true, selector), a, b, pos))
    }

    mtd address(f: *IrFunction, pos, index, two: u32)->u32
    {
        let scale = f.compute(ref f.code, IrInst{op: .Shl, type: .I64, a: index, b: two, position: pos})
        return f.compute(ref f.code, IrInst{op: .Add, type: .I64, a: .base, b: scale, position: pos})
    }

    mtd move(f: *IrFunction, pos, mask, cursor: u32, backwards: bool)->u32
    {
        let bit  = f.compute(ref f.code, IrInst{op: .TrailingZeros, type: .I32, a: mask, position: pos})
        let step = f.compute(ref f.code, IrInst{op: .ExtendU, type: .I64, a: bit, position: pos})
        return f.compute(ref f.code, IrInst{op: backwards ? .Sub : .Add, type: .I64, a: cursor, b: step, position: pos})
    }

    mtd clear(f: *IrFunction, pos, mask, minus: u32)
    {
        let less = f.compute(ref f.code, IrInst{op: .Add, type: .I32, a: mask, b: minus, position: pos})
        f.code.add(IrInst{op: .And, type: .I32, dst: mask, a: mask, b: less, position: pos})
    }

    mtd branch(f: *IrFunction, pos, block, test, yes, no: u32)
    {
        f.code.add(IrInst{op: .Branch, dst: test, a: yes, b: no, position: pos})
        f.blocks[block].count = cast(u32, f.code.count) - f.blocks[block].first
    }

    mtd emit(f: *IrFunction, h: u32)
    {
        let pos     = f.code[f.blocks[h].first].position
        let left    = .left.cursor
        let right   = .right.cursor
        let entry   = f.addBlock()
        let check   = f.addBlock()
        let ready   = f.addBlock()
        let scan    = f.addBlock()
        let empty   = f.addBlock()
        let first   = f.addBlock()
        let second  = f.addBlock()
        let change  = f.addBlock()
        let advance = f.addBlock()
        let more    = f.addBlock()
        f.terminatorOf(h - 1).a = entry

        // Never start a vector load unless both cursors are in range.
        // The signed distance can wrap for malformed inputs, but cannot
        // then pass both unsigned bounds as well.
        f.beginBlock(entry)
        let threshold = f.constant(ref f.code, .I64, 64, pos)
        let gap       = f.compute(ref f.code, IrInst{op: .Sub, type: .I64, a: right, b: left, position: pos})
        let enough    = f.compute(ref f.code, IrInst{op: .LeS, type: .I64, a: threshold, b: gap, position: pos})
        .branch(f, pos, entry, enough, check, h)

        f.beginBlock(check)
        let limit  = f.constant(ref f.code, .I64, .limit, pos)
        let low    = f.compute(ref f.code, IrInst{op: .LtU, type: .I64, a: left, b: limit, position: pos})
        let high   = f.compute(ref f.code, IrInst{op: .LtU, type: .I64, a: right, b: limit, position: pos})
        let inside = f.compute(ref f.code, IrInst{op: .And, type: .I8, a: low, b: high, position: pos})
        .branch(f, pos, check, inside, ready, h)

        f.beginBlock(ready)
        let two      = f.constant(ref f.code, .I64, 2, pos)
        let seven    = f.constant(ref f.code, .I64, 7, pos)
        let eight    = f.constant(ref f.code, .I64, 8, pos)
        let lanes    = f.constant(ref f.code, .I64, 16, pos)
        let zero     = f.constant(ref f.code, .I32, 0, pos)
        let minus    = f.constant(ref f.code, .I32, 0xFFFFFFFF, pos)
        let bits     = f.constant(ref f.code, .I32, 255, pos)
        let stop     = f.constant(ref f.code, .I32, 256, pos)
        let sign     = f.constant(ref f.code, .I32, 0x80000000, pos)
        let signBits = .vec(f, pos, .Splat, sign, sign)
        let reverse  = f.constant(ref f.code, .I64, 0x0001020304050607, pos)
        let bytes    = .vec(f, pos, .Splat, reverse, reverse, .I64)
        let order    = .vec(f, pos, .WidenU, bytes, bytes, .I32, 4)
        let biased   = f.compute(ref f.code, IrInst{op: .Xor, type: .I32, a: .pivot, b: sign, position: pos})
        let pivot    = .vec(f, pos, .Splat, biased, biased)
        f.code.add(IrInst{op: .Jump, dst: NoValue, a: scan, position: pos})
        f.blocks[ready].count = cast(u32, f.code.count) - f.blocks[ready].first

        // Reverse the upper window so both scans visit the lowest bit
        // first. The sign bit converts each unsigned comparison to signed.
        f.beginBlock(scan)
        let base    = f.compute(ref f.code, IrInst{op: .Sub, type: .I64, a: right, b: seven, position: pos})
        let front   = .address(f, pos, left, two)
        let back    = .address(f, pos, base, two)
        let x       = f.compute(ref f.code, IrInst{op: .Load, type: .V256, a: front, b: NoValue, position: pos})
        let y       = f.compute(ref f.code, IrInst{op: .Load, type: .V256, a: back, b: NoValue, position: pos})
        let a       = .vec(f, pos, .Xor, x, signBits, .I64)
        let b       = .vec(f, pos, .Xor, .vec(f, pos, .PermuteWide, y, order), signBits, .I64)
        let lt      = .vec(f, pos, .Gt, pivot, a)
        let gt      = .vec(f, pos, .Gt, b, pivot)
        let skipsA  = .vec(f, pos, .SignMask, lt, lt)
        let skipsB  = .vec(f, pos, .SignMask, gt, gt)
        let lower   = f.compute(ref f.code, IrInst{op: .Xor, type: .I32, a: skipsA, b: bits, position: pos})
        let upper   = f.compute(ref f.code, IrInst{op: .Xor, type: .I32, a: skipsB, b: bits, position: pos})
        let mask    = f.compute(ref f.code, IrInst{op: .Or, type: .I32, a: lower, b: upper, position: pos})
        let hasStop = f.compute(ref f.code, IrInst{op: .Ne, type: .I32, a: mask, b: zero, position: pos})
        .branch(f, pos, scan, hasStop, first, empty)

        f.beginBlock(empty)
        f.code.add(IrInst{op: .Add, type: .I64, dst: left, a: left, b: eight, position: pos})
        f.code.add(IrInst{op: .Sub, type: .I64, dst: right, a: right, b: eight, position: pos})
        f.code.add(IrInst{op: .Jump, dst: NoValue, a: more, position: pos})
        f.blocks[empty].count = cast(u32, f.code.count) - f.blocks[empty].first

        f.beginBlock(first)
        let hasA = f.compute(ref f.code, IrInst{op: .Ne, type: .I32, a: lower, b: zero, position: pos})
        .branch(f, pos, first, hasA, second, advance)
        f.beginBlock(second)
        let hasB = f.compute(ref f.code, IrInst{op: .Ne, type: .I32, a: upper, b: zero, position: pos})
        .branch(f, pos, second, hasB, change, advance)

        // The two words being exchanged cannot be tested again. Leave
        // the other bits alone and keep the original order of the stores.
        f.beginBlock(change)
        let i = .move(f, pos, lower, left, false)
        let j = .move(f, pos, upper, right, true)
        let p = .address(f, pos, i, two)
        let q = .address(f, pos, j, two)
        let u = f.compute(ref f.code, IrInst{op: .Load, type: .I32, a: p, b: NoValue, position: pos})
        let v = f.compute(ref f.code, IrInst{op: .Load, type: .I32, a: q, b: NoValue, position: pos})
        f.code.add(IrInst{op: .Store, type: .I32, dst: NoValue, a: p, b: v, position: pos})
        f.code.add(IrInst{op: .Store, type: .I32, dst: NoValue, a: q, b: u, position: pos})
        .clear(f, pos, lower, minus)
        .clear(f, pos, upper, minus)
        f.code.add(IrInst{op: .Jump, dst: NoValue, a: first, position: pos})
        f.blocks[change].count = cast(u32, f.code.count) - f.blocks[change].first

        // A ninth bit stops each cursor at the first untested word when
        // its window is exhausted. At least one of the two moves by eight.
        f.beginBlock(advance)
        let lo        = f.compute(ref f.code, IrInst{op: .Or, type: .I32, a: lower, b: stop, position: pos})
        let hi        = f.compute(ref f.code, IrInst{op: .Or, type: .I32, a: upper, b: stop, position: pos})
        let nextLeft  = .move(f, pos, lo, left, false)
        let nextRight = .move(f, pos, hi, right, true)
        f.code.add(IrInst{op: .Copy, type: .I64, dst: left, a: nextLeft, position: pos})
        f.code.add(IrInst{op: .Copy, type: .I64, dst: right, a: nextRight, position: pos})
        f.code.add(IrInst{op: .Jump, dst: NoValue, a: more, position: pos})
        f.blocks[advance].count = cast(u32, f.code.count) - f.blocks[advance].first

        // Leave at least one word between the windows. The scalar path
        // thus always resumes with left <= right, even after two full skips.
        f.beginBlock(more)
        let remaining = f.compute(ref f.code, IrInst{op: .Sub, type: .I64, a: right, b: left, position: pos})
        let again     = f.compute(ref f.code, IrInst{op: .LeS, type: .I64, a: lanes, b: remaining, position: pos})
        .branch(f, pos, more, again, scan, h)
    }
}
