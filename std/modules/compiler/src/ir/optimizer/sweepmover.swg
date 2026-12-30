#global internal

using Core

// Keep the first execution of a group of array sweeps and repeat just the
// consumer when the sweeps would always leave exactly the same state.
//
// Each global read by the group is either never written, or first initialized
// all the way through that read. No calls, synchronization or extra entries
// can change the inputs or observe an intermediate write between turns.
struct SweepMover
{
    private
    {
        roles:  Array!{SweepRole}
        places: Array!{SweepPlace}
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
        let address = defs.instructionOf(function, inst.a)
        if inst.imm != 0 or address == null or address.op != .Add or defs.block[inst.a] != block
        {
            return false
        }

        let bytes = cast(u64, sizeOf(inst.type))
        if bytes == 1
        {
            if address.b != sweep.value
            {
                return false
            }
        }
        else
        {
            let offset = defs.instructionOf(function, address.b)
            if offset == null or
               offset.op != .Shl or
               offset.a != sweep.value or
               defs.block[address.b] != block
            {
                return false
            }

            let shift = defs.numberOf(function, offset.b, 64)
            if shift >= 6 or 1_u64 << shift != bytes
            {
                return false
            }
        }

        let base = defs.instructionOf(function, address.a)
        if base == null
        {
            return false
        }

        let total = bytes * sweep.limit
        let place = KeptCode.objectAt(places, base, total + 1)
        if place == NoValue
        {
            return false
        }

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
