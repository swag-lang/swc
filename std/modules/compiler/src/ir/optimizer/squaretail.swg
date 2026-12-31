#global internal

using Core

// Split off the turns in which the square of a rising counter can no longer
// enter a nested loop. The remaining work can then run in parallel lanes.
struct SquareTail
{
    private
    {
        code:   Array!{IrInst}
        blocks: Array!{IrBlock}
        split:  u64
        next:   u32
    }
}

private const MaxEnd  = 1_u64 << 32
private const MinTail = 128_u64     // Enough turns to cover the added loop and a vector remainder

impl SquareTail
{
    mtd run(function: *IrFunction, graph: *FlowGraph)->bool
        where ends .code
        where ends .blocks
        where ends function.code
        where ends function.blocks
    {
        if function.blocks.count < 6
        {
            return false
        }

        for h in 1 until cast(u32, function.blocks.count) - 4
        {
            let tail = function.terminatorOf(h + 3)
            if tail.op != .Branch or tail.a != h or tail.b != h + 4
            {
                continue
            }

            if .matches(function, graph, h)
            {
                .replace(function, h)
                return true
            }
        }

        return false
    }
}

private impl SquareTail
{
    // The outer test skips to the increment or the block testing i*i. The
    // nested loop, if entered, also returns to that single increment block.
    mtd matches(function: *IrFunction, graph: *FlowGraph, h: u32)->bool
    {
        let start = function.terminatorOf(h - 1)
        if start.op != .Jump or start.a != h
        {
            return false
        }

        for i in 3_u32
        {
            let branch = function.terminatorOf(h + i)
            if branch.op != .Branch or branch.a != h + (i == 0 ? 1 : 2) or branch.b != h + 3
            {
                return false
            }
        }

        let inner = function.blocks[h + 1]
        let tail  = function.blocks[h + 3]
        if inner.count < 3 or
           tail.count < 3 or
           tail.count > 4 or
           inner.count + function.blocks[h].count > 32
        {
            return false
        }

        let end  = function.code[tail.first + tail.count - 2]
        let test = function.code[inner.first + inner.count - 2]
        if end.op != .LtU or
           test.op != .LtU or
           end.type != .I64 or
           test.type != .I64 or
           end.dst != function.terminatorOf(h + 3).dst or
           test.dst != function.terminatorOf(h + 1).dst
        {
            return false
        }

        graph.build(function)
        graph.forgetValues()
        let defs = graph.describeValues(function)
        if graph.predecessorsOf(h).count != 2 or
           graph.predecessorsOf(h + 1).count != 1 or
           graph.predecessorsOf(h + 2).count != 2 or
           graph.predecessorsOf(h + 3).count != 3
        {
            return false
        }

        let increment = function.code[tail.first]
        if increment.op != .Add or
           increment.dst != end.a or
           defs.numberOf(function, increment.b, 0) != 1
        {
            return false
        }

        let counter = increment.a
        if tail.count == 4
        {
            let copy = function.code[tail.first + 1]
            if copy.op != .Copy or
               copy.dst != counter or
               copy.a != increment.dst or
               defs.writes[increment.dst] != 1
            {
                return false
            }
        }
        else if counter != increment.dst
        {
            return false
        }

        if defs.writes[counter] != 2
        {
            return false
        }

        let last    = inner.first + inner.count - 3
        let move    = function.code[last]
        var product = last
        if move.op == .Copy
        {
            if inner.count < 4 or move.dst == test.a
            {
                return false
            }

            product -= 1
        }

        let square = function.code[product]
        if square.op != .Mul or square.a != counter or square.b != counter or square.dst != test.a
        {
            return false
        }

        // Calls reference argument lists shared by the function. Only clone
        // instructions whose operands are part of the instruction itself.
        for k in 2_u32
        {
            let block = function.blocks[h + k]
            for at in block.first until block.first + block.count - 1
            {
                if traitsOf(ref function.code[at]) & .ReadsList
                {
                    return false
                }
            }
        }

        let limit = defs.numberOf(function, end.b, 0)
        let bound = defs.numberOf(function, test.b, 0)
        if limit > MaxEnd or bound == 0 or limit < MinTail
        {
            return false
        }

        // Every visited index fits in 32 bits. Even the last square fits in
        // 64 bits, so the first one outside the interval ends the whole prefix.
        var low  = 0_u64
        var high = limit
        while low < high
        {
            let mid = (low + high) >> 1
            if mid * mid < bound
            {
                low = mid + 1
            }
            else
            {
                high = mid
            }
        }

        if limit - low < MinTail
        {
            return false
        }

        .split = low
        .next  = increment.dst
        let entry = function.blocks[h - 1]
        for at in entry.first until entry.first + entry.count - 1
        {
            let inst = function.code[at]
            if inst.op == .Copy and
               inst.dst == counter and
               defs.numberOf(function, inst.a, MaxEnd) < low
            {
                return true
            }
        }

        return false
    }

    mtd replace(function: *IrFunction, h: u32)
        where ends .code
        where ends .blocks
        where ends function.code
        where ends function.blocks
    {
        .code.clear()
        .blocks.clear()
        var limit = NoValue
        for ref old, i in function.blocks
        {
            let first = cast(u32, .code.count)
            .code.add(function.code[old.first until old.first + old.count - 1])
            var branch = function.code[old.first + old.count - 1]
            if i == h - 1
            {
                limit = function.constant(ref .code, .I64, .split, branch.position)
            }

            if i == h + 3
            {
                branch.dst = function.compute(ref .code, IrInst{op: .LtU, type: .I64, dst: NoValue, a: .next, b: limit, position: branch.position})
            }
            else
            {
                visitTargets(ref branch)
                {
                    if deref target > h + 3
                    {
                        deref target += 3
                    }
                }
            }

            .code.add(branch)
            .blocks.add(IrBlock{first, cast(u32, .code.count) - first})
            if i != h + 3
            {
                continue
            }

            // Keep every original definition, including the comparison that
            // now always gives false. Dead-code removal can trim unused ones.
            for index in [h, h + 1, h + 3]
            {
                let block = function.blocks[index]
                let at    = cast(u32, .code.count)
                .code.add(function.code[block.first until block.first + block.count])
                .blocks.add(IrBlock{at, block.count})
                let last = .code.backPtr()
                if index == h
                {
                    last.a = h + 5
                    last.b = h + 6
                }
                else if index == h + 1
                {
                    deref last = IrInst{op: .Jump, dst: NoValue, a: h + 6, position: last.position}
                }
                else
                {
                    last.a = h + 4
                    last.b = h + 7
                }
            }
        }

        swap(ref function.blocks, ref .blocks)
        swap(ref function.code, ref .code)
    }
}
