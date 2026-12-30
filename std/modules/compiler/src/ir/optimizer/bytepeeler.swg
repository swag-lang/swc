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
    mtd run(function: *IrFunction, graph: *FlowGraph, places: [..] const KeptPlace)->bool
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
                let word   = .readWord(function, graph, entry, places)
                let finish = word.capacity == 0 ? ByteEnd{} : .directEnd(function, graph, entry, word)
                .peel(function, entry)
                if word.capacity != 0
                {
                    .wordPath(function, entry, word, finish)
                }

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

private struct ByteWord
{
    base, cursor, total, byte, exit: u32
    capacity: u64
}

private struct ByteEnd
{
    block, drop: u32
    result: u32 = NoValue
    skipsFirst: bool
}

private impl BytePeeler
{
    // Recognize the four values that a counted base-128 scan changes.
    // The word path will deliver those values at the original final byte.
    mtd readWord(f: *IrFunction, graph: *FlowGraph, entry: u32, places: [..] const KeptPlace)->ByteWord
    {
        let first = f.blocks[entry]
        let branch = f.terminatorOf(entry)
        if places.count == 0 or .count == 2 or branch.op != .Branch or branch.a != .path[0] or first.count < 4
        {
            return {}
        }

        let defs    = graph.describeValues(f)
        let test    = f.code[first.first + first.count - 2]
        let load    = f.code[first.first + first.count - 3]
        let address = ref f.code[first.first + first.count - 4]
        if test.op != .LtS or test.type != .I8 or test.a != load.dst or test.dst != branch.dst or
           defs.numberOf(f, test.b, 1) != 0 or load.op != .Load or load.type != .I8 or load.imm != 0 or
           address.op != .Add or address.type != .I64 or address.dst != load.a
        {
            return {}
        }

        let allocation = defs.instructionOf(f, address.a)
        if not allocation or allocation.op != .GlobalAddress or allocation.detail != 0 or allocation.a == WholeData
        {
            return {}
        }

        let place = KeptCode.findPlace(places, allocation.imm)
        if place == NoValue or places[place].offset != allocation.imm or places[place].size <= 8
        {
            return {}
        }

        let head  = f.blocks[.path[0]]
        let body  = f.blocks[.path[.count == 1 ? 0 : 1]]
        let tail  = f.blocks[.path[.count == 1 ? 0 : 2]]
        if (.count == 1 and head.count != 12) or
           (.count == 3 and (head.count != 5 or body.count != 7 or tail.count != 4))
        {
            return {}
        }

        let at     = head.first
        let begin  = body.first + (.count == 1 ? 3 : 0)
        let end    = tail.first + tail.count - 4
        let mask   = f.code[at]
        let octet  = f.code[at + 1]
        let width  = f.code[at + 2]
        let amount = f.code[begin]
        let part   = f.code[begin + 1]
        let join   = f.code[begin + 2]
        let step   = f.code[begin + 3]
        let bits   = f.code[begin + 4]
        if mask.op != .And or mask.type != .I8 or mask.a != load.dst or defs.numberOf(f, mask.b, 0) != 127 or
           octet.op != .ExtendU or octet.type != .I64 or octet.a != mask.dst or
           width.op != .ExtendU or width.type != .I64 or width.a != .distance or
           amount.op != .And or amount.type != .I64 or amount.a != width.dst or defs.numberOf(f, amount.b, 0) != 63 or
           part.op != .Shl or part.type != .I64 or part.a != octet.dst or part.b != amount.dst or
           join.op != .Or or join.type != .I64 or join.a != join.dst or join.b != part.dst or
           step.op != .Add or step.type != .I64 or step.a != step.dst or defs.numberOf(f, step.b, 0) != 1 or
           bits.op != .Add or bits.type != .I32 or bits.a != .distance or bits.dst != .distance or
           defs.numberOf(f, bits.b, 0) != GroupBits
        {
            return {}
        }

        let cursor = step.dst
        if cursor == join.dst or not .startsWord(f, defs, first, cursor, address.b)
        {
            return {}
        }

        if .count == 3 and
           (not guardStops(f, defs, head.first + 3, width.dst, 64, .path[1], .BadShift) or
            not guardStops(f, defs, body.first + 5, cursor, places[place].size - 1, .path[2], .Bounds))
        {
            return {}
        }

        let next = f.code[end]
        let byte = f.code[end + 1]
        let sign = f.code[end + 2]
        let more = f.code[end + 3]
        if next.op != .Add or next.type != .I64 or next.a != address.a or next.b != cursor or
           byte.op != .Load or byte.type != .I8 or byte.dst != load.dst or byte.a != next.dst or byte.imm != 0 or
           sign.op != .LtS or sign.type != .I8 or sign.a != byte.dst or defs.numberOf(f, sign.b, 1) != 0 or
           more.dst != sign.dst or more.a != .path[0] or more.b != branch.b or
           not .hasOnlyState(f, defs, cursor, join.dst, byte.dst)
        {
            return {}
        }

        return {address.a, cursor, join.dst, byte.dst, branch.b, places[place].size - 1}
    }

    mtd startsWord(f: *IrFunction, defs: *const Definitions, block: IrBlock, cursor, start: u32)->bool
    {
        var starts = cursor == start
        var zero = false
        for inst in f.code[block.first until block.first + block.count - 4] where writesValue(inst)
        {
            if inst.dst == cursor and cursor != start
            {
                if starts or inst.op != .Copy or inst.type != .I64 or inst.a != start
                {
                    return false
                }

                starts = true
            }
            else if starts and cursor != start and inst.dst == start
            {
                return false
            }

            if inst.dst == .distance
            {
                if zero or (inst.op != .Const or inst.imm != 0) and
                           (inst.op != .Copy or defs.numberOf(f, inst.a, 1) != 0)
                {
                    return false
                }

                zero = true
            }
        }

        return starts and zero
    }

    func guardStops(f: *IrFunction, defs: *const Definitions, at, value: u32, limit: u64, next: u32, reason: IrTrap)->bool
    {
        let test = f.code[at]
        let jump = f.code[at + 1]
        let stop = f.terminatorOf(jump.a)
        return test.op == .LeU and test.type == .I64 and test.b == value and
               defs.numberOf(f, test.a, Swag.U64.Max) == limit and jump.dst == test.dst and jump.b == next and
               f.blocks[jump.a].count == 1 and stop.op == .Trap and stop.imm == cast(u8, reason)
    }

    // Values internal to the skipped per-byte computations must stay there.
    mtd hasOnlyState(f: *IrFunction, defs: *const Definitions, cursor, total, byte: u32)->bool
    {
        for block in .path[0 until .count]
        {
            let part = f.blocks[block]
            for i in part.first until part.first + part.count where writesValue(ref f.code[i])
            {
                let value = f.code[i].dst
                if defs.isVariable[value] and value != cursor and value != total and value != byte and value != .distance
                {
                    return false
                }
            }
        }

        for block, index in f.blocks where not .onPath(cast(u32, index))
        {
            for i in block.first until block.first + block.count
            {
                var escapes = false
                visitReads(f, ref f.code[i])
                {
                    let value = deref operand
                    if not defs.isVariable[value] and .onPath(defs.block[value])
                    {
                        escapes = true
                    }
                }

                if escapes
                {
                    return false
                }
            }
        }

        return true
    }

    mtd onPath(block: u32)->bool
    {
        for part in .path[0 until .count] where part == block
        {
            return true
        }

        return false
    }

    // Recognize a final byte that only contributes to the result. The word
    // path can then provide that whole result and resume after the last OR.
    mtd directEnd(f: *IrFunction, graph: *FlowGraph, entry: u32, shape: ByteWord)->ByteEnd
    {
        let defs  = graph.describeValues(f)
        let exit  = f.blocks[shape.exit]
        if exit.count < 4
        {
            return {}
        }

        let octet = f.code[exit.first]
        let width = f.code[exit.first + 1]
        if octet.op != .ExtendU or octet.type != .I64 or octet.a != shape.byte or
           width.op != .ExtendU or width.type != .I64 or width.a != .distance
        {
            return {}
        }

        var block = shape.exit
        var at    = exit.first + 2
        let checked = .count == 3
        if checked
        {
            let branch = f.terminatorOf(block)
            if exit.count != 4 or branch.op != .Branch or
               not guardStops(f, defs, at, width.dst, 64, branch.b, .BadShift) or
               graph.predecessorsOf(branch.b).count != 1
            {
                return {}
            }

            block = branch.b
            at    = f.blocks[block].first
        }

        let tail = f.blocks[block]
        if tail.first + tail.count <= at + 3
        {
            return {}
        }

        let amount = f.code[at]
        let part   = f.code[at + 1]
        let result = f.code[at + 2]
        if amount.op != .And or amount.type != .I64 or amount.a != width.dst or defs.numberOf(f, amount.b, 0) != 63 or
           part.op != .Shl or part.type != .I64 or part.a != octet.dst or part.b != amount.dst or
           result.op != .Or or result.type != .I64 or result.a != shape.total or result.b != part.dst or
           defs.isVariable[octet.dst] or defs.isVariable[width.dst] or
           defs.isVariable[amount.dst] or defs.isVariable[part.dst] or defs.isVariable[result.dst]
        {
            return {}
        }

        var reads: Array!{u32}
        countReads(f, ref reads)
        let guard = checked ? f.code[exit.first + 2].dst : NoValue
        if reads[octet.dst] != 1 or reads[width.dst] != (checked ? 2 : 1) or
           reads[amount.dst] != 1 or reads[part.dst] != 1 or
           (guard != NoValue and (defs.isVariable[guard] or reads[guard] != 1))
        {
            return {}
        }

        let drop = at + 3 - tail.first
        if .stateEscapes(f, graph, entry, shape, block, drop)
        {
            return {}
        }

        let first = f.blocks[entry]
        let address = f.code[first.first + first.count - 4].dst
        let test = f.code[first.first + first.count - 2].dst
        let skips = not defs.isVariable[address] and reads[address] == 1 and
                    not defs.isVariable[test] and reads[test] == 1
        return {block, drop, result.dst, skips}
    }

    mtd stateEscapes(f: *IrFunction, graph: *FlowGraph, entry: u32, shape: ByteWord, final, drop: u32)->bool
    {
        for block in graph.order where not .onPath(block)
        {
            if block == shape.exit and block != final
            {
                continue
            }

            let part = f.blocks[block]
            let from = block == final ? part.first + drop : part.first
            let sign = block == entry ? part.first + part.count - 2 : NoValue
            for i in from until part.first + part.count where i != sign
            {
                var escapes = false
                visitReads(f, ref f.code[i])
                {
                    let value = deref operand
                    escapes = escapes or value == shape.byte or value == shape.total or value == .distance
                }

                if escapes
                {
                    return true
                }
            }
        }

        return false
    }

    mtd splitWordBlock(f: *IrFunction, index, drop: u32)->u32
    {
        let block = f.blocks[index]
        let at    = block.first + drop
        let pos   = f.code[at].position
        let suffix = f.addBlock()
        f.code.insertAt(at, [IrInst{op: .Jump, dst: NoValue, a: suffix, position: pos}])
        for ref other, i in f.blocks where i != index and other.first >= at
        {
            other.first += 1
        }

        f.blocks[index].count = drop + 1
        f.blocks[suffix] = {at + 1, block.count - drop}
        return suffix
    }

    // The fast path reads a full word only inside the original byte object.
    // When all eight bytes continue, the original checked scan still runs.
    mtd wordPath(f: *IrFunction, entry: u32, shape: ByteWord, finish: ByteEnd)
    {
        let target    = finish.result == NoValue ? shape.exit : .splitWordBlock(f, finish.block, finish.drop)
        let gate      = f.addBlock()
        let fetch     = f.addBlock()
        let consume   = f.addBlock()
        let previous  = finish.skipsFirst ? .splitWordBlock(f, entry, f.blocks[entry].count - 4) : f.terminatorOf(entry).a
        let position  = f.terminatorOf(entry).position
        f.terminatorOf(entry).a = gate
        f.beginBlock(gate)
        let limit = f.constant(ref f.code, .I64, shape.capacity - 8, position)
        let fits  = f.compute(ref f.code, IrInst{op: .LeU, type: .I64, a: shape.cursor, b: limit, position: position})
        f.code.add(IrInst{op: .Branch, dst: fits, a: fetch, b: previous, position: position})
        f.blocks[gate].count = cast(u32, f.code.count) - f.blocks[gate].first

        f.beginBlock(fetch)
        let address  = f.compute(ref f.code, IrInst{op: .Add, type: .I64, a: shape.base, b: shape.cursor, position: position})
        let word     = f.compute(ref f.code, IrInst{op: .Load, type: .I64, a: address, position: position})
        let high     = maskWord(f, word, 0x8080_8080_8080_8080, position)
        let bits     = f.constant(ref f.code, .I64, 0x8080_8080_8080_8080, position)
        let stop     = f.compute(ref f.code, IrInst{op: .Xor, type: .I64, a: high, b: bits, position: position})
        let zero     = f.constant(ref f.code, .I64, 0, position)
        let found    = f.compute(ref f.code, IrInst{op: .Ne, type: .I64, a: stop, b: zero, position: position})
        f.code.add(IrInst{op: .Branch, dst: found, a: consume, b: previous, position: position})
        f.blocks[fetch].count = cast(u32, f.code.count) - f.blocks[fetch].first

        f.beginBlock(consume)
        let bit      = f.compute(ref f.code, IrInst{op: .TrailingZeros, type: .I64, a: stop, position: position})
        let end      = maskWord(f, bit, 56, position)
        let three    = f.constant(ref f.code, .I64, 3, position)
        let count    = f.compute(ref f.code, IrInst{op: .ShrU, type: .I64, a: end, b: three, position: position})
        let one      = f.constant(ref f.code, .I64, 1, position)
        let seed     = finish.result == NoValue ? one : f.constant(ref f.code, .I64, 2, position)
        let shift    = finish.result == NoValue ? end : bit
        let boundary = f.compute(ref f.code, IrInst{op: .Shl, type: .I64, a: seed, b: shift, position: position})
        let before   = f.compute(ref f.code, IrInst{op: .Sub, type: .I64, a: boundary, b: one, position: position})
        var payload  = f.compute(ref f.code, IrInst{op: .And, type: .I64, a: word, b: before, position: position})
        // The load is little-endian. Close the gaps between seven-bit groups
        // in pairs, then between pairs and between the two remaining halves.
        let masks    = [0x007F_007F_007F_007F_u64, 0x0000_3FFF_0000_3FFF, 0x0000_0000_0FFF_FFFF]
        let upper    = [0x7F00_7F00_7F00_7F00_u64, 0x3FFF_0000_3FFF_0000, 0x0FFF_FFFF_0000_0000]
        for offset, i in [1_u64, 2, 4]
        {
            let low    = maskWord(f, payload, masks[i], position)
            let high   = maskWord(f, payload, upper[i], position)
            let shift  = f.constant(ref f.code, .I64, offset, position)
            let moved  = f.compute(ref f.code, IrInst{op: .ShrU, type: .I64, a: high, b: shift, position: position})
            payload = f.compute(ref f.code, IrInst{op: .Or, type: .I64, a: low, b: moved, position: position})
        }

        if finish.result == NoValue
        {
            let last     = f.compute(ref f.code, IrInst{op: .ShrU, type: .I64, a: word, b: end, position: position})
            let distance = f.compute(ref f.code, IrInst{op: .Sub, type: .I64, a: end, b: count, position: position})
            f.code.add(IrInst{op: .Truncate, type: .I8, dst: shape.byte, a: last, position: position})
            f.code.add(IrInst{op: .Truncate, type: .I32, dst: .distance, a: distance, position: position})
        }

        let total = finish.result == NoValue ? shape.total : finish.result
        f.code.add(IrInst{op: .Or, type: .I64, dst: total, a: shape.total, b: payload, position: position})
        f.code.add(IrInst{op: .Add, type: .I64, dst: shape.cursor, a: shape.cursor, b: count, position: position})
        f.code.add(IrInst{op: .Jump, dst: NoValue, a: target, position: position})
        f.blocks[consume].count = cast(u32, f.code.count) - f.blocks[consume].first
    }

    func maskWord(f: *IrFunction, value: u32, mask: u64, position: u32)->u32
    {
        let bits = f.constant(ref f.code, .I64, mask, position)
        return f.compute(ref f.code, IrInst{op: .And, type: .I64, a: value, b: bits, position: position})
    }
}
