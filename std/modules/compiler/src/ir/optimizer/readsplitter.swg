#global internal

using Core

// Reads a vector of a buffer in two times, for a device, when one of its lanes serves long before the others.
//
// ```text
// row = read(p)             w   = read(p).w
// uv  = sample(row.w)       uv  = sample(w)
// ...                       ...
// x   = dot(row.xyz, uv)    row = read(p)
//                           x   = dot(row.xyz, uv)
// ```
//
// The lanes that wait hold registers during all the reads in between, where a shader often needs the most of them. The
// more registers it needs, the fewer invocations a device runs at once, while the second read costs little beside the
// others.
struct ReadSplitter
{
    private
    {
        definitions: maybe *Definitions
        firstReader: Array!{u32}     // Readers of each value, as linked lists
        readers:     Array!{Reader}
        positions:   Array!{u32}     // Rank of each block in the order of the graph, or `NoValue`
        costly:      Array!{u32}     // Number of reads of memory in each block
        added:       Array!{Added}
        code:        Array!{IrInst}
    }
}

private struct Reader
{
    at:    u32     // Index in the code
    block: u32
    next:  u32
}

// A read to write before the instruction `at`.
private struct Added
{
    inst: IrInst
    at:   u32
}

private const MinLanes = 3_u32     // A shorter vector holds too little
private const MinReads = 4_u32     // Between the two parts, for the second one to be worth its cost

impl ReadSplitter
{
    // `graph` must know the loops. Tells whether something changed.
    mtd run(function: *IrFunction, graph: *FlowGraph, resources: [..] const IrResource)->bool
        where ends .definitions
    {
        if not .hasCandidate(function, resources)
        {
            return false
        }

        .definitions = graph.describeValues(function)
        .prepare(function, graph)
        for block in graph.order
        {
            let range = function.blocks[block]
            for at in range.first until range.first + range.count where isWide(ref function.code[at])
            {
                if .isReadOnly(function, resources, ref function.code[at])
                {
                    .split(function, graph, at, block)
                }
            }
        }

        if .added.count == 0
        {
            return false
        }

        .rebuild(function)
        graph.forgetValues()
        return true
    }
}

private func isWide(inst: *const IrInst)->bool => inst.op == .Load and laneCount(inst.type) >= MinLanes

// Tells whether a reader of a vector needs several of its lanes at once. The ones that serve one after the other leave
// their registers one after the other too.
private func needsManyLanes(inst: *const IrInst)->bool => inst.op != .Extract and (inst.op != .Shuffle or laneCount(inst.type) >= MinLanes)

private impl ReadSplitter
{
    mtd const hasCandidate(function: *const IrFunction, resources: [..] const IrResource)->bool
    {
        var hasTable = false
        for resource in resources
        {
            hasTable = hasTable or resource.kind == .ReadBuffer
        }

        if not hasTable
        {
            return false
        }

        for ref inst in function.code where isWide(inst)
        {
            return true
        }

        return false
    }

    mtd prepare(function: *IrFunction, graph: *const FlowGraph)
    {
        reset(ref .firstReader, function.values.count, NoValue)
        reset(ref .positions, function.blocks.count, NoValue)
        reset(ref .costly, function.blocks.count, 0)
        .readers.clear()
        .added.clear()
        for block, rank in graph.order
        {
            .positions[block] = cast(u32, rank)
            let range = function.blocks[block]
            for at in range.first until range.first + range.count
            {
                let inst = ref function.code[at]
                if inst.op == .Load or inst.op == .Compute and readsTexels(deref cast(*const IrDeviceCall, ref inst.detail))
                {
                    .costly[block] += 1
                }

                visitReads(function, inst)
                {
                    let value = deref operand
                    .readers.add(Reader{at, block, .firstReader[value]})
                    .firstReader[value] = cast(u32, .readers.count - 1)
                }
            }
        }
    }

    // Tells whether `load` reads a buffer that the shader never writes.
    mtd const isReadOnly(function: *const IrFunction, resources: [..] const IrResource, load: *const IrInst)->bool
    {
        var value = load.a
        for
        {
            let at = .definitions!.at[value]
            if .definitions.writes[value] != 1 or at == NoValue
            {
                return false
            }

            let inst = ref function.code[at]
            if inst.op == .ResourceAddress
            {
                return resources[inst.detail].kind == .ReadBuffer
            }

            if inst.op != .Add
            {
                return false
            }

            value = inst.a
        }
    }

    // Reads apart the lane that the block of the load at `at` needs, when all the others serve much later.
    mtd split(function: *IrFunction, graph: *const FlowGraph, at, block: u32)
    {
        let load = function.code[at]
        if .definitions!.writes[load.dst] != 1
        {
            return
        }

        // The reader that comes first in the other blocks.
        var lane  = NoValue
        var later = Reader{NoValue, NoValue, NoValue}
        var i     = .firstReader[load.dst]
        while i != NoValue
        {
            let reader = .readers[i]
            i = reader.next
            if reader.block != block
            {
                if later.at == NoValue or .isBefore(reader, later)
                {
                    later = reader
                }

                continue
            }

            let inst = ref function.code[reader.at]
            if inst.op != .Extract or lane != NoValue and lane != inst.detail
            {
                return
            }

            lane = inst.detail
        }

        if lane == NoValue or
           later.at == NoValue or
           not needsManyLanes(ref function.code[later.at]) or
           graph.loopOf[later.block] != graph.loopOf[block] or
           .readsBetween(graph, block, later.block) < MinReads
        {
            return
        }

        i = .firstReader[load.dst]
        while i != NoValue
        {
            if .readers[i].block != block and not graph.dominates(later.block, .readers[i].block)
            {
                return
            }

            i = .readers[i].next
        }

        .rewrite(function, at, block, lane, later.at)
    }

    mtd const isBefore(reader, other: Reader)->bool
    {
        return reader.block == other.block ? reader.at < other.at : .positions[reader.block] < .positions[other.block]
    }

    // Counts the reads of memory of the blocks that a path from `first` to `last` can go through.
    mtd const readsBetween(graph: *const FlowGraph, first, last: u32)->u32
    {
        var count = 0_u32
        for rank in .positions[first] + 1 until .positions[last]
        {
            let block = graph.order[rank]
            if graph.dominates(first, block)
            {
                count += .costly[block]
            }
        }

        return count
    }

    mtd rewrite(function: *IrFunction, at, block, lane, later: u32)
    {
        let load  = function.code[at]
        let type  = laneOf(load.type)
        let near  = function.addValue(type)
        let far   = function.addValue(load.type)
        var whole = load
        whole.dst = far
        .added.add(Added{whole, later})

        let head = ref function.code[at]
        head.type = type
        head.dst  = near
        head.imm  = head.imm + #wrap cast(u64, lane) * sizeOf(type)

        var i = .firstReader[load.dst]
        while i != NoValue
        {
            let reader = .readers[i]
            i = reader.next
            let inst = ref function.code[reader.at]
            if reader.block == block
            {
                inst.op     = .Copy
                inst.a      = near
                inst.b      = NoValue
                inst.detail = 0
                continue
            }

            visitReads(function, inst)
            {
                if deref operand == load.dst
                {
                    deref operand = far
                }
            }
        }
    }

    // Writes the code again with the reads that were added.
    mtd rebuild(function: *IrFunction)
    {
        .code.clear()
        for ref block in function.blocks
        {
            let first = cast(u32, .code.count)
            for at in block.first until block.first + block.count
            {
                for added in .added where added.at == at
                {
                    .code.add(added.inst)
                }

                deref append(ref .code) = function.code[at]
            }

            deref block = IrBlock{first, cast(u32, .code.count) - first}
        }

        swap(ref function.code, ref .code)
    }
}
