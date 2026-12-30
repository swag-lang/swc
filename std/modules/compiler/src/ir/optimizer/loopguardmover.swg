#global internal

using Core

// Tests before a loop what the tests in it need to pass at each turn, and then runs a copy of the loop without them.
//
// `for i in n { total += cells[i] }` needs `n <= cells.count`. When it holds, no index is out of range, and the loop can be
// computed with vectors. When it does not, the loop runs as it is written: its first turns do what they did, and the
// program stops at the same place.
//
// Only small, innermost loops without calls are copied. A single remaining test can stay inside the
// copy when at least three other tests move out. The original loop still handles every failed precondition.
struct LoopGuardMover
{
    private
    {
        prover:  GuardProver
        found:   Array!{SafeLoop}
        needs:   Array!{Need}
        removed: Array!{bool}
        code:    Array!{IrInst}
        renamed: Array!{u32}     // Copy of each block of a loop, or itself
    }
}

// Describes a loop to copy.
private struct SafeLoop
{
    loop:      u32
    entry:     u32     // The only block that goes to it
    row:       RowScan
    firstNeed: u32     // Its needs in `needs`, up to those of the next one
}

private const MaxSize   = 96_u32       // Instructions of a loop
private const MaxNeeds  = 6_u64        // Tests before a loop
private const MaxGrowth = 1024_u32     // Instructions added to a function

impl LoopGuardMover
{
    // Copies loops of `function`, and tells whether there were some. `graph` must know the loops.
    //
    // The copies write the same values as the loops did. [[Compiler.WebRenamer]] separates them.
    mtd run(function: *IrFunction, graph: *FlowGraph, places: [..] const KeptPlace = [])->bool
    {
        if graph.loops.count == 0 or
           not GuardProver.hasStop(function) or
           graph.predecessorsOf(0).count != 0
        {
            return false
        }

        reset(ref .removed, function.blocks.count, false)
        .found.clear()
        .needs.clear()
        var isRead: bool
        var growth: u32
        for loop in cast(u32, graph.loops.count)
        {
            let size  = sizeOfLoop(function, graph, loop)
            let entry = entryOf(graph, loop)
            if size == 0 or size > MaxSize or growth + size > MaxGrowth or entry == NoValue
            {
                continue
            }

            if not isRead
            {
                .prover.start(function, graph)
                isRead = true
            }

            var unit = .unitRow(function, graph, places, loop, entry)
            if not unit.bytes and startsByteSum(function, graph.loops[loop].header)
            {
                unit = .byteRows(function, graph, places, loop, entry)
            }

            if unit.bytes
            {
                growth += size
                .found.add(SafeLoop{loop, entry, unit, cast(u32, .needs.count)})
            }
            else if .canBeSafe(function, graph, loop)
            {
                growth += size
                .found.add(SafeLoop{loop, entry, .scanOf(function, graph, places, loop, entry), cast(u32, .needs.count)})
                .needs.add(.prover.needs.toSlice())
            }
        }

        for ref it, i in .found
        {
            let last = i + 1 < .found.count ? .found[i + 1].firstNeed : cast(u32, .needs.count)
            .copyLoop(function, graph, it, .needs.toSlice()[it.firstNeed until last])
        }

        return .found.count != 0
    }
}

// Returns the number of instructions of an innermost loop with a test, or zero for a loop that is not copied.
private func sizeOfLoop(function: *IrFunction, graph: *FlowGraph, loop: u32)->u32
{
    for ref it in graph.loops where it.parent == loop
    {
        return 0
    }

    var size:    u32
    var hasStop: bool
    for block in graph.order where graph.loopOf[block] == loop
    {
        let place = function.blocks[block]
        size += place.count
        if size > MaxSize
        {
            return 0
        }

        for at in place.first until place.first + place.count where traitsOf(function.code[at].op) & .ReadsList
        {
            return 0
        }

        let last = function.terminatorOf(block)
        hasStop = hasStop or last.op == .Branch and isStop(function, last.a) != isStop(function, last.b)
    }

    return hasStop ? size : 0
}

// Returns the only block outside of `loop` that goes to it, or [[Compiler.NoValue]].
private func entryOf(graph: *FlowGraph, loop: u32)->u32
{
    var entry = NoValue
    for source in graph.predecessorsOf(graph.loops[loop].header) where graph.loopOf[source] != loop
    {
        if entry != NoValue
        {
            return NoValue
        }

        entry = source
    }

    return entry
}

private impl LoopGuardMover
{
    // Records the tests that can go once the listed conditions hold before the loop.
    mtd canBeSafe(function: *IrFunction, graph: *FlowGraph, loop: u32)->bool
    {
        .prover.needs.clear()
        var moved, kept: u32
        for block in graph.order where graph.loopOf[block] == loop
        {
            let last = function.terminatorOf(block)
            if last.op != .Branch or isStop(function, last.a) == isStop(function, last.b)
            {
                continue
            }

            if .prover.passesInLoop(function, block, loop)
            {
                .removed[block] = true
                moved += 1
            }
            else
            {
                kept += 1
            }

            if .prover.needs.count > MaxNeeds or kept > 1
            {
                return false
            }
        }

        return kept == 0 or moved >= 3 and not .prover.needs.isEmpty()
    }

    // Adds the copy of a loop, and the block that chooses between both.
    mtd copyLoop(function: *IrFunction, graph: *FlowGraph, it: SafeLoop, needs: [..] const Need)
    {
        let header = graph.loops[it.loop].header
        let enter  = function.addBlock()
        if it.row.bytes
        {
            // First vector, remaining vectors, then the test of the extrema.
            for _ in 3
            {
                discard function.addBlock()
            }
        }

        reset(ref .renamed, function.blocks.count, NoValue)
        var next = cast(u32, function.blocks.count)
        for block in graph.order where graph.loopOf[block] == it.loop
        {
            .renamed[block] = next
            next += 1
        }

        // The tests take the place of the jump that enters the loop.
        let source   = function.terminatorOf(it.entry)
        let position = source.position
        if source.a == header
        {
            source.a = enter
        }

        if source.op == .Branch and source.b == header
        {
            source.b = enter
        }

        .code.clear()
        if it.row.bytes
        {
            .writeRowScan(function, it.row, needs, enter, enter + 1, .renamed[header], header, position)
        }
        else
        {
            let holds = .writeNeeds(function, needs, position)
            .code.add(IrInst{op: .Branch, dst: holds, a: .renamed[header], b: header, position: position})
            .endBlock(function, enter)
        }

        for block in graph.order where graph.loopOf[block] == it.loop
        {
            let place = function.blocks[block]
            .code.clear()
            for at in place.first until place.first + place.count
            {
                .code.add(function.code[at])
            }

            let last = .code.backPtr()
            if .removed[block]
            {
                let kept = isStop(function, last.a) ? last.b : last.a
                deref last = {op: .Jump, dst: NoValue, a: kept, b: NoValue, position: last.position}
            }

            last.a = .copyOf(last.a)
            if last.op == .Branch
            {
                last.b = .copyOf(last.b)
            }

            .endBlock(function, function.addBlock())
        }
    }

    #[Swag.Inline]
    mtd copyOf(block: u32)->u32 => .renamed[block] == NoValue ? block : .renamed[block]

    // Gives the instructions of `code` to a block at the end of the function.
    mtd endBlock(function: *IrFunction, block: u32)
    {
        function.blocks[block] = IrBlock{cast(u32, function.code.count), cast(u32, .code.count)}
        function.code.add(.code.toSlice())
    }
}

// Needs.
private impl LoopGuardMover
{
    // Writes a value that is true when all of `needs` hold.
    mtd writeNeeds(function: *IrFunction, needs: [..] const Need, position: u32)->u32
    {
        var all = NoValue
        for ref need in needs
        {
            let holds = need.op == .Const ? .writeOrder(function, need.question, position) : .writeComparison(function, need, position)
            all = all == NoValue ? holds : .emit(function, .And, .I8, all, holds, position)
        }

        return all == NoValue ? .constant(function, .I8, 1, position) : all
    }

    mtd emit(function: *IrFunction, op: IrOp, type: IrType, a, b: u32, position: u32)->u32
    {
        let result = function.addValue(traitsOf(op) & .Compares ? .I8 : type)
        .code.add(IrInst{op: op, type: type, dst: result, a: a, b: b, position: position})
        return result
    }

    mtd constant(function: *IrFunction, type: IrType, bits: u64, position: u32)->u32
    {
        let result = function.addValue(type)
        .code.add(IrInst{op: .Const, type: type, dst: result, a: NoValue, b: NoValue, position: position, imm: bits & maskOf(type)})
        return result
    }

    // Returns the value that holds a name before the loop. A constant can be written in the loop itself.
    mtd read(function: *IrFunction, name: u32, position: u32)->u32
    {
        let bits = .prover.constantOf(name)
        return bits.isKnown ? .constant(function, .prover.typeOf(name), bits.bits, position) : .prover.valueOf(name)
    }

    mtd writeComparison(function: *IrFunction, need: *const Need, position: u32)->u32
    {
        let type  = .prover.typeOf(need.question.value)
        let first = .read(function, need.question.value, position)
        let holds = .emit(function, need.op, type, first, .read(function, need.question.base, position), position)
        return need.holds ? holds : .emit(function, .Eq, .I8, holds, .constant(function, .I8, 0, position), position)
    }

    // Writes `value <= base + offset`, or `value >= base + offset`, on the numbers themselves: nothing wraps.
    //
    // The result can be false when the question is true, for operands with different signs.
    mtd writeOrder(function: *IrFunction, question: *const Question, position: u32)->u32
    {
        let type  = .prover.typeOf(question.value)
        var value = .read(function, question.value, position)
        if question.base == NoValue
        {
            return .atMost(function, type, question.isSigned, question.isLeast, value, .constant(function, type, question.offset.low, position), position)
        }

        // Numbers of 32 bits or less are signed ones of 64 bits.
        let other      = .prover.typeOf(question.base)
        var base       = .read(function, question.base, position)
        let isWide     = type == .I64
        let isBaseWide = other == .I64
        var isSigned   = isWide and question.isSigned or isBaseWide and question.isBaseSigned or not isWide and not isBaseWide
        var guard      = NoValue
        if isSigned and (isWide and not question.isSigned or isBaseWide and not question.isBaseSigned)
        {
            // One is signed and the other is not: they are compared when the signed one is not negative.
            isSigned = false
            guard    = isWide and question.isSigned ? value : base
        }
        else if not isSigned and (not isWide and question.isSigned or not isBaseWide and question.isBaseSigned)
        {
            guard = NoValue - 1
        }

        if not isWide
        {
            value = .emit(function, question.isSigned ? .ExtendS : .ExtendU, .I64, value, NoValue, position)
            guard = guard == NoValue - 1 and question.isSigned ? value : guard
        }

        if not isBaseWide
        {
            base  = .emit(function, question.isBaseSigned ? .ExtendS : .ExtendU, .I64, base, NoValue, position)
            guard = guard == NoValue - 1 ? base : guard
        }

        var result = .writeWideOrder(function, value, base, question, isSigned, not isWide and not isBaseWide, position)
        if guard != NoValue
        {
            let zero = .constant(function, .I64, 0, position)
            result = .emit(function, .And, .I8, result, .emit(function, .LeS, .I64, zero, guard, position), position)
        }

        return result
    }

    // Does it for numbers of 64 bits. The sum of the base and the offset cannot wrap when `isShort` is set.
    mtd writeWideOrder(function: *IrFunction, value, base: u32, question: *const Question, isSigned, isShort: bool, position: u32)->u32
    {
        let isLeast = question.isLeast
        if question.offset.isZero()
        {
            return .atMost(function, .I64, isSigned, isLeast, value, base, position)
        }

        let isDown = question.offset.isNegative()
        let sum    = .emit(function, .Add, .I64, base, .constant(function, .I64, question.offset.low, position), position)
        let holds  = .atMost(function, .I64, isSigned, isLeast, value, sum, position)
        if isShort
        {
            return holds
        }

        // A sum that wraps is on the other side of the base. Its number is then out of reach of the value, or past all of them.
        let less = isDown ? sum : base
        let more = isDown ? base : sum
        return isDown == isLeast
               ? .emit(function, .Or, .I8, holds, .emit(function, isSigned ? .LtS : .LtU, .I64, more, less, position), position)
               : .emit(function, .And, .I8, holds, .emit(function, isSigned ? .LeS : .LeU, .I64, less, more, position), position)
    }

    // Writes `value <= limit`, or `value >= limit`.
    mtd atMost(function: *IrFunction, type: IrType, isSigned, isLeast: bool, value, limit, position: u32)->u32
    {
        return .emit(function, isSigned ? .LeS : .LeU, type, isLeast ? limit : value, isLeast ? value : limit, position)
    }
}

private struct RowScan
{
    inputs:          [4] u32
    lines:           u32
    source, dest, base, bias: u32
    bytes, size:     u64
    distance, index: u32      // For a decreasing loop, bias is the address of the addend
    isSeparate:      bool     // All byte rows fit in their allocations and the output is in another one
    descending:      bool
    unit:            bool     // For unsigned increments, bias holds the previous input at entry
}

private impl LoopGuardMover
{
    // Match a row update guarded by signed overflow. The source and destination may coincide.
    mtd scanOf(function: *IrFunction, graph: *FlowGraph, places: [..] const KeptPlace, loop, entry: u32)->RowScan
    {
        let header = graph.loops[loop].header
        let start  = function.blocks[entry]
        let top    = function.blocks[header]
        if top.count == 2 and places.count
        {
            return .descendingRow(function, graph, places, loop, entry)
        }

        if places.count == 0 or
           graph.predecessorsOf(header).count != 2 or
           top.count != 9 or
           start.count < 2 or
           function.terminatorOf(entry).op != .Jump or
           not .removed[header]
        {
            return {}
        }

        let code   = function.code.storage()
        let h      = top.first
        let branch = code[h + 8]
        if branch.op != .Branch or
           not isStop(function, branch.a) or
           graph.loopOf[branch.b] != loop or
           function.blocks[branch.b].count != 4 or
           graph.predecessorsOf(branch.b).count != 1
        {
            return {}
        }

        let c      = function.blocks[branch.b].first
        let update = code[c + 3]
        if update.op != .Branch or
           graph.loopOf[update.a] != loop or
           graph.loopOf[update.b] != loop or
           function.blocks[update.a].count != 2 or
           function.blocks[update.b].count != 4 or
           graph.predecessorsOf(update.a).count != 1 or
           graph.predecessorsOf(update.b).count != 2
        {
            return {}
        }

        let store = code[function.blocks[update.a].first]
        let next  = function.terminatorOf(update.a)
        let l     = function.blocks[update.b].first
        let init  = code[start.first + start.count - 2]
        let defs  = graph.describeValues(function)
        let index = init.dst
        if init.op != .Copy or
           init.type != .I64 or
           defs.writes[index] != 2 or
           not isNumber(function, defs, init.a, 0) or
           code[l].op != .Add or
           code[l].type != .I64 or
           code[l].a != index or
           not isNumber(function, defs, code[l].b, 1) or
           code[l + 1].op != .Copy or
           code[l + 1].dst != index or
           code[l + 1].a != code[l].dst or
           code[l + 2].op != .LtS or
           code[l + 2].a != code[l].dst or
           not defs.isConstant[code[l + 2].b] or
           defs.isVariable[code[l + 2].b] or
           code[l + 3].op != .Branch or
           code[l + 3].dst != code[l + 2].dst or
           code[l + 3].a != header or
           graph.isInLoop(code[l + 3].b, loop)
        {
            return {}
        }

        // The loop index is the only value that can be reassigned. In particular neither
        // sign test may observe a different definition of the sum or its operands.
        for b in [header, branch.b, update.b]
        {
            let block = function.blocks[b]
            for i in block.first until block.first + block.count - 1
            {
                let inst = ref function.code[i]
                if not writesValue(inst) or (i != l + 1 and (inst.dst == NoValue or defs.isVariable[inst.dst]))
                {
                    return {}
                }
            }
        }

        let count = code[defs.at[code[l + 2].b]].imm
        if count < 64 or count > Swag.U32.Max
        {
            return {}
        }

        // The trap tests the common sign bit of (bias ^ sum) and (input ^ sum).
        let offset = code[h].dst
        let sum    = code[h + 3]
        let load   = code[h + 2]
        let bias   = sum.a
        if code[h].op != .Shl or
           code[h].type != .I64 or
           code[h].a != index or
           not isNumber(function, defs, code[h].b, 2) or
           code[h + 1].op != .Add or
           code[h + 1].b != offset or
           load.op != .Load or
           load.type != .I32 or
           load.imm or
           load.a != code[h + 1].dst or
           not checkedSum(function, defs, h + 3, bias, load.dst)
        {
            return {}
        }

        // The only write updates the same index of the destination.
        if code[c].op != .Add or
           code[c].type != .I64 or
           code[c].b != offset or
           code[c + 1].op != .Load or
           code[c + 1].a != code[c].dst or
           code[c + 1].imm or
           code[c + 2].op != .LtS or
           code[c + 2].a != sum.dst or
           code[c + 2].b != code[c + 1].dst or
           update.dst != code[c + 2].dst or
           store.op != .Store or
           store.type != .I32 or
           store.imm or
           store.a != code[c].dst or
           store.b != sum.dst or
           next.op != .Jump or
           next.a != update.b
        {
            return {}
        }

        let source = code[h + 1].a
        let dest   = code[c].a
        for v in [source, dest, bias]
        {
            if defs.isVariable[v] or defs.at[v] == NoValue or not graph.dominates(defs.block[v], entry)
            {
                return {}
            }
        }

        let row = code[defs.at[source]]
        if row.op != .Add or row.type != .I64 or defs.isVariable[row.a] or defs.at[row.a] == NoValue
        {
            return {}
        }

        let root = code[defs.at[row.a]]
        if root.op != .GlobalAddress or root.a == WholeData or root.detail != 0
        {
            return {}
        }

        let obj = KeptCode.findPlace(places, root.imm)
        if obj == NoValue or places[obj].offset != root.imm or places[obj].size < count * 4
        {
            return {}
        }

        return RowScan{source: source, dest: dest, base: row.a, bias: bias, bytes: count * 4, size: places[obj].size}
    }

    // A decreasing index reads a lower element of the same array. The earlier
    // proof covers all checks except the sum of that element and a fixed load.
    mtd descendingRow(f: *IrFunction, graph: *FlowGraph, places: [..] const KeptPlace, loop, entry: u32)->RowScan
    {
        let header = graph.loops[loop].header
        let top    = f.terminatorOf(header)
        if top.op != .Branch or
           graph.isInLoop(top.b, loop) or
           graph.predecessorsOf(header).count != 2 or
           f.terminatorOf(entry).op != .Jump
        {
            return {}
        }

        let code     = f.code.storage()
        let defs     = graph.describeValues(f)
        let test     = code[f.blocks[header].first]
        let index    = test.b
        let distance = test.a
        if test.op != .LeS or
           test.type != .I32 or
           top.dst != test.dst or
           defs.isVariable[test.dst] or
           defs.writes[index] != 2
        {
            return {}
        }

        // Follow the successful edges through subtraction, source bounds,
        // checked sum, destination bounds, conditional update and decrement.
        var block = top.a
        var starts:      [8] u32
        var guard, join: u32
        for n, i in [6_u32, 3, 10, 3, 5, 2, 3, 2]
        {
            let part = f.blocks[block]
            let term = f.terminatorOf(block)
            if graph.loopOf[block] != loop or
               part.count != n or
               graph.predecessorsOf(block).count != (i == 6 ? 2 : 1)
            {
                return {}
            }

            starts[i] = part.first
            if i != 5
            {
                for j in part.first until part.first + n - 1
                {
                    let inst = ref f.code[j]
                    if not writesValue(inst) or
                       inst.dst == NoValue or
                       (i != 7 and defs.isVariable[inst.dst])
                    {
                        return {}
                    }
                }
            }

            if i == 4
            {
                if term.op != .Branch
                {
                    return {}
                }

                join  = term.b
                block = term.a
            }
            else if i == 5 or i == 7
            {
                if term.op != .Jump or term.a != (i == 5 ? join : header)
                {
                    return {}
                }

                block = term.a
            }
            else
            {
                if term.op != .Branch or not isStop(f, term.a) or .removed[block] != (i != 2)
                {
                    return {}
                }

                if i == 2
                {
                    guard = block
                }

                block = term.b
            }
        }

        let sub    = code[starts[0]]
        let ext    = code[starts[1]]
        let h      = starts[2]
        let source = code[h + 2]
        let bias   = code[h + 3]
        let base   = code[h + 1].a
        if sub.op != .Sub or
           sub.type != .I32 or
           sub.a != index or
           sub.b != distance or
           ext.op != .ExtendU or
           ext.type != .I64 or
           ext.a != sub.dst or
           code[h].op != .Shl or
           code[h].type != .I64 or
           code[h].a != ext.dst or
           not isNumber(f, defs, code[h].b, 2) or
           code[h + 1].op != .Add or
           code[h + 1].type != .I64 or
           code[h + 1].b != code[h].dst or
           source.op != .Load or
           source.type != .I32 or
           source.imm or
           source.a != code[h + 1].dst or
           bias.op != .Load or
           bias.type != .I32 or
           bias.imm or
           not checkedSum(f, defs, h + 4, source.dst, bias.dst)
        {
            return {}
        }

        let dest  = code[starts[3]]
        let c     = starts[4]
        let store = code[starts[5]]
        let step  = code[starts[6]]
        let copy  = code[starts[7]]
        if dest.op != .ExtendS or
           dest.type != .I64 or
           dest.a != index or
           code[c].op != .Shl or
           code[c].type != .I64 or
           code[c].a != dest.dst or
           not isNumber(f, defs, code[c].b, 2) or
           code[c + 1].op != .Add or
           code[c + 1].type != .I64 or
           code[c + 1].a != base or
           code[c + 1].b != code[c].dst or
           store.op != .Store or
           store.type != .I32 or
           store.imm or
           store.a != code[c + 1].dst or
           step.op != .Add or
           step.type != .I32 or
           step.a != index or
           not isNumber(f, defs, step.b, Swag.U32.Max) or
           copy.op != .Copy or
           copy.dst != index or
           copy.a != step.dst
        {
            return {}
        }

        for v in [base, bias.a, distance]
        {
            if defs.isVariable[v] or defs.at[v] == NoValue or not graph.dominates(defs.block[v], entry)
            {
                return {}
            }
        }

        let root = code[defs.at[base]]
        if root.op != .GlobalAddress or root.a == WholeData or root.detail != 0
        {
            return {}
        }

        let obj = KeptCode.findPlace(places, root.imm)
        if obj == NoValue or places[obj].offset != root.imm
        {
            return {}
        }

        // Ignore trailing bytes that cannot hold a complete element.
        let bytes = places[obj].size / 4 * 4
        if bytes < 256 or bytes / 4 > 2147483647_u64
        {
            return {}
        }

        .removed[guard] = true
        return RowScan{source: base, distance: distance, index: index, bias: bias.a, bytes: bytes, descending: true}
    }

    func checkedSum(f: *IrFunction, defs: *const Definitions, at, left, right: u32)->bool
    {
        let code = f.code.storage()
        let sum  = code[at]
        return sum.op == .Add and
               sum.type == .I32 and
               sum.a == left and
               sum.b == right and
               code[at + 1].op == .Xor and
               code[at + 1].type == .I32 and
               code[at + 1].a == left and
               code[at + 1].b == sum.dst and
               code[at + 2].op == .Xor and
               code[at + 2].type == .I32 and
               code[at + 2].a == right and
               code[at + 2].b == sum.dst and
               code[at + 3].op == .And and
               code[at + 3].type == .I32 and
               code[at + 3].a == code[at + 1].dst and
               code[at + 3].b == code[at + 2].dst and
               code[at + 4].op == .LtS and
               code[at + 4].type == .I32 and
               code[at + 4].a == code[at + 3].dst and
               isNumber(f, defs, code[at + 4].b, 0) and
               code[at + 5].dst == code[at + 4].dst
    }

    // Two checked increments can use one upper bound. One adds a bit to
    // the previous input and one increments a minimum bounded by the current
    // input. Each turn can only overwrite the word it just read.
    mtd unitRow(f: *IrFunction, graph: *FlowGraph, places: [..] const KeptPlace, loop, entry: u32)->RowScan
    {
        let header = graph.loops[loop].header
        let first  = f.terminatorOf(header)
        if not places.count or
           first.op != .Branch or
           not isStop(f, first.a) or
           graph.loopOf[first.b] != loop or
           graph.predecessorsOf(header).count != 2 or
           graph.predecessorsOf(first.b).count != 1 or
           f.terminatorOf(entry).op != .Jump
        {
            return {}
        }

        let second = f.terminatorOf(first.b)
        if second.op != .Branch or
           not isStop(f, second.a) or
           graph.loopOf[second.b] != loop or
           graph.predecessorsOf(second.b).count != 1
        {
            return {}
        }

        let last = f.terminatorOf(second.b)
        if last.op != .Branch or last.a != header or graph.isInLoop(last.b, loop)
        {
            return {}
        }

        let defs  = graph.describeValues(f)
        let code  = f.code.storage()
        let latch = f.blocks[second.b]
        if latch.count < 6
        {
            return {}
        }

        let k     = latch.first + latch.count - 6
        let store = code[k]
        let carry = code[k + 1]
        let step  = code[k + 2]
        let index = code[k + 3]
        let test  = code[k + 4]
        if store.op != .Store or
           store.type != .I32 or
           store.imm or
           carry.op != .Copy or
           carry.type != .I32 or
           defs.writes[carry.dst] != 2 or
           step.op != .Add or
           step.type != .I64 or
           not isNumber(f, defs, step.b, 1) or
           index.op != .Copy or
           index.dst != step.a or
           index.a != step.dst or
           defs.writes[index.dst] != 2 or
           test.op != .LtU or
           test.a != step.dst or
           test.dst != last.dst or
           not defs.isConstant[test.b] or
           defs.isVariable[test.b]
        {
            return {}
        }

        var initialized, seeded: bool
        let before = f.blocks[entry]
        for at in before.first until before.first + before.count
        {
            let inst = code[at]
            if inst.op == .Copy and inst.dst == index.dst
            {
                initialized = isNumber(f, defs, inst.a, 1)
            }

            if inst.op == .Copy and inst.dst == carry.dst
            {
                seeded = true
            }
        }

        if not initialized or not seeded
        {
            return {}
        }

        for b in [header, first.b, second.b]
        {
            let part = f.blocks[b]
            for at in part.first until part.first + part.count - 1
            {
                if at == k or at == k + 1 or at == k + 3
                {
                    continue
                }

                let op = ref f.code[at]
                if not writesValue(op) or
                   op.dst == NoValue or
                   defs.isVariable[op.dst] or
                   traitsOf(op.op) & .Effect
                {
                    return {}
                }
            }
        }

        if defs.at[carry.a] == NoValue or defs.block[carry.a] != header
        {
            return {}
        }

        let load = code[defs.at[carry.a]]
        if load.op != .Load or
           load.imm or
           load.a != store.a or
           defs.at[load.a] == NoValue or
           defs.block[load.a] != header
        {
            return {}
        }

        let address = code[defs.at[load.a]]
        if address.op != .Add or
           defs.isVariable[address.a] or
           defs.at[address.a] == NoValue or
           not graph.dominates(defs.block[address.a], entry) or
           defs.at[address.b] == NoValue or
           defs.block[address.b] != header
        {
            return {}
        }

        let offset = code[defs.at[address.b]]
        if offset.op != .Shl or offset.a != index.dst or not isNumber(f, defs, offset.b, 2)
        {
            return {}
        }

        let root = code[defs.at[address.a]]
        if root.op != .GlobalAddress or root.a == WholeData or root.detail != 0
        {
            return {}
        }

        let obj   = KeptCode.findPlace(places, root.imm)
        let count = code[defs.at[test.b]].imm
        if count < 64 or
           count > Swag.U32.Max or
           obj == NoValue or
           places[obj].offset != root.imm or
           places[obj].size < count * 4
        {
            return {}
        }

        for b in [header, first.b]
        {
            let part = f.blocks[b]
            if part.count < 3
            {
                return {}
            }

            let at   = part.first + part.count - 3
            let sum  = code[at]
            let risk = code[at + 1]
            if sum.op != .Add or
               sum.type != .I32 or
               risk.op != .LtU or
               risk.a != sum.dst or
               risk.b != sum.a or
               code[at + 2].dst != risk.dst
            {
                return {}
            }

            if b == header
            {
                if sum.a != carry.dst or defs.at[sum.b] == NoValue or defs.block[sum.b] != b
                {
                    return {}
                }

                let bit = code[defs.at[sum.b]]
                if bit.op != .ExtendU or
                   defs.at[bit.a] == NoValue or
                   defs.block[bit.a] != b or
                   not (traitsOf(code[defs.at[bit.a]].op) & .Compares)
                {
                    return {}
                }
            }
            else
            {
                if not isNumber(f, defs, sum.b, 1) or
                   defs.at[sum.a] == NoValue or
                   defs.block[sum.a] != b
                {
                    return {}
                }

                let choice = code[defs.at[sum.a]]
                if choice.op != .Select or
                   choice.a != load.dst or
                   defs.at[choice.imm] == NoValue or
                   defs.block[choice.imm] != b or
                   defs.isVariable[choice.b]
                {
                    return {}
                }

                let less = code[defs.at[choice.imm]]
                if less.op != .LtU or less.a != choice.a or less.b != choice.b
                {
                    return {}
                }
            }
        }

        .removed[header]  = true
        .removed[first.b] = true
        return RowScan{source: root.dst, bias: carry.dst, bytes: count * 4, unit: true}
    }

    func isNumber(function: *IrFunction, defs: *const Definitions, value: u32, bits: u64)->bool
    {
        return defs.isConstant[value] and
               not defs.isVariable[value] and
               function.code[defs.at[value]].imm == bits
    }

    // Version a sliding sum of unsigned bytes. For at most eight terms,
    // a row of five-bit samples cannot overflow even at an intermediate add.
    mtd byteRows(f: *IrFunction, graph: *FlowGraph, places: [..] const KeptPlace, loop, entry: u32)->RowScan
    {
        let header = graph.loops[loop].header
        let preds  = graph.predecessorsOf(header)
        if not places.count or preds.count != 2 or f.terminatorOf(entry).op != .Jump
        {
            return {}
        }

        let latch = preds[0] == entry ? preds[1] : preds[0]
        let last  = f.terminatorOf(latch)
        let tail  = f.blocks[latch]
        if last.op != .Branch or last.a != header or graph.isInLoop(last.b, loop) or tail.count < 4
        {
            return {}
        }

        let defs  = graph.describeValues(f)
        let code  = f.code.storage()
        let k     = tail.first + tail.count - 4
        let store = code[k]
        let index = code[k + 1]
        let test  = code[k + 2]
        if store.op != .Store or
           store.type != .I8 or
           store.imm or
           index.op != .Copy or
           index.type != .I64 or
           defs.writes[index.dst] != 2 or
           test.op != .LtS or
           test.type != .I64 or
           test.a != index.a or
           test.dst != last.dst or
           not defs.isConstant[test.b] or
           defs.isVariable[test.b] or
           defs.isVariable[index.a] or
           defs.at[index.a] == NoValue or
           defs.isVariable[store.a] or
           defs.at[store.a] == NoValue
        {
            return {}
        }

        if graph.loopOf[defs.block[index.a]] != loop or graph.loopOf[defs.block[store.a]] != loop
        {
            return {}
        }

        let step = code[defs.at[index.a]]
        let dest = code[defs.at[store.a]]
        let end  = code[defs.at[test.b]].imm
        if step.op != .Add or
           step.a != index.dst or
           not isNumber(f, defs, step.b, 1) or
           dest.op != .Add or
           dest.b != index.dst or
           defs.isVariable[dest.a] or
           defs.at[dest.a] == NoValue or
           not graph.dominates(defs.block[dest.a], entry) or
           end < 65 or
           end > Swag.U32.Max
        {
            return {}
        }

        let start = f.blocks[entry]
        var seeded: bool
        for at in start.first until start.first + start.count where code[at].op == .Copy and code[at].dst == index.dst
        {
            seeded = isNumber(f, defs, code[at].a, 1)
        }

        if not seeded
        {
            return {}
        }

        // Only the final store can change a sample.
        for b in graph.order where graph.loopOf[b] == loop
        {
            let block = f.blocks[b]
            let term  = f.terminatorOf(b)
            if term.op != .Branch and term.op != .Jump
            {
                return {}
            }

            for at in block.first until block.first + block.count - 1 where at != k and traitsOf(code[at].op) & .Effect
            {
                return {}
            }
        }

        var row   = RowScan{dest: dest.a, bytes: end + 1}
        var block = header
        var sum   = NoValue
        var guards: [7] u32
        var count:  u32
        while count < guards.count
        {
            let branch = f.terminatorOf(block)
            if branch.op != .Branch or not isStop(f, branch.a) or graph.loopOf[branch.b] != loop
            {
                break
            }

            let part = f.blocks[block]
            if part.count < 3 or (count and graph.predecessorsOf(block).count != 1)
            {
                return {}
            }

            let at    = part.first + part.count - 3
            let add   = code[at]
            let check = code[at + 1]
            if add.op != .Add or
               add.type != .I8 or
               defs.isVariable[add.dst] or
               check.op != .LtU or
               check.type != .I8 or
               check.a != add.dst or
               check.b != add.a or
               check.dst != branch.dst or
               (count and add.a != sum)
            {
                return {}
            }

            if not count and not addSample(f, graph, places, defs, ref row, loop, entry, index.dst, add.a)
            {
                return {}
            }

            if not addSample(f, graph, places, defs, ref row, loop, entry, index.dst, add.b)
            {
                return {}
            }

            guards[count] = block
            count         += 1
            sum           = add.dst
            block         = branch.b
        }

        if count < 3
        {
            return {}
        }

        for i in count
        {
            .removed[guards[i]] = true
        }

        row.isSeparate = .separateLines(f, places, defs, ref row, entry)
        return row
    }

    // Prove the same conditions as checkLines from the two global arrays.
    // The scan still checks the samples before using unchecked byte additions.
    mtd separateLines(f: *IrFunction, places: [..] const KeptPlace, defs: *const Definitions, row: *const RowScan, entry: u32)->bool
    {
        let line = f.code[defs.at[row.dest]]
        if line.op != .Add or
           line.type != .I64 or
           defs.isVariable[line.a] or
           defs.at[line.a] == NoValue
        {
            return false
        }

        let root = f.code[defs.at[line.a]]
        if root.op != .GlobalAddress or root.a == WholeData or root.detail != 0
        {
            return false
        }

        let obj = KeptCode.findPlace(places, root.imm)
        if obj == NoValue or
           places[obj].offset != root.imm or
           places[obj].size < row.bytes or
           not .prover.offsetFits(defs.at[row.dest], entry, places[obj].size - row.bytes)
        {
            return false
        }

        let source = f.code[defs.at[row.base]].imm
        if root.imm >= source ? root.imm - source < row.size : source - root.imm < places[obj].size
        {
            return false
        }

        for i in row.lines
        {
            if not .prover.offsetFits(defs.at[row.inputs[i]], entry, row.size - row.bytes)
            {
                return false
            }
        }

        return true
    }

    // Admit only row[x - 1], row[x] and row[x + 1] from a single known allocation.
    func addSample(f: *IrFunction, graph: *FlowGraph, places: [..] const KeptPlace, defs: *const Definitions, row: *RowScan, loop, entry, index, value: u32)->bool
    {
        let code = f.code.storage()
        if defs.isVariable[value] or
           defs.at[value] == NoValue or
           graph.loopOf[defs.block[value]] != loop
        {
            return false
        }

        let load = code[defs.at[value]]
        if load.op != .Load or
           load.type != .I8 or
           load.imm or
           defs.isVariable[load.a] or
           defs.at[load.a] == NoValue or
           graph.loopOf[defs.block[load.a]] != loop
        {
            return false
        }

        let address = code[defs.at[load.a]]
        if address.op != .Add or
           address.type != .I64 or
           defs.isVariable[address.a] or
           defs.at[address.a] == NoValue or
           not graph.dominates(defs.block[address.a], entry)
        {
            return false
        }

        if address.b != index
        {
            if defs.isVariable[address.b] or
               defs.at[address.b] == NoValue or
               graph.loopOf[defs.block[address.b]] != loop
            {
                return false
            }

            let offset = code[defs.at[address.b]]
            if offset.op != .Add or
               offset.a != index or
               not (isNumber(f, defs, offset.b, 1) or isNumber(f, defs, offset.b, Swag.U64.Max))
            {
                return false
            }
        }

        for i in row.lines where row.inputs[i] == address.a
        {
            return true
        }

        let line = code[defs.at[address.a]]
        if row.lines == row.inputs.count or
           line.op != .Add or
           defs.isVariable[line.a] or
           defs.at[line.a] == NoValue or
           (row.lines and line.a != row.base)
        {
            return false
        }

        let root = code[defs.at[line.a]]
        if root.op != .GlobalAddress or root.a == WholeData or root.detail != 0
        {
            return false
        }

        let obj = KeptCode.findPlace(places, root.imm)
        if obj == NoValue or places[obj].offset != root.imm or places[obj].size < row.bytes
        {
            return false
        }

        row.base  = line.a
        row.size  = places[obj].size
        row.inputs[row.lines] = address.a
        row.lines += 1
        return true
    }

    mtd readLines(f: *IrFunction, row: RowScan, index, pos: u32)->u32
    {
        var all = NoValue
        for i in row.lines
        {
            let at   = index == NoValue ? row.inputs[i] : .emit(f, .Add, .I64, row.inputs[i], index, pos)
            let data = .emit(f, .Load, .V256, at, NoValue, pos)
            all = all == NoValue ? data : .lanes(f, .Or, all, data, pos)
        }

        return all
    }

    // A row must fit wholly in the allocation. Adding its width to the unsigned
    // distance puts all overlapping destinations below twice that width.
    mtd checkLines(f: *IrFunction, row: RowScan, pos: u32)->u32
    {
        let limit = .constant(f, .I64, row.size - row.bytes, pos)
        let width = .constant(f, .I64, row.bytes, pos)
        var safe  = NoValue
        for i in row.lines
        {
            let offset = .emit(f, .Sub, .I64, row.inputs[i], row.base, pos)
            let fits   = .emit(f, .LeU, .I64, offset, limit, pos)
            let gap    = .emit(f, .Sub, .I64, row.dest, row.inputs[i], pos)
            let apart  = .emit(f, .LeU, .I64, .constant(f, .I64, row.bytes * 2, pos), .emit(f, .Add, .I64, gap, width, pos), pos)
            let both   = .emit(f, .And, .I8, fits, apart, pos)
            safe = safe == NoValue ? both : .emit(f, .And, .I8, safe, both, pos)
        }

        return safe
    }

    mtd lanes(function: *IrFunction, op: IrVector, a, b, pos: u32)->u32
    {
        let detail = packedDetail(op, .I32, true)
        let result = function.addValue(packedResult(detail))
        .code.add(IrInst{op: .Packed, type: packedResult(detail), dst: result, a: a, b: b, imm: a, detail: detail, position: pos})
        return result
    }

    // Before reading ahead, check the whole source range and exclude stores that could
    // change a later input. A zero gap is safe, as is a destination before the source.
    mtd writeRowScan(f: *IrFunction, row: RowScan, needs: [..] const Need, enter, scan, yes, no, pos: u32)
    {
        var safe: u32
        if row.lines
        {
            safe = row.isSeparate ? .constant(f, .I8, 1, pos) : .checkLines(f, row, pos)
        }
        else if row.unit
        {
            safe = .emit(f, .LtU, .I32, row.bias, .constant(f, .I32, Swag.U32.Max, pos), pos)
        }
        else if row.descending
        {
            // Scan only when at least half the array will be used. Starting
            // at its last element with a positive distance also ensures the
            // first load executes and no store can change a later input.
            let positive = .emit(f, .LtS, .I32, .constant(f, .I32, 0, pos), row.distance, pos)
            let active   = .emit(f, .LeU, .I32, row.distance, .constant(f, .I32, row.bytes / 8, pos), pos)
            let inside   = .emit(f, .Eq, .I32, row.index, .constant(f, .I32, row.bytes / 4 - 1, pos), pos)

            // The four bytes of the fixed addend must not overlap any element.
            let gap   = .emit(f, .Sub, .I64, row.bias, row.source, pos)
            let apart = .emit(f, .LeU, .I64, .constant(f, .I64, row.bytes + 3, pos), .emit(f, .Add, .I64, gap, .constant(f, .I64, 3, pos), pos), pos)
            safe = .writeNeeds(f, needs, pos)
            for test in [positive, active, inside, apart]
            {
                safe = .emit(f, .And, .I8, safe, test, pos)
            }
        }
        else
        {
            let offset = .emit(f, .Sub, .I64, row.source, row.base, pos)
            let fits   = .emit(f, .LeU, .I64, offset, .constant(f, .I64, row.size - row.bytes, pos), pos)
            let gap    = .emit(f, .Sub, .I64, row.dest, row.source, pos)
            let apart  = .emit(f, .LtU, .I64, .constant(f, .I64, row.bytes - 2, pos), .emit(f, .Sub, .I64, gap, .constant(f, .I64, 1, pos), pos), pos)
            safe = .emit(f, .And, .I8, fits, apart, pos)
        }

        let index = f.addValue(.I64)
        let end   = .constant(f, .I64, row.bytes, pos)
        let step  = .constant(f, .I64, 32, pos)

        // Read a full vector first. Start the remaining vectors at the remainder,
        // overlapping that first load when necessary, to end exactly at the row boundary.
        let first = .constant(f, .I64, 1 + (row.bytes - 1) % 32, pos)

        .code.add(IrInst{.Branch, .Void, safe, scan, no, pos})
        .endBlock(f, enter)

        .code.clear()
        var scalar = row.bias
        if row.lines
        {
            // OR all the samples, then test the top three bits of each byte.
            scalar = .constant(f, .I32, 0xE0E0E0E0, pos)
        }
        else if row.unit
        {
            scalar = .constant(f, .I32, Swag.U32.Max, pos)
        }
        else if row.descending
        {
            scalar = .emit(f, .Load, .I32, row.bias, NoValue, pos)
        }

        var flip = NoValue
        if not row.unit and not row.lines
        {
            // Adding a negative bias overflows exactly when the complemented input
            // exceeds Max + bias. Otherwise the input must not exceed Max - bias.
            let sign = .emit(f, .ShrS, .I32, scalar, .constant(f, .I32, 31, pos), pos)
            let max  = .constant(f, .I32, 0x7FFF_FFFF, pos)
            let edge = .emit(f, .Xor, .I32, max, sign, pos)
            let last = .emit(f, .Sub, .I32, edge, scalar, pos)
            scalar = .emit(f, .Xor, .I32, last, sign, pos)
            flip   = .lanes(f, .Splat, sign, sign, pos)
        }

        let bias      = .lanes(f, .Splat, scalar, scalar, pos)
        let firstData = row.lines ? .readLines(f, row, NoValue, pos) : .emit(f, .Load, .V256, row.source, NoValue, pos)
        let init      = flip == NoValue ? firstData : .lanes(f, .Xor, firstData, flip, pos)
        let high      = f.addValue(.V256)
        .code.add(IrInst{.Copy, .V256, high, init, NoValue, pos})
        .code.add(IrInst{.Copy, .I64, index, first, NoValue, pos})
        .code.add(IrInst{.Jump, .Void, NoValue, scan + 1, NoValue, pos})
        .endBlock(f, scan)

        .code.clear()
        let at    = row.lines ? NoValue : .emit(f, .Add, .I64, row.source, index, pos)
        let data  = row.lines ? .readLines(f, row, index, pos) : .emit(f, .Load, .V256, at, NoValue, pos)
        let terms = flip == NoValue ? data : .lanes(f, .Xor, data, flip, pos)
        let upper = .lanes(f, row.lines ? IrVector.Or : row.unit ? IrVector.MaxU : IrVector.MaxS, high, terms, pos)
        .code.add(IrInst{.Copy, .V256, high, upper, NoValue, pos})
        .code.add(IrInst{.Add, .I64, index, index, step, pos})
        let more = .emit(f, .LtU, .I64, index, end, pos)
        .code.add(IrInst{.Branch, .Void, more, scan + 1, scan + 2, pos})
        .endBlock(f, scan + 1)

        .code.clear()

        // Incrementing by at most one fits below the unsigned maximum.
        // For a signed addition only the extreme in the direction of the bias can overflow.
        // On failure the original loop writes the prefix and reports the first overflow.
        var bad = NoValue
        if row.lines
        {
            let bits = .lanes(f, .And, high, bias, pos)
            let zero = .lanes(f, .Xor, high, high, pos)
            let good = .lanes(f, .Eq, bits, zero, pos)
            bad = .lanes(f, .Eq, good, zero, pos)
        }
        else if row.unit
        {
            bad = .lanes(f, .Eq, high, bias, pos)
        }
        else
        {
            bad = .lanes(f, .Gt, high, bias, pos)
        }

        let mask = .lanes(f, .SignMask, bad, bad, pos)
        let pass = .emit(f, .Eq, .I32, mask, .constant(f, .I32, 0, pos), pos)
        .code.add(IrInst{.Branch, .Void, pass, yes, no, pos})
        .endBlock(f, scan + 2)
    }
}

// A candidate for the row scan. The proof itself runs after the loop invariants move.
func startsByteSum(f: *IrFunction, header: u32)->bool
{
    var block = header
    for _ in 3
    {
        let part = f.blocks[block]
        if part.count < 3
        {
            return false
        }

        let at     = part.first + part.count - 3
        let add    = f.code[at]
        let check  = f.code[at + 1]
        let branch = f.code[at + 2]
        if add.op != .Add or
           add.type != .I8 or
           check.op != .LtU or
           check.a != add.dst or
           branch.op != .Branch or
           not isStop(f, branch.a)
        {
            return false
        }

        block = branch.b
    }

    return true
}
