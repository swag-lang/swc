#global internal

using Core

// Appending a short byte range to a bounded buffer can check the space
// once. Keep the original loop when it does not fit, so that the valid
// prefix and the position at the first failing store stay the same.
//
// The first byte is already in a register. The rest come from a different
// global and can be copied together.
struct CheckedAppend
{
    private reads: Array!{u32}
}

private const MinBytes = 8_u64      // Amortize the branch and the two addresses.
private const MaxBytes = 64_u64     // Keep the copy inline.

impl CheckedAppend
{
    mtd run(f: *IrFunction, graph: *FlowGraph, places: [..] const KeptPlace)->bool
    {
        if places.count < 2
        {
            return false
        }

        var defs: maybe *Definitions
        var changed = false
        for loop in graph.loops
        {
            let header = loop.header
            let first  = f.blocks[header]
            if not header or
               (first.count != 6 and first.count != 7) or
               graph.predecessorsOf(header).count != 2
            {
                continue
            }

            let more = f.terminatorOf(header)
            if more.op != .Branch or
               f.blocks[more.a].count != 4 or
               graph.predecessorsOf(more.a).count != 1
            {
                continue
            }

            let back = f.terminatorOf(more.a)
            if back.op != .Branch or back.b != header
            {
                continue
            }

            let preds   = graph.predecessorsOf(header)
            let entry   = preds[0] == more.a ? preds[1] : preds[0]
            let initial = f.terminatorOf(entry)
            if initial.op != .Branch or
               initial.b != header or
               initial.a == header or
               f.code[first.first + 1].op != .Store
            {
                continue
            }

            if not defs
            {
                defs = graph.describeValues(f)
                reset(ref .reads, f.values.count, 0_u32)
                for ref inst in f.code
                {
                    visitReads(f, inst)
                    {
                        .reads[deref operand] += 1
                    }
                }
            }

            changed = .tryAppend(f, unwrap defs, places, entry, header, more.a) or changed
        }

        return changed
    }
}

private impl CheckedAppend
{
    func number(f: *IrFunction, defs: *const Definitions, value: u32)->u64
    {
        return defs.isConstant[value] and not defs.isVariable[value] ? f.code[defs.at[value]].imm : Swag.U64.Max
    }

    // Only the destination position and an optional copy of it may escape.
    mtd tryAppend(f: *IrFunction, defs: *const Definitions, places: [..] const KeptPlace, entry, header, latch: u32)->bool
    {
        let first   = f.blocks[header]
        let end     = first.first + first.count
        let into    = f.code[first.first]
        let store   = f.code[first.first + 1]
        let advance = f.code[first.first + 2]
        let step    = f.code[end - 3]
        let test    = f.code[end - 2]
        let second  = f.blocks[latch].first
        let from    = f.code[second]
        let load    = f.code[second + 1]
        let guard   = f.code[second + 2]

        if into.op != .Add or
           into.type != .I64 or
           store.type != .I8 or
           store.a != into.dst or
           store.imm != 0 or
           from.op != .Add or
           from.type != .I64 or
           load.op != .Load or
           load.type != .I8 or
           load.a != from.dst or
           load.imm != 0 or
           load.dst != store.b
        {
            return false
        }

        let index    = from.b
        let position = into.b
        if advance.op != .Add or
           advance.a != position or
           number(f, defs, advance.b) != 1 or
           step.op != .Add or
           step.a != index or
           step.dst != index or
           number(f, defs, step.b) != 1
        {
            return false
        }

        if test.op != .LtU or
           test.a != index or
           test.dst != f.code[end - 1].dst or
           guard.op != .LeU or
           guard.b != advance.dst or
           guard.dst != f.code[second + 3].dst
        {
            return false
        }

        if .reads[from.dst] != 1 or
           .reads[into.dst] != 1 or
           .reads[index] != 3 or
           .reads[load.dst] != 1 or
           .reads[test.dst] != 1 or
           .reads[guard.dst] != 1 or
           defs.writes[index] != 2
        {
            return false
        }

        // The position advances in place or through a temporary.
        if first.count == 6 and advance.dst != position
        {
            return false
        }

        if first.count == 7
        {
            let copy = f.code[first.first + 3]
            if copy.op != .Copy or copy.a != advance.dst or advance.dst != position and copy.dst != position or copy.dst == index
            {
                return false
            }
        }

        let count = number(f, defs, test.b)
        let size  = number(f, defs, guard.a)
        if count < MinBytes or
           count > MaxBytes or
           size < count or
           size == Swag.U64.Max or
           not distinctArrays(f, defs, places, into.a, from.a, size, count)
        {
            return false
        }

        let start = f.blocks[entry]
        for i in start.first until start.first + start.count - 1
        {
            let init = f.code[i]
            if init.op == .Copy and init.dst == index and number(f, defs, init.a) == 0
            {
                write(f, entry, header, from.a, test.b, count, size)
                return true
            }
        }

        return false
    }

    func distinctArrays(f: *IrFunction, defs: *const Definitions, places: [..] const KeptPlace, target, source: u32, size, count: u64)->bool
    {
        if defs.isVariable[target] or
           defs.isVariable[source] or
           defs.at[target] == NoValue or
           defs.at[source] == NoValue
        {
            return false
        }

        let dst = f.code[defs.at[target]]
        let src = f.code[defs.at[source]]
        if dst.op != .GlobalAddress or
           src.op != .GlobalAddress or
           dst.a == WholeData or
           src.a == WholeData or
           dst.detail != 0 or
           src.detail > 1
        {
            return false
        }

        let si = KeptCode.findPlace(places, src.imm)
        let di = KeptCode.findPlace(places, dst.imm)
        return si != NoValue and
               di != NoValue and
               di != si and
               places[si].offset == src.imm and
               places[si].size >= count and
               places[di].offset == dst.imm and
               places[di].size >= size
    }

    func write(f: *IrFunction, entry, header, source, length: u32, count, size: u64)
    {
        let first = f.blocks[header]
        let into  = f.code[first.first]
        let exit  = f.terminatorOf(header).b
        let store = f.code[first.first + 1]
        let pos   = store.position
        let check = f.addBlock()
        let fast  = f.addBlock()
        f.terminatorOf(entry).b = check
        f.beginBlock(check)
        let high = f.addValue(.I64)
        let fits = f.addValue(.I8)
        f.emit(check, {op: .Const, type: .I64, dst: high, imm: size - count, position: pos})
        f.emit(check, {op: .LeU, type: .I64, dst: fits, a: into.b, b: high, position: pos})
        f.emit(check, {op: .Branch, dst: fits, a: fast, b: header, position: pos})

        f.beginBlock(fast)
        let dest    = f.addValue(.I64)
        let item    = f.addValue(.I64)
        let next    = f.addValue(.I64)
        let advance = f.code[first.first + 2]
        let one     = advance.b
        f.emit(fast, {op: .Add, type: .I64, dst: dest, a: into.a, b: into.b, position: pos})
        f.emit(fast, {op: .Store, type: .I8, dst: NoValue, a: dest, b: store.b, position: pos})
        f.emit(fast, {op: .Add, type: .I64, dst: item, a: source, b: one, position: pos})
        f.emit(fast, {op: .Add, type: .I64, dst: next, a: dest, b: one, position: pos})
        f.emit(fast, {op: .MemCopy, dst: NoValue, a: next, b: item, imm: count - 1, position: pos})
        f.emit(fast, {op: .Add, type: .I64, dst: advance.dst, a: into.b, b: length, position: pos})
        if first.count == 7
        {
            f.emit(fast, f.code[first.first + 3])
        }

        f.emit(fast, {op: .Jump, dst: NoValue, a: exit, position: pos})
    }
}
