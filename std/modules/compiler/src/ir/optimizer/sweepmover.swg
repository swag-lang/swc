#global internal

using Core

// Keep the first execution of a group of array sweeps and repeat just the
// consumer when the sweeps would always leave exactly the same state.
//
// Each global read by the group is either never written, or first initialized
// all the way through that read. No calls, synchronization or extra entries
// can change the inputs or observe an intermediate write between turns.
//
// When the values differ on each turn but a single sweep fills the same
// array in full, the reads after it can instead select which elements to
// compute before the last turn.
struct SweepMover
{
    private
    {
        roles:   Array!{SweepRole}
        samples: Array!{u64}
        places:  Array!{SweepPlace}
    }
}

private enum SweepRole: u8
{
    Unseen
    Input
    Defined
}

private struct SweepPlace
{
    index: u32
    bytes: u64     // Initialized prefix. Zero means the place must remain read-only.
}

impl SweepMover
{
    // Before vectorizing checked loops, look for a guarded sweep whose
    // inputs can only change in a short prefix between two turns.
    mtd repeatPrefix(f: *IrFunction, graph: *FlowGraph, places: [..] const KeptPlace)->bool
    {
        if places.count == 0 or f.isStrictFloat or f.blocks.count < 6
        {
            return false
        }

        for t in 4 until cast(u32, f.blocks.count)
        {
            let outer = f.terminatorOf(t)
            if outer.op != .Branch or
               outer.a == 0 or
               outer.a > t - 3 or
               (outer.b >= outer.a and outer.b <= t)
            {
                continue
            }

            let latch = f.terminatorOf(t - 1)
            if latch.op == .Branch and
               latch.a == outer.a + 1 and
               latch.b == t and
               .sample(f, graph, places, outer.a, t)
            {
                return true
            }
        }

        return false
    }

    mtd run(function: *IrFunction, graph: *FlowGraph, places: [..] const KeptPlace)->bool
    {
        if places.count == 0 or function.blocks.count < 4 or function.isStrictFloat
        {
            return false
        }

        for tail in 2 until cast(u32, function.blocks.count)
        {
            let last = function.terminatorOf(tail)
            if last.op != .Branch or last.a > tail - 2 or (last.b >= last.a and last.b <= tail)
            {
                continue
            }

            if .matches(function, graph, places, last.a, tail)
            {
                // All definitions in the sweeps stay available, including
                // those read on exit. Keep every turn of the final block.
                let block = function.blocks[tail]
                function.code[block.first + block.count - 1].a = tail
                return true
            }

            if last.a == tail - 2 and last.a != 0 and .sample(function, graph, places, last.a, tail)
            {
                return true
            }
        }

        return false
    }
}

private impl SweepMover
{
    mtd matches(function: *IrFunction, graph: *FlowGraph, places: [..] const KeptPlace, head, tail: u32)->bool
    {
        // Every block leads to its successor, possibly after repeating a
        // sequence starting earlier. There is no path that skips a write.
        var stores = false
        for i in head until tail
        {
            let end = function.terminatorOf(i)
            if end.op == .Jump and end.a == i + 1
            {
                continue
            }

            if end.op != .Branch or end.b != i + 1 or end.a <= head or end.a > i
            {
                return false
            }

            if end.a == i
            {
                let block = function.blocks[i]
                for at in block.first until block.first + block.count - 1 where function.code[at].op == .Store
                {
                    stores = true
                }
            }
        }

        if not stores
        {
            return false
        }

        graph.build(function)
        for i in head + 1 until tail + 1
        {
            for source in graph.predecessorsOf(i) where source < head or source >= tail
            {
                return false
            }
        }

        graph.forgetValues()
        let defs = graph.describeValues(function)
        .places.clear()
        reset(ref .roles, function.values.count, SweepRole.Unseen)
        for i in head until tail + 1
        {
            let block = function.blocks[i]
            var sweep: RowCounter
            for at in block.first until block.first + block.count
            {
                let inst   = ref function.code[at]
                let traits = traitsOf(inst)
                if inst.op == .Packed or
                   inst.op == .Compute or
                   (not (traits & .Ends) and
                    inst.op != .Load and
                    inst.op != .Store and
                    traits & (.LoadsMemory | .Effect))
                {
                    return false
                }

                // The consumer must not change any value the group reads
                // or writes, including the final values it leaves on exit.
                if i == tail
                {
                    if inst.op == .Store or (writesValue(inst) and .roles[inst.dst] != .Unseen)
                    {
                        return false
                    }

                    continue
                }

                // Follow execution order, independent of how the blocks are
                // stored. A read before the first write makes a value an input.
                visitReads(function, inst)
                {
                    if .roles[deref operand] == .Unseen
                    {
                        .roles[deref operand] = .Input
                    }
                }

                if writesValue(inst)
                {
                    if .roles[inst.dst] == .Input
                    {
                        return false
                    }

                    .roles[inst.dst] = .Defined
                }

                if inst.op == .Load or inst.op == .Store
                {
                    if not sweep.limit
                    {
                        if i == 0 or
                           function.terminatorOf(i).op != .Branch or
                           function.terminatorOf(i).a != i or
                           graph.predecessorsOf(i).count != 2 or
                           function.terminatorOf(i - 1).op != .Jump or
                           not sweep.find(function, defs, i, i)
                        {
                            return false
                        }
                    }

                    if at >= sweep.step or not .access(function, defs, places, i, sweep, inst)
                    {
                        return false
                    }
                }
            }
        }

        return true
    }

    mtd access(function: *IrFunction, defs: *const Definitions, places: [..] const KeptPlace, block: u32, sweep: RowCounter, inst: *const IrInst)->bool
    {
        let place = sweepPlace(function, defs, places, block, sweep, inst)
        if place == NoValue
        {
            return false
        }

        let total = cast(u64, sizeOf(inst.type)) * sweep.limit
        for ref seen in .places where seen.index == place
        {
            if inst.op == .Load
            {
                return not seen.bytes or total <= seen.bytes
            }

            if not seen.bytes
            {
                return false
            }

            seen.bytes = Math.max(seen.bytes, total)
            return true
        }

        .places.add(SweepPlace{place, inst.op == .Store ? total : 0})
        return true
    }
}

private func sweepPlace(function: *IrFunction, defs: *const Definitions, places: [..] const KeptPlace, block: u32, sweep: RowCounter, inst: *const IrInst)->u32
{
    let address = defs.instructionOf(function, inst.a)
    if inst.imm != 0 or
       address == null or
       address.op != .Add or
       (defs.block[inst.a] < sweep.block or defs.block[inst.a] > block)
    {
        return NoValue
    }

    let bytes = cast(u64, sizeOf(inst.type))
    if bytes == 1
    {
        if address.b != sweep.value
        {
            return NoValue
        }
    }
    else
    {
        let offset = defs.instructionOf(function, address.b)
        if offset == null or
           offset.op != .Shl or
           offset.a != sweep.value or
           (defs.block[address.b] < sweep.block or defs.block[address.b] > block)
        {
            return NoValue
        }

        let shift = defs.numberOf(function, offset.b, 64)
        if shift >= 6 or 1_u64 << shift != bytes
        {
            return NoValue
        }
    }

    let base = defs.instructionOf(function, address.a)
    if base == null
    {
        return NoValue
    }

    let total = bytes * sweep.limit
    return KeptCode.objectAt(places, base, total + 1)
}

// An array overwritten in full on every turn need only supply the elements
// read before its next overwrite. Compute the whole array on the last turn.
// Retain the last element on every turn to reproduce all loop exit values.
private impl SweepMover
{
    mtd sample(f: *IrFunction, graph: *FlowGraph, places: [..] const KeptPlace, h, t: u32)->bool
    {
        let start   = f.terminatorOf(h - 1)
        let setup   = f.terminatorOf(h)
        let end     = f.terminatorOf(t - 1)
        let body    = f.blocks[t - 1]
        let guarded = t != h + 2
        if start.op != .Jump or
           start.a != h or
           setup.op != .Jump or
           setup.a != h + 1 or
           end.op != .Branch or
           end.a != h + 1 or
           end.b != t or
           body.count > 32
        {
            return false
        }

        for i in h + 1 until t - 1
        {
            let last = f.terminatorOf(i)
            if last.op != .Branch or
               last.b != i + 1 or
               f.blocks[last.a].count != 1 or
               not isStop(f, last.a)
            {
                return false
            }
        }

        graph.build(f)
        if graph.predecessorsOf(h).count != 2 or
           graph.predecessorsOf(h + 1).count != 2 or
           graph.predecessorsOf(t).count != 1
        {
            return false
        }

        for i in h + 2 until t where graph.predecessorsOf(i).count != 1
        {
            return false
        }

        graph.forgetValues()
        let defs = graph.describeValues(f)
        let tail = f.blocks[t]
        if tail.count < 3
        {
            return false
        }

        let type = f.code[tail.first + tail.count - 2].type
        var sweep, turns: RowCounter
        if not sweep.find(f, defs, h + 1, t - 1) or
           sweep.limit < 256 or
           sweep.step <= body.first or
           (type != .I64 and type != .I32) or
           not turns.find(f, defs, h, t, type: type) or
           turns.limit < 2
        {
            return false
        }

        // Selecting the next index can cost a vectorized first pass.
        // Leave short repetitions to the checked loop vectorizer.
        if guarded and turns.limit < 32
        {
            return false
        }

        // The loop test and the optional temporary before the counter
        // copy must not themselves carry state from the previous element.
        let step = f.code[sweep.step]
        if defs.isVariable[end.dst] or (step.dst != sweep.value and defs.isVariable[step.dst])
        {
            return false
        }

        let store = ref f.code[sweep.step - 1]
        if store.op != .Store or not isInteger(store.type)
        {
            return false
        }

        let output = sweepPlace(f, defs, places, t - 1, sweep, store)
        if output == NoValue
        {
            return false
        }

        var stride = 8_u64

        // Every skipped calculation is total, with no recurrence besides
        // the cursor. The only write is to an array disjoint from all inputs.
        for i in h + 1 until t
        {
            let block = f.blocks[i]
            let stop  = i == t - 1 ? sweep.step - 1 : block.first + block.count - 1
            for at in block.first until stop
            {
                let inst = ref f.code[at]
                if inst.op == .Load
                {
                    stride = Math.min(stride, cast(u64, sizeOf(inst.type)))
                    let input = sweepPlace(f, defs, places, i, sweep, inst)
                    if not isInteger(inst.type) or input == NoValue or input == output
                    {
                        return false
                    }
                }
                else if not isTotalInteger(inst) and not (guarded and isIntegerLess(inst.op))
                {
                    return false
                }

                if defs.isVariable[inst.dst]
                {
                    return false
                }
            }

            // Only the element index may vary. Each guard must test
            // an expression of this element and invariant values.
            if guarded
            {
                for at in block.first until stop + 1
                {
                    visitReads(f, ref f.code[at])
                    {
                        if deref operand != sweep.value and defs.isVariable[deref operand]
                        {
                            return false
                        }
                    }
                }
            }
        }

        let setupBlock = f.blocks[h]
        if guarded and setupBlock.count != 2
        {
            return false
        }

        for at in setupBlock.first until setupBlock.first + setupBlock.count - 1 where not isTotalInteger(ref f.code[at])
        {
            return false
        }

        var prefix = 1_u64
        .samples.clear()
        let bytes = cast(u64, sizeOf(store.type))
        for at in tail.first until turns.step
        {
            let inst = ref f.code[at]
            if inst.op != .Load and inst.op != .Store
            {
                if not isTotalInteger(inst)
                {
                    return false
                }

                continue
            }

            // Bound even the accesses to other globals. A fault or an
            // indirect alias could otherwise expose the missing elements.
            let base = defs.instructionOf(f, inst.a)
            if base == null or not isInteger(inst.type) or inst.imm > 1 << 30
            {
                return false
            }

            let place = KeptCode.objectAt(places, base, inst.imm + sizeOf(inst.type) + 1)
            if place == NoValue
            {
                return false
            }

            if guarded
            {
                if inst.op == .Store
                {
                    // Cover every byte possibly changed, regardless of which
                    // input array is written.
                    prefix = Math.max(prefix, inst.imm + sizeOf(inst.type))
                    if place == output or prefix > 64
                    {
                        return false
                    }
                }

                continue
            }

            if place == output
            {
                let index = inst.imm / bytes
                if inst.op != .Load or
                   inst.type != store.type or
                   inst.imm % bytes != 0 or
                   index >= sweep.limit
                {
                    return false
                }

                if index + 1 < sweep.limit
                {
                    if .samples.count == 4
                    {
                        return false
                    }

                    .samples.add(index)
                }
            }
        }

        if guarded
        {
            // The read of element i starts at least i * stride bytes
            // from its base, even with inputs of different widths.
            let elements = (prefix + stride - 1) / stride
            if elements * 16 > sweep.limit
            {
                return false
            }

            .emitPrefix(f, t, sweep, turns, elements)
            return true
        }

        .samples.add(sweep.limit - 1)
        .emitSamples(f, h, sweep, turns)
        return true
    }

    // The first complete sweep has checked the suffix. Repeat the
    // possibly changed prefix in order, preserving all traps. The last
    // element reproduces every value available when leaving the loop.
    mtd emitPrefix(f: *IrFunction, t: u32, sweep, turns: RowCounter, prefix: u64)
    {
        let test = f.code[f.blocks[t].first + f.blocks[t].count - 2]
        let pos  = test.position
        let gate = f.addBlock()
        f.terminatorOf(t - 1).a = gate
        f.beginBlock(gate)
        let zero    = f.constant(ref f.code, test.type, 0, pos)
        let first   = f.compute(ref f.code, IrInst{op: .Eq, type: test.type, a: turns.value, b: zero, position: pos})
        let length  = f.constant(ref f.code, .I64, prefix, pos)
        let changed = f.compute(ref f.code, IrInst{op: .LtU, type: .I64, a: sweep.value, b: length, position: pos})
        let keep    = f.compute(ref f.code, IrInst{op: .Or, type: .I8, a: first, b: changed, position: pos})
        let last    = f.constant(ref f.code, .I64, sweep.limit - 1, pos)
        f.code.add(IrInst{op: .Select, dst: sweep.value, type: .I64, a: sweep.value, b: last, imm: keep, position: pos})
        f.code.add(IrInst{op: .Jump, dst: NoValue, a: sweep.block, position: pos})
        f.blocks[gate].count = cast(u32, f.code.count) - f.blocks[gate].first
    }

    mtd emitSamples(f: *IrFunction, h: u32, sweep, turns: RowCounter)
    {
        let body    = f.blocks[h + 1]
        let test    = f.code[f.blocks[h + 2].first + f.blocks[h + 2].count - 2]
        let pos     = test.position
        let gate    = f.addBlock()
        let partial = f.addBlock()
        f.terminatorOf(h).a = gate
        f.beginBlock(gate)
        let last = f.constant(ref f.code, test.type, turns.limit - 1, pos)
        let more = f.compute(ref f.code, IrInst{op: test.op, type: test.type, a: turns.value, b: last, position: pos})
        f.code.add(IrInst{op: .Branch, dst: more, a: partial, b: h + 1, position: pos})
        f.blocks[gate].count = cast(u32, f.code.count) - f.blocks[gate].first
        f.beginBlock(partial)
        for index in .samples
        {
            f.code.add(IrInst{op: .Const, dst: sweep.value, type: .I64, imm: index, position: pos})
            let end = index + 1 == sweep.limit ? body.first + body.count - 1 : sweep.step
            for at in body.first until end
            {
                let inst = f.code[at]
                f.code.add(inst)
            }
        }

        f.code.add(IrInst{op: .Jump, dst: NoValue, a: h + 2, position: pos})
        f.blocks[partial].count = cast(u32, f.code.count) - f.blocks[partial].first
    }
}

private func isTotalInteger(inst: *const IrInst)->bool
{
    switch inst.op
    {
    case .Const, .Copy, .Truncate, .ExtendU, .ExtendS, .Add,
         .Sub, .Mul, .Xor, .And, .Or, .Shl, .ShrU, .ShrS:
        return isInteger(inst.type)

    default: return false
    }
}
