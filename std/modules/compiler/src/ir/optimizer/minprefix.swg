#global internal

using Core

struct PrefixWrite
{
    value: u32
    node:  u32
}

// Scan a row of unsigned costs:
//   next = min(diagonal + (key != byte), min(above, left) + 1)
// The original loop remains for the last few elements and for carries
// near the wrapping boundary.
struct MinPrefix
{
    private
    {
        row:          u32
        bytes:        u32
        key:          u32
        index:        u32
        corner:       u32
        left:         u32
        limit:        u64
        start:        u64     // The index of the first element
        shift:        u64     // What the byte of element `i` is away from `bytes + i`
        dynamicStart: bool
        keyIsNumber:  bool    // The byte compared with each one is the constant `keyNumber`
        keyNumber:    u64
        leftInMemory: bool    // The previous element is read from the row, not carried in a value
        temporary:    Array!{bool}
        nodes:        Array!{PrefixNode}
        written:      Array!{PrefixWrite}
    }
}

impl MinPrefix
{
    mtd run(f: *IrFunction, graph: *FlowGraph, places: [..] const KeptPlace)->bool
    {
        for h in 1 until cast(u32, f.blocks.count)
        {
            if f.terminatorOf(h).op != .Branch or
               f.terminatorOf(h).a != h or
               f.terminatorOf(h).b == h or
               f.terminatorOf(h - 1).op != .Jump or
               f.terminatorOf(h - 1).a != h or
               not .looksLikeOne(f, h)
            {
                continue
            }

            graph.build(f)
            let defs = graph.describeValues(f)
            if .matches(f, defs, places, h)
            {
                .emit(f, h)
                return true
            }
        }

        return false
    }
}

private impl MinPrefix
{
    // Tells cheaply whether block `h` has what the recurrence needs: one store, two minimums and a byte.
    mtd const looksLikeOne(f: *const IrFunction, h: u32)->bool
    {
        let block = f.blocks[h]
        var stores, selects, bytes: u32
        for k in block.first until block.first + block.count
        {
            let inst = f.code[k]
            if inst.op == .Store
            {
                stores += 1
            }
            else if inst.op == .Select
            {
                selects += 1
            }
            else if inst.op == .Load and inst.type == .I8
            {
                bytes += 1
            }
        }

        return stores == 1 and selects >= 2 and bytes == 1
    }

    mtd vec(f: *IrFunction, pos: u32, op: IrVector, a, b: u32, lane: IrType = .I32, selector: u8 = 0)->u32
    {
        return f.compute(ref f.code, packedInst(packedDetail(op, lane, true, selector), a, b, pos))
    }

    mtd unpack(f: *IrFunction, pos, value: u32)->u32
    {
        let bytes = .vec(f, pos, .Splat, value, value, .I64)
        return .vec(f, pos, .WidenU, bytes, bytes, .I32, 4)
    }

    mtd emit(f: *IrFunction, h: u32)
    {
        let pos   = f.code[f.blocks[h].first].position
        let first = f.addBlock()
        let check = f.addBlock()
        let run   = f.addBlock()
        let last  = .start + (.limit - .start) / 8 * 8
        let done  = last == .limit ? f.terminatorOf(h).b : h
        f.terminatorOf(h - 1).a = first
        f.beginBlock(first)

        // Above is below 2^31 on the fast path. Hence each result is at
        // most 2^31, including the next carry. Adding up to eight cannot
        // wrap. The initial diagonal retains its original modular add.
        if .keyIsNumber
        {
            .key = f.constant(ref f.code, .I8, .keyNumber, pos)
        }

        if .leftInMemory
        {
            let before = f.constant(ref f.code, .I64, (.start - 1) * 4, pos)
            let at     = f.compute(ref f.code, IrInst{op: .Add, type: .I64, a: .row, b: before, position: pos})
            .left = f.addValue(.I32)
            f.code.add(IrInst{op: .Load, type: .I32, dst: .left, a: at, b: NoValue, position: pos})
        }

        let bound     = f.constant(ref f.code, .I32, 0x80000000, pos)
        var can       = f.compute(ref f.code, IrInst{op: .LeU, type: .I32, a: .left, b: bound, position: pos})
        let zero      = f.constant(ref f.code, .I32, 0, pos)
        let scale     = f.constant(ref f.code, .I64, 2, pos)
        let step      = f.constant(ref f.code, .I64, 8, pos)
        let stop      = f.constant(ref f.code, .I64, last, pos)
        let back      = f.constant(ref f.code, .I64, .shift, pos)
        let wanted    = f.compute(ref f.code, IrInst{op: .ExtendU, type: .I32, a: .key, position: pos})
        let target    = .vec(f, pos, .Splat, wanted, wanted)
        let carry     = .vec(f, pos, .Splat, .left, .left)
        let seven     = f.constant(ref f.code, .I32, 7, pos)
        let broadcast = .vec(f, pos, .Splat, seven, seven)
        let offsets   = .unpack(f, pos, f.constant(ref f.code, .I64, 0x0807060504030201, pos))

        // Lane i takes lane max(i - d, 0) for d = 1, 2 and 4.
        var previous, amounts: [3] u32
        for bits, i in [0x0605040302010000_u64, 0x0504030201000000, 0x0302010000000000]
        {
            previous[i] = .unpack(f, pos, f.constant(ref f.code, .I64, bits, pos))
            let by = f.constant(ref f.code, .I32, 1_u64 << cast(u32, i), pos)
            amounts[i] = .vec(f, pos, .Splat, by, by)
        }

        // The preheader may follow guards which versioned the loop. The
        // scalar fallback retains the incoming index in every other case.
        if .dynamicStart
        {
            let one    = f.constant(ref f.code, .I64, .start, pos)
            let starts = f.compute(ref f.code, IrInst{op: .Eq, type: .I64, a: .index, b: one, position: pos})
            can = f.compute(ref f.code, IrInst{op: .And, type: .I8, a: can, b: starts, position: pos})
        }

        f.code.add(IrInst{op: .Branch, dst: can, a: check, b: h, position: pos})
        f.blocks[first].count = cast(u32, f.code.count) - f.blocks[first].first

        f.beginBlock(check)
        let scaled = f.compute(ref f.code, IrInst{op: .Shl, type: .I64, a: .index, b: scale, position: pos})
        let dest   = f.compute(ref f.code, IrInst{op: .Add, type: .I64, a: .row, b: scaled, position: pos})
        let above  = f.compute(ref f.code, IrInst{op: .Load, type: .V256, a: dest, b: NoValue, position: pos})
        let signs  = .vec(f, pos, .SignMask, above, above)
        let safe   = f.compute(ref f.code, IrInst{op: .Eq, type: .I32, a: signs, b: zero, position: pos})
        f.code.add(IrInst{op: .Branch, dst: safe, a: run, b: h, position: pos})
        f.blocks[check].count = cast(u32, f.code.count) - f.blocks[check].first

        f.beginBlock(run)
        let off    = f.compute(ref f.code, IrInst{op: .Add, type: .I64, a: .index, b: back, position: pos})
        let src    = f.compute(ref f.code, IrInst{op: .Add, type: .I64, a: .bytes, b: off, position: pos})
        let word   = f.compute(ref f.code, IrInst{op: .Load, type: .I64, a: src, b: NoValue, position: pos})
        let eq     = .vec(f, pos, .Eq, target, .unpack(f, pos, word))
        let prev   = .vec(f, pos, .PermuteWide, above, previous[0])
        let diag   = .vec(f, pos, .Insert, prev, .corner)
        let change = .vec(f, pos, .Add, .vec(f, pos, .Add, diag, eq), amounts[0])
        var best   = .vec(f, pos, .MinU, change, .vec(f, pos, .Add, above, amounts[0]))

        // Each step doubles the prefix in which we compare a cost plus
        // its distance. For i < d, lane zero plus i is already included
        // so the clamped lane zero plus d cannot lower the result.
        for i in 3
        {
            let prefix = .vec(f, pos, .PermuteWide, best, previous[i])
            best = .vec(f, pos, .MinU, best, .vec(f, pos, .Add, prefix, amounts[i]))
        }

        // The previous group enters at distances 1 through 8.
        let result = .vec(f, pos, .MinU, best, .vec(f, pos, .Add, carry, offsets))
        f.code.add(IrInst{op: .Store, type: .V256, dst: NoValue, a: dest, b: result, position: pos})
        let up       = .vec(f, pos, .Extract, above, above, .I32, 7)
        let next     = .vec(f, pos, .Extract, result, result, .I32, 7)
        let lastLane = .vec(f, pos, .PermuteWide, result, broadcast)
        f.code.add(IrInst{op: .Copy, type: .V256, dst: carry, a: lastLane, position: pos})
        f.code.add(IrInst{op: .Copy, type: .I32, dst: .corner, a: up, position: pos})
        f.code.add(IrInst{op: .Copy, type: .I32, dst: .left, a: next, position: pos})
        f.code.add(IrInst{op: .Add, type: .I64, dst: .index, a: .index, b: step, position: pos})
        let more = f.compute(ref f.code, IrInst{op: .LtU, type: .I64, a: .index, b: stop, position: pos})
        f.code.add(IrInst{op: .Branch, dst: more, a: check, b: done, position: pos})
        f.blocks[run].count = cast(u32, f.code.count) - f.blocks[run].first
    }
}
