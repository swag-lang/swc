#global internal

using Core

// Separate the recurrence s = k*s + x into independent chains over wrapping
// integers. Each step of a chain uses k^width. Seed only the last chain with
// the incoming sum, so its contribution after folding is s * k^count.
struct PolynomialSplit
{
    private
    {
        code:    Array!{IrInst}
        counter: RowCounter
        width:   u32
        sum:     u32
        factor:  u64
        product: u32
        bound:   u32
        setup:   u32
    }
}

impl PolynomialSplit
{
    mtd run(function: *IrFunction, graph: *FlowGraph)->bool
        where ends .code
        where ends function.code
    {
        if function.blocks.count < 3
        {
            return false
        }

        for h in 1 until cast(u32, function.blocks.count)
        {
            let tail = function.terminatorOf(h)
            if tail.op != .Branch or tail.a != h or tail.b == 0 or tail.b == h or tail.b == h - 1
            {
                continue
            }

            if .matches(function, graph, h, tail.b)
            {
                if .bound != NoValue
                {
                    .splitPrefix(function, h)
                }
                else
                {
                    .replace(function, h, tail.b)
                }

                return true
            }
        }

        return false
    }
}

private impl PolynomialSplit
{
    const MaxWidth = 8

    mtd matches(function: *IrFunction, graph: *FlowGraph, h, done: u32)->bool
    {
        let start = function.terminatorOf(h - 1)
        let body  = function.blocks[h]
        if body.count < 6 or body.count > 16
        {
            return false
        }

        var hasProduct = false
        for at in body.first until body.first + body.count - 3
        {
            if function.code[at].op == .Mul and function.code[at].type == .I64
            {
                hasProduct = true
                break
            }
        }

        if not hasProduct
        {
            return false
        }

        // Each added lane copies the body without the final test and branch,
        // starts at zero and contributes two operations to the fold. Use fewer
        // lanes if the added code could prevent inlining a local function.
        let growth = (MaxWidth - 1) * (body.count + 1) + 4
        .width = MaxWidth
        if function.isLocal and
           function.code.count <= MaxOnlySize and
           function.code.count + growth > MaxOnlySize
        {
            .width /= 2
        }

        graph.build(function)
        graph.forgetValues()
        let defs = graph.describeValues(function)

        // The condition must be local: the first width-1 comparisons go away.
        if graph.predecessorsOf(h).count != 2 or
           defs.isVariable[function.terminatorOf(h).dst]
        {
            return false
        }

        .bound = NoValue
        if start.op != .Jump or start.a != h or graph.predecessorsOf(done).count != 1
        {
            if not .variableCount(function, graph, defs, h, done)
            {
                return false
            }
        }
        else if
            not .counter.find(function, defs, h, h, 1_u64 << 32) or
            .counter.limit < 1024 or
            .counter.limit % .width != 0
        {
            return false
        }

        let last   = .counter.step - 1
        let update = function.code[last]
        let index  = last - (update.op == .Copy ? 1 : 0)
        let add    = function.code[index]
        .sum = update.dst
        if add.op != .Add or
           add.type != .I64 or
           .sum == .counter.value or
           (index != last and (update.a != add.dst or defs.writes[add.dst] != 1)) or
           defs.writes[add.a] != 1 or
           defs.block[add.a] != h
        {
            return false
        }

        .product = defs.at[add.a]
        let mul = function.code[.product]
        if mul.op != .Mul or mul.a != .sum or mul.type != .I64 or .product >= index or add.b == add.a
        {
            return false
        }

        // An odd multiplier never discards the older terms modulo 2^64.
        .factor = defs.numberOf(function, mul.b, 0)
        if .factor <= 1 or (.factor & 1) == 0
        {
            return false
        }

        // Every other result must be local to one iteration, except for
        // the final copies which still describe the last scalar iteration.
        for at in body.first until .counter.step
        {
            let inst = function.code[at]
            switch inst.op
            {
            case .Load, .Copy, .Add, .Sub, .Mul, .Xor, .And, .Or, .ExtendU, .Shl, .ShrU:
                if at != last and (inst.dst == .sum or defs.isVariable[inst.dst])
                {
                    return false
                }

            default:
                return false
            }
        }

        // The intermediate product is different even on the last iteration.
        // Restore both names of the sum when the final copy has live users.
        for ref inst, at in function.code
        {
            let inside = at >= body.first and at < body.first + body.count
            var bad    = false
            visitReads(function, inst)
            {
                let v = deref operand
                if (v == mul.dst and at != index) or
                   (add.dst != .sum and v == add.dst and inside and at != last) or
                   (v == .sum and inside and at != .product)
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

    // The test for zero iterations initializes the counter. Its only
    // continuing edge can set up constants or select a fast version.
    // In the latter case the checked fallback can also write the counter,
    // but no such write may occur on the path through the fast loop.
    mtd variableCount(f: *IrFunction, graph: *const FlowGraph, defs: *const Definitions, h, done: u32)->bool
    {
        let sources = graph.predecessorsOf(h)
        .setup = sources[0] == h ? sources[1] : sources[0]
        if .setup == 0 or .setup >= h or graph.predecessorsOf(.setup).count != 1
        {
            return false
        }

        let choice = f.terminatorOf(.setup)
        if (choice.op != .Jump and choice.op != .Branch) or choice.a != h
        {
            return false
        }

        let enter  = f.terminatorOf(.setup - 1)
        let before = f.blocks[.setup - 1]
        let body   = f.blocks[h]
        if enter.op != .Branch or enter.a != .setup or enter.b != done or before.count < 3
        {
            return false
        }

        let test  = f.code[body.first + body.count - 2]
        let first = f.code[before.first + before.count - 2]
        let zero  = f.code[before.first + before.count - 3]
        if not isIntegerLess(test.op) or
           test.type != .I64 or
           test.dst != f.terminatorOf(h).dst or
           first.op != test.op or
           first.b != test.b or
           first.dst != enter.dst or
           defs.numberOf(f, first.a, 1) != 0 or
           zero.op != .Copy or
           defs.numberOf(f, zero.a, 1) != 0 or
           defs.constantOf(f, test.b) != null
        {
            return false
        }

        .counter.step = body.first + body.count - 3
        let copy = f.code[.counter.step]
        if copy.op == .Copy
        {
            if copy.a != test.a or defs.writes[test.a] != 1
            {
                return false
            }

            .counter.step -= 1
        }

        let add = f.code[.counter.step]
        if add.op != .Add or
           add.dst != test.a or
           add.a != copy.dst or
           add.a != zero.dst or
           defs.numberOf(f, add.b, 0) != 1 or
           defs.writes[add.a] < 2
        {
            return false
        }

        for block in [f.blocks[.setup], body]
        {
            for i in block.first until block.first + block.count - 1
            {
                let v = f.code[i].dst
                if writesValue(ref f.code[i]) and (v == test.b or (v == add.a and i != body.first + body.count - 3))
                {
                    return false
                }
            }
        }

        // Four chains leave room for the live bound and tail state.
        .width         = 4
        .counter.value = add.a
        .bound         = test.b
        return true
    }

    // Retain a nonempty scalar tail, including the last iteration and
    // all its observable temporaries. The entry guard proves 0 < bound.
    mtd splitPrefix(f: *IrFunction, h: u32)
    {
        let body  = f.blocks[h]
        let end   = body.first + body.count
        let last  = f.code[end - 2]
        let pos   = last.position
        let gate  = f.addBlock()
        let chunk = f.addBlock()
        let fold  = f.addBlock()
        f.terminatorOf(.setup).a = gate
        f.beginBlock(gate)

        // Round bound - 1 down, not bound up. Even the largest unsigned
        // trip count then leaves between one and width scalar iterations.
        let one     = f.constant(ref f.code, .I64, 1, pos)
        let mask    = f.constant(ref f.code, .I64, 0_u64 - #wrap .width, pos)
        let size    = f.compute(ref f.code, IrInst{op: .Sub, type: .I64, a: .bound, b: one, position: pos})
        let limit   = f.compute(ref f.code, IrInst{op: .And, type: .I64, a: size, b: mask, position: pos})
        let minimum = f.constant(ref f.code, .I64, 64, pos)
        let small   = f.compute(ref f.code, IrInst{op: last.op, type: .I64, a: .bound, b: minimum, position: pos})
        f.code.add(IrInst{op: .Branch, dst: small, a: h, b: chunk, position: pos})
        f.blocks[gate].count = cast(u32, f.code.count) - f.blocks[gate].first

        // Clone the body immediately before a new single-entry fold.
        // The fixed-width transform can now handle the prefix unchanged.
        f.beginBlock(chunk)
        for at in body.first until end
        {
            var inst = f.code[at]
            if at == end - 2
            {
                inst.b = limit
            }

            if at == end - 1
            {
                inst.a = chunk
                inst.b = fold
            }

            f.code.add(inst)
        }

        f.blocks[chunk].count = body.count
        f.beginBlock(fold)
        f.code.add(IrInst{op: .Jump, dst: NoValue, a: h, position: pos})
        f.blocks[fold].count = 1
        let shift = f.blocks[chunk].first - body.first
        .product      += shift
        .counter.step += shift
        .replace(f, chunk, fold)
    }

    mtd replace(function: *IrFunction, h, done: u32)
        where ends .code
        where ends function.code
    {
        .code.clear()
        var lanes: [MaxWidth] u32
        var power = 1_u64
        for i in .width
        {
            power    = power * #wrap .factor
            lanes[i] = i == .width - 1 ? .sum : function.addValue(.I64)
        }

        var scale = NoValue
        rewriteBlocks(function, ref .code)
        {
            let pos = function.code[block.first].position
            let end = block.first + block.count
            if index == h
            {
                // The exact count is a multiple of the width. Keep the loads and
                // counter steps in order, testing only after the last lane.
                for lane in .width
                {
                    for at in block.first until end - (lane == .width - 1 ? 0 : 2)
                    {
                        var inst = function.code[at]
                        if at == .product
                        {
                            inst.a = lanes[lane]
                            inst.b = scale
                        }

                        if at == .counter.step - 1
                        {
                            inst.dst = lanes[lane]
                        }

                        .code.add(inst)
                    }
                }
            }
            else
            {
                if index == done
                {
                    // Combine in order with the original factor.
                    let k      = function.constant(ref .code, .I64, .factor, pos)
                    var result = lanes[0]
                    for i in 1 until .width
                    {
                        let p = function.compute(ref .code, IrInst{op: .Mul, type: .I64, a: result, b: k, position: pos})
                        result = function.compute(ref .code, IrInst{op: .Add, type: .I64, a: p, b: lanes[i], position: pos})
                    }

                    .code.add(IrInst{op: .Copy, type: .I64, a: result, dst: .sum, position: pos})
                    let update = function.code[.counter.step - 1]
                    if update.op == .Copy
                    {
                        .code.add(IrInst{op: .Copy, type: .I64, a: result, dst: update.a, position: pos})
                    }
                }

                for at in block.first until end
                {
                    if index == h - 1 and at == end - 1
                    {
                        scale = function.constant(ref .code, .I64, power, pos)
                        for i in .width - 1
                        {
                            .code.add(IrInst{op: .Const, type: .I64, dst: lanes[i], imm: 0, position: pos})
                        }
                    }

                    .code.add(function.code[at])
                }
            }
        }
    }
}

// A counter initialized just before the loop and incremented by one at the end.
struct RowCounter
{
    value: u32
    block: u32
    step:  u32
    limit: u64
}

impl RowCounter
{
    mtd find(function: *IrFunction, defs: *const Definitions, head, tail: u32, maximum: u64 = 1 << 20, start: u64 = 0, type: IrType = .I64)->bool
    {
        let end = function.blocks[tail]
        if end.count < 3
        {
            return false
        }

        let at   = end.first + end.count - 2
        let test = function.code[at]
        if not isIntegerLess(test.op) or
           test.type != type or
           test.dst != function.terminatorOf(tail).dst
        {
            return false
        }

        .limit = defs.numberOf(function, test.b, 0)
        if .limit == 0 or .limit > maximum
        {
            return false
        }

        .step = at - 1
        let copy = function.code[.step]
        if copy.op == .Copy
        {
            if end.count < 4 or copy.a != test.a or defs.writes[test.a] != 1
            {
                return false
            }

            .step -= 1
        }

        let add = function.code[.step]
        if add.op != .Add or
           add.dst != test.a or
           add.a != copy.dst or
           defs.numberOf(function, add.b, 0) != 1
        {
            return false
        }

        .block = head
        .value = add.a
        if defs.writes[.value] != 2
        {
            return false
        }

        let before = function.blocks[head - 1]
        for i in before.first until before.first + before.count - 1
        {
            let inst = function.code[i]
            if inst.op == .Copy and
               inst.dst == .value and
               defs.numberOf(function, inst.a, NoValue) == start
            {
                return true
            }
        }

        return false
    }
}
