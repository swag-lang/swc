#global internal

using Core

// Starts two independent searches together to overlap reads whose addresses depend on
// the previous result. Each search can stop at the current item or on the way to the next.
// Finish a search alone if its partner reaches an exit first.
struct SearchPairs
{
    private
    {
        code:     Array!{IrInst}
        blocks:   Array!{IrBlock}
        names:    Array!{u32}
        role:     Array!{SearchRole}
        limit:    u64
        node:     u32
        zero:     u32
        head:     u32
        position: u32
    }
}

// Only the values of one search get a second set of names. The steps that produce
// the keys stay in order, as do the steps that use the answers.
private enum SearchRole: u8
{
    Fixed
    Producer
    Search
    Consumer
}

private const Copies = 2_u32

// Three blocks to start each search, three for the shared loop, three per search
// to resume, and one to collect the answers. These replace the old six blocks.
private const Extra = 6 * Copies + 4 - 6

impl SearchPairs
{
    mtd run(function: *IrFunction, graph: *FlowGraph, places: [..] const KeptPlace)->bool
        where ends .code
        where ends function.code
        where ends function.blocks
    {
        if function.blocks.count < 8
        {
            return false
        }

        for h in 1 until cast(u32, function.blocks.count) - 5
        {
            let last = function.terminatorOf(h + 5)
            if last.op != .Branch or last.a != h or (last.b >= h and last.b <= h + 5)
            {
                continue
            }

            .head     = h
            .position = last.position
            if .matches(function, graph, places)
            {
                .replace(function)
                return true
            }
        }

        return false
    }
}

private impl SearchPairs
{
    // The first step has already been peeled. Each of the first five blocks either
    // continues or goes to the same final block, which advances the outer counter.
    mtd matches(function: *IrFunction, graph: *FlowGraph, places: [..] const KeptPlace)->bool
    {
        let h    = .head
        let tail = h + 5
        for k in 5_u32
        {
            let last = function.terminatorOf(h + k)
            if last.op != .Branch or last.b != tail or last.a != (k == 4 ? h + 3 : h + k + 1)
            {
                return false
            }
        }

        let first = function.blocks[h].first
        let end   = function.blocks[tail].first + function.blocks[tail].count
        if end - first > 48 or function.blocks[tail].count < 3
        {
            return false
        }

        graph.build(function)
        graph.forgetValues()
        let defs = graph.describeValues(function)
        if not .hasPairs(function, graph, defs)
        {
            return false
        }

        let found     = function.terminatorOf(h).dst
        let firstStep = function.blocks[h + 2]
        let laterTest = function.blocks[h + 3]
        if firstStep.count < 3 or laterTest.count < 2
        {
            return false
        }

        let check = function.code[laterTest.first + laterTest.count - 2]
        if check.op != .Ne or check.dst != function.terminatorOf(h + 3).dst
        {
            return false
        }

        let more = function.code[firstStep.first + firstStep.count - 2]
        if more.op != .Ne or more.type != .I32 or defs.numberOf(function, more.b, 1) != 0
        {
            return false
        }

        .node = more.a
        .zero = more.b
        if defs.writes[.node] != 2 or defs.writes[found] != 3
        {
            return false
        }

        for k in [h + 2, h + 4]
        {
            let block = function.blocks[k]
            if block.count < 3
            {
                return false
            }

            let compare = function.code[block.first + block.count - 2]
            let move    = function.code[block.first + block.count - 3]
            if compare.op != .Ne or
               compare.a != .node or
               compare.b != .zero or
               compare.dst != found or
               function.terminatorOf(k).dst != found or
               move.op != .Select or
               move.dst != .node
            {
                return false
            }
        }

        return .independent(function, defs, found, places) and
               not .narrowKey(function, defs, check.a) and
               not .narrowKey(function, defs, check.b)
    }

    // A few adjacent keys tend to follow the same path through nodes that stay
    // hot. Do not spend the extra branches to overlap their reads.
    mtd const narrowKey(function: *IrFunction, defs: *const Definitions, value: u32)->bool
    {
        const ShortRange = 8_u64
        var key = defs.instructionOf(function, value)
        if not key
        {
            return false
        }

        if key.op == .Add or key.op == .Sub
        {
            if .role[key.a] == .Fixed
            {
                key = defs.instructionOf(function, key.b)
            }
            else if .role[key.b] == .Fixed
            {
                key = defs.instructionOf(function, key.a)
            }
        }

        if not key or (key.op != .And and key.op != .RemU)
        {
            return false
        }

        let bound = defs.numberOf(function, key.b, Swag.U64.Max)
        return key.op == .And ? bound < ShortRange : bound <= ShortRange
    }

    // Only the entry and the back edge reach the head. Starting at zero, unit
    // steps to a positive even limit leave no single search at the end.
    mtd const hasPairs(function: *IrFunction, graph: *const FlowGraph, defs: *const Definitions)->bool
    {
        let h    = .head
        let tail = h + 5
        let end  = function.blocks[tail].first + function.blocks[tail].count
        let test = function.code[end - 2]
        let step = function.code[end - 3]
        if test.op != .LtS or
           test.type != .I32 or
           test.dst != function.terminatorOf(tail).dst or
           step.op != .Add or
           step.dst != step.a or
           step.dst != test.a or
           defs.numberOf(function, step.b, 0) != 1 or
           defs.writes[step.dst] != 2
        {
            return false
        }

        let limit = defs.numberOf(function, test.b, 0)
        if limit < 4 or limit > 0x7FFF_FFFF or limit % Copies != 0
        {
            return false
        }

        let before = function.terminatorOf(h - 1)
        if before.op != .Jump or before.a != h or graph.predecessorsOf(h).count != 2
        {
            return false
        }

        let entry  = function.blocks[h - 1]
        var starts = false
        for i in entry.first until entry.first + entry.count - 1
        {
            let inst = function.code[i]
            if inst.op == .Copy and inst.dst == step.dst and defs.numberOf(function, inst.a, 1) == 0
            {
                starts = true
            }
        }

        if not starts
        {
            return false
        }

        for k in 1 until 6_u32
        {
            let count = k == 3 ? 2_u64 : k == 5 ? 5 : 1
            if graph.predecessorsOf(h + k).count != count
            {
                return false
            }
        }

        return true
    }

    // The second search may run ahead of a first search that never ends.
    // Prefix reads have the same addresses in both and the first search has
    // already made them when it reaches the loop. Each later read has to fit
    // in the current record of one static table. The joint loop checks its index.
    mtd tableFits(function: *IrFunction, defs: *const Definitions, places: [..] const KeptPlace)->bool
    {
        let start   = function.blocks[.head + 1].first
        let first   = function.blocks[.head + 3].first
        let end     = function.blocks[.head + 5].first
        var address = NoValue
        var extent  = 0_u64
        for i in start until end where function.code[i].op == .Load
        {
            let inst = function.code[i]
            if i < first
            {
                if .role[inst.a] != .Fixed
                {
                    return false
                }

                continue
            }

            if address == NoValue and i < function.blocks[.head + 4].first
            {
                address = inst.a
            }

            if address != inst.a or inst.imm > 0xFFFF_FFFF
            {
                return false
            }

            extent = Math.max(extent, inst.imm + sizeOf(inst.type))
        }

        if address == NoValue
        {
            return false
        }

        let sum = defs.instructionOf(function, address)
        if not sum or sum.op != .Add
        {
            return false
        }

        let root   = defs.instructionOf(function, sum.a)
        let offset = defs.instructionOf(function, sum.b)
        if not root or not offset or offset.op != .Shl
        {
            return false
        }

        let power = defs.numberOf(function, offset.b, 64)
        let index = defs.instructionOf(function, offset.a)
        if power >= 32 or
           not index or
           index.op != .ExtendU or
           index.a != .node or
           extent > (1_u64 << power)
        {
            return false
        }

        if root.op == .SlotAddress and root.imm == 0
        {
            .limit = cast(u64, function.slots[root.a].size) >> power
        }
        else
        {
            // Module places include a trailing byte.
            let place = KeptCode.objectAt(places, root, 1)
            if place == NoValue
            {
                return false
            }

            .limit = (places[place].size - 1) >> power
        }

        // Tiny tables rarely have enough levels to pay for pairing the walks.
        return .limit >= 16 and .limit <= 0xFFFF_FFFF
    }

    // No stores, calls, guards or atomic accesses. Outside the mutable cursor
    // and the answer, each temporary has one definition dominating all its uses.
    mtd independent(function: *IrFunction, defs: *const Definitions, found: u32, places: [..] const KeptPlace)->bool
    {
        let h    = .head
        let tail = h + 5
        reset(ref .role, function.values.count, SearchRole.Fixed)
        var begins = false
        for k in h to tail
        {
            let block = function.blocks[k]
            for i in block.first until block.first + block.count - 1
            {
                let inst = function.code[i]
                switch inst.op
                {
                case .Load:
                    if k == h or k == tail or inst.type > .I64
                    {
                        return false
                    }

                case .RemU:
                    if inst.type != .I32 or (defs.numberOf(function, inst.b, 0) & 0xFFFF_FFFF) == 0
                    {
                        return false
                    }

                case .Add, .Mul, .Shl, .ShrU, .Sub, .And, .Or, .Xor, .Copy,
                     .ExtendU, .ExtendS, .Select, .LtU, .LtS, .Eq, .Ne:
                    break

                default:
                    return false
                }

                let v = inst.dst
                if v == found or v == .node
                {
                    if v == found and k == h
                    {
                        begins = true
                    }

                    .role[v] = .Search
                }
                else if .role[v] != .Fixed
                {
                    return false
                }
                else if k == tail
                {
                    .role[v] = .Consumer
                }
                else if not defs.isVariable[v]
                {
                    .role[v] = .Search
                }
                else if k == h
                {
                    .role[v] = .Producer
                }
                else
                {
                    return false
                }
            }
        }

        if not begins or not .tableFits(function, defs, places)
        {
            return false
        }

        // Before the first step, a zero cursor marks a search that never reached it.
        // This extra write cannot be seen in the prefix, the answer, or after the loop.
        for ref block, index in function.blocks
        {
            let inside = index >= h and index <= tail
            for i in block.first until block.first + block.count
            {
                let inst    = ref function.code[i]
                var invalid = false
                visitReads(function, inst)
                {
                    let v = deref operand
                    if v == .node and
                       (not inside or
                        index == tail or
                        index < h + 2 or
                        (index == h + 2 and i != block.first + block.count - 2))
                    {
                        invalid = true
                    }

                    if inside
                    {
                        if v == found and index != tail and inst.op != .Branch
                        {
                            invalid = true
                        }

                        if .role[v] == .Producer and index != h
                        {
                            invalid = true
                        }

                        if .role[v] == .Consumer and index != tail
                        {
                            invalid = true
                        }
                    }
                }

                if invalid
                {
                    return false
                }
            }
        }

        return true
    }

    // Keep the original names for the last search, whose results can outlive the pair.
    mtd name(function: *IrFunction, v, lane: u32)->u32
    {
        if lane == Copies - 1 or v >= .role.count or .role[v] != .Search
        {
            return v
        }

        let at = lane * .role.count + v
        if .names[at] == NoValue
        {
            .names[at] = function.addValue(function.values[v])
        }

        return .names[at]
    }

    mtd write(function: *IrFunction, k, lane: u32)->u32
    {
        let block = function.blocks[.head + k]
        for i in block.first until block.first + block.count - 1
        {
            var inst = function.code[i]
            visitReads(function, ref inst)
            {
                deref operand = .name(function, deref operand, lane)
            }

            inst.dst = .name(function, inst.dst, lane)
            .code.add(inst)
        }

        return .name(function, function.terminatorOf(.head + k).dst, lane)
    }

    mtd branch(first, test, yes, no: u32)
    {
        if yes == no
        {
            .code.add(IrInst{op: .Jump, dst: NoValue, a: yes, b: NoValue, position: .position})
        }
        else
        {
            .code.add(IrInst{op: .Branch, dst: test, a: yes, b: no, position: .position})
        }

        .blocks.add(IrBlock{first, cast(u32, .code.count) - first})
    }

    mtd active(function: *IrFunction, lane: u32)->u32
    {
        return function.compute(ref .code, IrInst{op: .Ne, type: .I32, dst: NoValue, a: .name(function, .node, lane), b: .zero, position: .position})
    }

    mtd replace(function: *IrFunction)
    {
        let h   = .head
        let old = OldLoop{head: h, tail: h + 5, next: NoValue, added: Extra}
        .code.clear()
        .blocks.clear()
        reset(ref .names, .role.count * (Copies - 1), NoValue)
        for i in h
        {
            old.copyBlock(function, ref .code, ref .blocks, i)
        }

        let gate   = h + Copies * 3
        let resume = gate + 3

        // The first step in each search runs separately. An exit at the root
        // leaves its answer intact and the cursor zero.
        for lane in Copies
        {
            let here = h + lane * 3
            for k in 3_u32
            {
                let first = cast(u32, .code.count)
                if k == 0
                {
                    .code.add(IrInst{op: .Copy, type: .I32, dst: .name(function, .node, lane), a: .zero, b: NoValue, position: .position})
                }

                let test = .write(function, k, lane)
                .branch(first, test, here + k + 1, here + 3)
            }
        }

        // Test both cursors before any load and both stopping conditions before
        // advancing either cursor. The comparisons yield exactly zero or one.
        for k in 3_u32
        {
            let first = cast(u32, .code.count)
            var all   = NoValue
            for lane in Copies
            {
                let test = k == 0 ? .active(function, lane) : .write(function, k + 2, lane)
                all = lane == 0 ? test : function.compute(ref .code, IrInst{op: .And, type: .I8, dst: NoValue, a: all, b: test, position: .position})
            }

            if k != 1
            {
                // Out of range means resume in order, never skip a read of the original loop.
                let limit = function.compute(ref .code, IrInst{op: .Const, type: .I32, dst: NoValue, imm: .limit, position: .position})
                let fits  = function.compute(ref .code, IrInst{op: .LtU, type: .I32, dst: NoValue, a: .node, b: limit, position: .position})
                all = function.compute(ref .code, IrInst{op: .And, type: .I8, dst: NoValue, a: all, b: fits, position: .position})
            }

            .branch(first, all, k == 1 ? gate + 2 : gate + 1, resume)
        }

        // If a key matched, the cursors have not moved. Repeating the read is
        // safe since nothing writes. A zero cursor always bypasses the load.
        for lane in Copies
        {
            let here  = resume + lane * 3
            let first = cast(u32, .code.count)
            .branch(first, .active(function, lane), here + 1, here + 3)
            for k in 2_u32
            {
                let start = cast(u32, .code.count)
                let test  = .write(function, k + 3, lane)
                .branch(start, test, k == 0 ? here + 2 : here + 1, here + 3)
            }
        }

        let first = cast(u32, .code.count)
        var test  = NoValue
        for lane in Copies
        {
            test = .write(function, 5, lane)
        }

        .branch(first, test, h, old.targetOf(h + 5, function.terminatorOf(h + 5).b))
        for i in h + 6 until cast(u32, function.blocks.count)
        {
            old.copyBlock(function, ref .code, ref .blocks, i)
        }

        swap(ref function.code, ref .code)
        swap(ref function.blocks, ref .blocks)
    }
}
