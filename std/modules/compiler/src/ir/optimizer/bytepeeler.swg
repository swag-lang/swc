#global internal

using Core

// In a base-128 reader each successive byte contributes seven bits. The running shift
// starts at zero, so the first turns can use constant shifts and constant offsets from
// the initial index. Keep the loop after the copies for longer and malformed inputs.
struct BytePeeler
{
    private
    {
        code:     Array!{IrInst}
        path:     [3] u32     // A byte test and up to two guards, of the index and of the shift
        count:    u32
        distance: u32
    }
}

private const GroupBits = 7_u64
private const Turns     = 6_u32
private const MaxSize   = 20_u32     // At most 120 instructions before folding constants

impl BytePeeler
{
    mtd run(function: *IrFunction, graph: *FlowGraph)->bool
        where ends .code
        where ends function.code
        where ends function.blocks
    {
        for item, i in graph.loops
        {
            let loop = cast(u32, i)
            if graph.loopOf[item.header] != loop or not .findPath(function, graph, loop, item.header)
            {
                continue
            }

            var entry = NoValue
            for source in graph.predecessorsOf(item.header) where not graph.isInLoop(source, loop)
            {
                if entry != NoValue
                {
                    entry = NoValue
                    break
                }

                entry = source
            }

            if entry != NoValue and .starts(function, graph, entry)
            {
                .peel(function, entry)
                return true
            }
        }

        return false
    }
}

private impl BytePeeler
{
    // At every branch one edge continues and the other leaves. No arm inside
    // the loop can skip a load or change the distance between two shifts.
    mtd findPath(function: *IrFunction, graph: *FlowGraph, loop, header: u32)->bool
    {
        var readsByte, shifts, joins: bool
        var size  = 0_u32
        var index = header
        .count    = 0
        .distance = NoValue
        while .count < .path.count
        {
            let block = function.blocks[index]
            let last  = function.terminatorOf(index)
            size += block.count
            if last.op != .Branch or size > MaxSize or graph.loopOf[index] != loop
            {
                return false
            }

            let stays = graph.isInLoop(last.a, loop)
            if stays == graph.isInLoop(last.b, loop)
            {
                return false
            }

            for at in block.first until block.first + block.count - 1
            {
                let inst = ref function.code[at]
                switch inst.op
                {
                case .Load:
                    readsByte = readsByte or inst.type == .I8

                case .Shl:
                    shifts = true

                case .Or:
                    joins = true

                case .Add:
                    if inst.type == .I32 and
                       inst.dst == inst.a and
                       graph.describeValues(function).numberOf(function, inst.b, 0) == GroupBits
                    {
                        .distance = inst.dst
                    }

                case .ExtendU, .And, .LtS, .LeU:
                    break

                default:
                    return false
                }
            }

            .path[.count] = index
            .count        += 1
            index         = stays ? last.a : last.b
            if index == header
            {
                return readsByte and shifts and joins and .distance != NoValue
            }
        }

        return false
    }

    // The branch on the sign bit of the first byte can lead through a separate
    // block when the first shift needs no check. Do not peel the remainder again.
    mtd starts(function: *IrFunction, graph: *FlowGraph, index: u32)->bool
    {
        var entry = index
        if function.terminatorOf(index).op == .Jump
        {
            let before = graph.predecessorsOf(index)
            if before.count != 1
            {
                return false
            }

            entry = before[0]
        }

        let block = function.blocks[entry]
        if block.count < 4 or function.terminatorOf(entry).op != .Branch
        {
            return false
        }

        let test = ref function.code[block.first + block.count - 2]
        let load = ref function.code[block.first + block.count - 3]
        if test.op != .LtS or
           test.type != .I8 or
           test.a != load.dst or
           load.op != .Load or
           function.terminatorOf(entry).dst != test.dst
        {
            return false
        }

        let definitions = graph.describeValues(function)
        for j in block.first until block.first + block.count where function.code[j].dst == .distance
        {
            let start = ref function.code[j]
            return start.op == .Const and start.imm == 0 or start.op == .Copy and definitions.numberOf(function, start.a, 1) == 0
        }

        return false
    }

    // Redirect only the entry and the continuing edges. Every exit, including
    // each trap and its source position, is unchanged. The last copy returns
    // to the original header with exactly the state the loop would have.
    mtd peel(function: *IrFunction, entry: u32)
    {
        let first = cast(u32, function.blocks.count)
        let at    = function.blocks[entry].first + function.blocks[entry].count
        .code.clear()
        visitTargets(function.terminatorOf(entry))
        {
            if deref target == .path[0]
            {
                deref target = first
            }
        }

        for _ in Turns
        {
            for i in .count
            {
                let source = function.blocks[.path[i]]
                let begin  = cast(u32, .code.count)
                .code.add(function.code[source.first until source.first + source.count])
                let old  = .path[(i + 1) % .count]
                let next = cast(u32, function.blocks.count) + 1
                visitTargets(.code.backPtr())
                {
                    if deref target == old and next != first + Turns * .count
                    {
                        deref target = next
                    }
                }

                function.blocks.add(IrBlock{at + begin, source.count})
            }
        }

        function.code.insertAt(at, .code.toSlice())
        for i in first where function.blocks[i].first >= at
        {
            function.blocks[i].first += cast(u32, .code.count)
        }
    }
}
