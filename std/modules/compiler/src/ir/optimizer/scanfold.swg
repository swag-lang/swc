#global internal

using Core

// A byte scan advances a cursor until any of several tests fails. A later
// loop folds the same span into an integer. Carry the fold through each
// successful advance, retaining every original read, test and exit of the
// scan. Only unchecked arithmetic can move ahead of intervening control.
struct ScanFold
{
    private
    {
        code:       Array!{IrInst}
        paths:      [2] ScanPath
        versioned:  bool
        prefixTest: u32
        count:      u32
        sum:        u32
        data:       u32
        size:       u32
        index:      u32
        factor:     u64
        bias:       u64
        prefix:     u64
        type:       IrType
    }
}

private struct ScanPath
{
    init:       u32
    firstCheck: u32
    head:       u32
    end:        u32
    byte:       u32
}

impl ScanFold
{
    mtd run(function: *IrFunction, graph: *FlowGraph)->bool
        where ends .code
        where ends function.code
    {
        if function.blocks.count < 5
        {
            return false
        }

        for h in 4 until cast(u32, function.blocks.count)
        {
            let last = function.terminatorOf(h)
            let body = function.blocks[h]
            if last.op != .Branch or
               last.a != h or
               body.count < 8 or
               body.count > 11 or
               function.code[body.first].op != .Mul
            {
                continue
            }

            graph.build(function)
            if graph.predecessorsOf(h).count != 2 or last.b == h
            {
                continue
            }

            let preds  = graph.predecessorsOf(h)
            let q      = preds[0] == h ? preds[1] : preds[0]
            let choice = function.terminatorOf(q)
            if choice.op != .Branch or choice.a != h or q >= h or q == 0
            {
                continue
            }

            .versioned = choice.b != last.b
            var p = q
            if .versioned
            {
                // A short-input guard selects an unchecked version of the
                // fold. Keep the guard and the fallback, including all traps.
                let block = function.blocks[q]
                if graph.predecessorsOf(q).count != 1 or
                   block.count != 2 or
                   function.code[block.first].op != .LtU
                {
                    continue
                }

                p = q - 1
                let enter = function.terminatorOf(p)
                if enter.op != .Branch or enter.a != q or enter.b != last.b
                {
                    continue
                }
            }

            let defs = graph.describeValues(function)
            if .versioned and function.code[function.blocks[q].first].a != function.code[body.first + body.count - 2].b
            {
                continue
            }

            if .consumer(function, defs, h, p) and .sources(function, graph, defs, p)
            {
                .replace(function, .versioned ? h : p)
                return true
            }
        }

        return false
    }
}

private impl ScanFold
{
    mtd consumer(function: *IrFunction, defs: *const Definitions, h, p: u32)->bool
    {
        let body = function.blocks[h]
        let end  = body.first + body.count
        let mul  = function.code[body.first]
        .type = mul.type
        .sum  = mul.a
        let addr = function.code[body.first + 1]
        let byte = function.code[body.first + 2]
        let ext  = function.code[body.first + 3]
        let test = function.code[end - 2]
        if (.type != .I32 and .type != .I64) or
           addr.op != .Add or
           addr.type != .I64 or
           byte.op != .Load or
           byte.type != .I8 or
           byte.a != addr.dst or
           byte.imm != 0 or
           ext.op != .ExtendU or
           ext.type != .type or
           ext.a != byte.dst or
           test.op != .LtU or
           test.type != .I64 or
           test.dst != function.code[end - 1].dst
        {
            return false
        }

        .data   = addr.a
        .index  = addr.b
        .size   = test.b
        .factor = defs.numberOf(function, mul.b, 0)

        // Two values are carried. A versioned fold may share them with
        // its fallback. It must still write them just once per iteration.
        if .factor <= 1 or
           .sum == .index or
           .data == .size or
           .size == .sum or
           .size == .index or
           .data == .sum or
           .data == .index or
           (not .versioned and (defs.writes[.index] != 2 or defs.writes[.sum] != 2)) or
           defs.writes[.size] == 0 or
           defs.writes[.size] > 2 or
           defs.writes[.data] != defs.writes[.size]
        {
            return false
        }

        let offset  = function.code[body.first + 4]
        var element = ext.dst
        var next    = body.first + 4
        .bias = 0
        if offset.op == .Add and offset.a == ext.dst
        {
            let number = defs.constantOf(function, offset.b)
            if number == null
            {
                return false
            }

            .bias   = number.imm
            element = offset.dst
            next    += 1
        }

        let add = function.code[next]
        if add.op != .Add or add.a != mul.dst or add.b != element
        {
            return false
        }

        next += 1
        if add.dst != .sum
        {
            let copy = function.code[next]
            if copy.op != .Copy or copy.dst != .sum or copy.a != add.dst
            {
                return false
            }

            next += 1
        }

        if next >= end - 2
        {
            return false
        }

        let step = function.code[next]
        if step.op != .Add or
           step.a != .index or
           step.dst != test.a or
           defs.numberOf(function, step.b, 0) != 1
        {
            return false
        }

        next += 1
        if step.dst != .index
        {
            let copy = function.code[next]
            if copy.op != .Copy or copy.a != step.dst or copy.dst != .index
            {
                return false
            }

            next += 1
        }

        if next != end - 2 or not .starts(function, defs, p)
        {
            return false
        }

        var setsIndex = 0
        var setsSum   = 0
        for at in body.first until end - 1
        {
            let v = function.code[at].dst
            if v == .index
            {
                setsIndex += 1
            }
            else if v == .sum
            {
                setsSum += 1
            }
            else if defs.isVariable[v]
            {
                return false
            }
        }

        if setsIndex != 1 or setsSum != 1
        {
            return false
        }

        let before = function.blocks[p]
        let skip   = .prefix == 256 ? NoValue : before.first + before.count - 2
        for ref inst, at in function.code where at < body.first or at >= end
        {
            var bad = false
            visitReads(function, inst)
            {
                let v = deref operand
                if (not .versioned and v == .index and at != skip) or (v != .sum and v != .index and defs.block[v] == h)
                {
                    bad = true
                }
            }

            if bad
            {
                return false
            }
        }

        return true
    }

    mtd starts(function: *IrFunction, defs: *const Definitions, p: u32)->bool
    {
        let before = function.blocks[p]
        if before.count < 4
        {
            return false
        }

        let end   = before.first + before.count
        let check = function.code[end - 2]
        if check.dst != function.code[end - 1].dst
        {
            return false
        }

        // Either start at zero or skip one leading byte on equality.
        .prefix = 256
        var begin = end - 4
        if check.op == .LtU and check.a == .index and check.b == .size
        {
            if before.count < 6
            {
                return false
            }

            begin = end - 6
            let first = function.code[end - 5]
            let eq    = function.code[end - 4]
            let skip  = function.code[end - 3]
            if first.op != .Load or
               first.a != .data or
               first.imm != 0 or
               first.type != .I8 or
               eq.op != .Eq or
               eq.a != first.dst or
               skip.op != .ExtendU or
               skip.a != eq.dst or
               skip.dst != .index
            {
                return false
            }

            .prefixTest = end - 4
            .prefix     = defs.numberOf(function, eq.b, 256)
            if .prefix > 255 or 0_u64 - #wrap .bias > 255
            {
                return false
            }
        }
        else
        {
            let init = function.code[end - 3]
            if check.op != .Ne or
               check.a != .size or
               defs.numberOf(function, check.b, 1) != 0 or
               init.op != .Copy or
               init.dst != .index or
               defs.numberOf(function, init.a, 1) != 0
            {
                return false
            }
        }

        let zero = function.code[begin]
        if zero.op != .Copy or zero.dst != .sum or defs.numberOf(function, zero.a, 1) != 0
        {
            return false
        }

        return true
    }

    mtd sources(function: *IrFunction, graph: *FlowGraph, defs: *const Definitions, p: u32)->bool
    {
        .count = 0
        var join = NoValue
        for e in 1 until p
        {
            let block = function.blocks[e]
            if block.count < 2
            {
                continue
            }

            let len = function.code[block.first]
            if len.op != .Sub
            {
                continue
            }

            var exit = function.terminatorOf(e)
            if len.dst != .size
            {
                // A checked difference commits its result in the next block.
                if exit.op != .Branch or
                   exit.b != e + 1 or
                   exit.b >= p or
                   graph.predecessorsOf(exit.b).count != 1 or
                   function.blocks[exit.b].count < 2
                {
                    continue
                }

                let copy = function.code[function.blocks[exit.b].first]
                if copy.op != .Copy or
                   copy.dst != .size or
                   copy.a != len.dst or
                   defs.isVariable[len.dst] or
                   not .pure(function, exit.b) or
                   function.terminatorOf(exit.a).op != .Trap
                {
                    continue
                }

                exit = function.terminatorOf(exit.b)
            }

            if exit.op != .Jump or exit.a <= e or exit.a > p or (join != NoValue and exit.a != join)
            {
                return false
            }

            if .count == 2 or .count >= defs.writes[.size]
            {
                return false
            }

            join = exit.a
            let path = ref .paths[.count]
            path.end = e
            if not .scan(function, graph, defs, path, len.a, len.b)
            {
                return false
            }

            // Distinct start copies account for every definition of data.
            // One initializer can precede both paths if the other overrides it.
            if .count != 0
            {
                let other = .paths[0]
                if path.init == other.init or
                   path.firstCheck <= other.end or
                   (path.init >= other.firstCheck and path.init <= other.end)
                {
                    return false
                }
            }

            .count += 1
        }

        if join == NoValue or
           .count != defs.writes[.size] or
           graph.predecessorsOf(join).count != .count
        {
            return false
        }

        // Any route reaching the fold must pass the join and leave
        // memory intact. Paths that leave early still take their old exits.
        for i in join until p + 1
        {
            if function.terminatorOf(i).op == .Trap
            {
                continue
            }

            if i != join
            {
                for src in graph.predecessorsOf(i) where src < join or src > p
                {
                    return false
                }
            }

            if not .pure(function, i)
            {
                return false
            }
        }

        return true
    }

    mtd pure(function: *IrFunction, index: u32)->bool
    {
        let block = function.blocks[index]
        for at in block.first until block.first + block.count - 1
        {
            let inst = function.code[at]
            if inst.op != .Load and traitsOf(inst.op) & (.LoadsMemory | .Effect)
            {
                return false
            }
        }

        return true
    }

    mtd scan(function: *IrFunction, graph: *FlowGraph, defs: *const Definitions, path: *ScanPath, cursor, start: u32)->bool
    {
        let e = path.end
        let n = cast(u32, graph.predecessorsOf(e).count)
        if n < 2 or
           n > 8 or
           e < n or
           start == cursor or
           start == .data or
           cursor == .data or
           cursor == .sum or
           cursor == .index or
           cursor == .size
        {
            return false
        }

        // Each test in the prefix and in the loop can exit separately.
        // All continuing edges fall through except the one backedge.
        let p = e - n
        path.firstCheck = p
        var b = NoValue
        for i in p until e
        {
            let block = function.blocks[i]
            if block.count == 4
            {
                let step = function.code[block.first]
                if step.op == .Add and
                   step.a == cursor and
                   step.dst == cursor and
                   defs.numberOf(function, step.b, 0) == 1
                {
                    b = i
                }
            }
        }

        if b == NoValue or b == p
        {
            return false
        }

        let read = function.code[function.blocks[b].first + 1]
        if read.op != .Load or read.type != .I8 or read.a != cursor or read.imm != 0
        {
            return false
        }

        path.head = b
        for i in p until e
        {
            let term = function.terminatorOf(i)
            let next = i == e - 1 ? b : i + 1
            if term.op != .Branch or
               term.a != next or
               term.b != e or
               (i != p and graph.predecessorsOf(i).count != (i == b ? 2 : 1))
            {
                return false
            }
        }

        var q = p
        if function.blocks[p].count < 4
        {
            if graph.predecessorsOf(p).count != 1
            {
                return false
            }

            q = graph.predecessorsOf(p)[0]
            if q >= p
            {
                return false
            }
        }

        path.init = q
        if not .pure(function, q) or not .pure(function, e)
        {
            return false
        }

        let entry = function.blocks[q]
        let last  = entry.first + entry.count - 1
        if entry.count < 4
        {
            return false
        }

        var initAt = NoValue
        for at in entry.first until last
        {
            let inst = function.code[at]
            if inst.op == .Copy and inst.dst == cursor and inst.a == start
            {
                initAt = at
            }
        }

        if initAt == NoValue or initAt + 2 >= last
        {
            return false
        }

        let pointer = function.code[initAt + 1]
        let first   = function.code[initAt + 2]
        if pointer.op != .Copy or
           pointer.dst != .data or
           pointer.a != start or
           first.op != .Load or
           first.type != .I8 or
           not .readsStart(function, defs, first, start, q, initAt)
        {
            return false
        }

        path.byte = first.dst
        for at in initAt + 1 until last
        {
            let v = function.code[at].dst
            if v == cursor or v == start or (v == path.byte and at != initAt + 2)
            {
                return false
            }
        }

        for i in p until e
        {
            if not .pure(function, i)
            {
                return false
            }

            if i == q
            {
                continue
            }

            let block = function.blocks[i]
            for at in block.first until block.first + block.count - 1
            {
                let v = function.code[at].dst
                if (v == cursor and not (i == b and at == block.first)) or
                   v == start or
                   v == .data or
                   (i == b and v == read.dst and at != block.first + 1)
                {
                    return false
                }
            }
        }

        return true
    }

    mtd readsStart(function: *IrFunction, defs: *const Definitions, first: IrInst, start, q, at: u32)->bool
    {
        if first.a == start and first.imm == 0
        {
            return true
        }

        let add = defs.instructionOf(function, start)
        if add == null or
           add.op != .Add or
           add.a != first.a or
           defs.block[start] != q or
           defs.at[start] >= at or
           defs.numberOf(function, add.b, NoValue) != first.imm or
           first.imm > 128
        {
            return false
        }

        for i in defs.at[start] until at + 2 where function.code[i].dst == first.a
        {
            return false
        }

        return true
    }

    // For a versioned fold, leave the seed and choice in place. Replace
    // only the unchecked loop, writing both the result and the exact
    // final index on its sole exit. The slow path is untouched.
    mtd replace(function: *IrFunction, p: u32)
        where ends .code
        where ends function.code
    {
        .code.clear()

        // The last read is the delimiter. Accumulate the previous
        // byte only when the cursor advances past it.
        let remembered = .versioned and .prefix < 256 ? function.addValue(.I8) : NoValue
        let prev       = function.addValue(.I8)
        let result     = function.addValue(.type)
        rewriteBlocks(function, ref .code)
        {
            let position = function.code[block.first].position
            for i in .count
            {
                if index == .paths[i].head
                {
                    let k    = function.constant(ref .code, .type, .factor, position)
                    let mul  = function.compute(ref .code, IrInst{op: .Mul, type: .type, a: result, b: k, position: position})
                    var term = function.compute(ref .code, IrInst{op: .ExtendU, type: .type, a: prev, position: position})
                    if .bias != 0
                    {
                        let shift = function.constant(ref .code, .type, .bias, position)
                        term = function.compute(ref .code, IrInst{op: .Add, type: .type, a: term, b: shift, position: position})
                    }

                    .code.add(IrInst{op: .Add, type: .type, dst: result, a: mul, b: term, position: position})
                }
            }

            let keepBody = not .versioned or index != p
            for at in block.first until block.first + block.count - 1 where keepBody
            {
                // The same first byte reaches the guard, so reuse its
                // prefix comparison across the two versions.
                if remembered != NoValue and at == .prefixTest
                {
                    .code.add(IrInst{op: .Copy, type: .I8, dst: function.code[at].dst, a: remembered, position: position})
                }
                else
                {
                    .code.add(function.code[at])
                }
            }

            for i in .count
            {
                let path = .paths[i]
                if index == path.init
                {
                    var first = path.byte
                    if .prefix < 256
                    {
                        // A skipped prefix must contribute zero from the
                        // zero seed. Later occurrences are ordinary bytes.
                        let sign = function.constant(ref .code, .I8, .prefix, position)
                        let skip = function.compute(ref .code, IrInst{op: .Eq, type: .I8, a: first, b: sign, position: position})
                        if remembered != NoValue
                        {
                            .code.add(IrInst{op: .Copy, type: .I8, dst: remembered, a: skip, position: position})
                        }

                        let zero = function.constant(ref .code, .I8, 0_u64 - #wrap .bias, position)
                        first = function.compute(ref .code, IrInst{op: .Select, type: .I8, a: zero, b: first, imm: skip, position: position})
                    }

                    .code.add(IrInst{op: .Copy, type: .I8, dst: prev, a: first, position: position})
                    .code.add(IrInst{op: .Const, type: .type, dst: result, imm: 0, position: position})
                }

                if index == path.head
                {
                    .code.add(IrInst{op: .Copy, type: .I8, dst: prev, a: function.code[block.first + 1].dst, position: position})
                }
            }

            let term = function.code[block.first + block.count - 1]
            if index == p
            {
                .code.add(IrInst{op: .Copy, type: .type, dst: .sum, a: result, position: position})
                if .versioned
                {
                    .code.add(IrInst{op: .Copy, type: .I64, dst: .index, a: .size, position: position})
                }

                .code.add(IrInst{op: .Jump, dst: NoValue, a: term.b, position: position})
            }
            else
            {
                .code.add(term)
            }
        }
    }
}
