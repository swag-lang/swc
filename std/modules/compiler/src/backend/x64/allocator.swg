#global internal
#global namespace X64

using Core

// Tells where a value lives: a register below 32, a spill slot from [[SpillBase]], a stack
// argument of the function from [[IncomingBase]], the address it was loaded from after [[LoadedBase]], or nowhere.
alias Place = u32

const NoPlace      = Swag.U32.Max
const SpillBase    = 0x100_u32
const LoadedBase   = 0x2000_0000_u32
const IncomingBase = 0x4000_0000_u32

// The largest copy or clear written as plain moves, then as a loop of vector moves. Past it, a string
// instruction does the work.
const MaxInlineBytes = 192_u64
const MaxVectorBytes = 2048_u64
const MoveBlockBytes = 128_u64     // Bytes that one turn of this loop moves

// A fixed comparison of one to four vectors needs only the two vector scratch registers.
func comparesVectors(inst: *const Inst)->bool => inst.flags & .ImmB and inst.imm >= 16 and inst.imm <= 4 * VectorBytes

// Marks a run of instructions where a value must keep its place.
//
// Instruction `i` reads its operands at `4 * i`, destroys registers at `4 * i + 2` and writes its
// result at `4 * i + 3`.
private struct LiveRange
{
    from: u32
    end:  u32
    next: u32     // Next range of the same value, in order
}

// Marks the registers an instruction destroys.
private struct Clobber
{
    at:   u32
    mask: u32
    cost: f32     // Of the loops around it
}

// Records whether a block first reads or first writes a value.
private struct BlockEvent
{
    block:  u32
    value:  u32     // Index among the values that cross blocks
    writes: bool
    next:   u32 = NoValue     // Next event of the same group of values
}

// Names the blocks that a block goes to. One that ends the function goes past the last block.
private struct BlockExit
{
    first:  u32
    second: u32
    table:  u32 = NoValue     // Jump table that gives other ones
}

// Holds 64 of the values that cross blocks, whose liveness is solved together.
//
// No value of the group is alive at the limit between two blocks outside of `first` to `last`.
private struct LiveGroup
{
    events: u32 = NoValue     // First event of its values
    first:  u32 = NoValue
    last:   u32
    base:   u32     // Place in the live sets of the one of `first`
}

// Names a predecessor of a block.
struct BlockEdge
{
    from: u32
    next: u32     // Next one of the same block
}

// Names a spilled value that may still get a register.
private struct Retry
{
    value:  u32
    weight: f32
}

// Holds the allocation state of one value.
struct Interval
{
    range:     u32 = NoValue     // First range that matters to what is left to allocate
    first:     u32 = NoValue     // First range of all
    end:       u32
    cost:      f32               // Reads and writes, weighted by the loops around them
    size:      u32               // Number of positions covered
    owner:     u32               // Block of the first reference, plus one
    seen:      u32               // Block of the last recorded event, plus one
    crossing:  u32 = NoValue     // Index among the values that cross blocks
    hintValue: u32 = NoValue     // Value whose register is preferred
    next:      u32 = NoValue     // Next value that starts at the same instruction
    active:    u32 = NoValue     // Next value of the same register
    lastDef:   u32               // Last instruction that writes it, plus one
    merged:    u32 = NoValue     // Value whose place it shares
    member:    u32 = NoValue     // Next value of those that share a place, from their owner on
    saved:     u32 = NoValue     // Index of its copy around the calls
    hintReg:   Reg = NoReg
    atEntry:   bool     // A parameter read before it is written
    isShared:  bool     // Another value has the same place
    isWidened: bool     // On the stack, its 32 bits are also read as 64
}

// Gives every value of a function a register or a stack slot, by a linear scan over the live
// ranges, holes included. A value keeps one place for its whole life.
struct Allocator
{
    places:     Array!{Place}     // Place of each value
    used:       u32     // Registers that hold a value at some point
    spillCount: u32     // Number of 8-byte spill slots

    regions:    Array!{LoopRegion}     // Loops where some spilled values have a register, in order
    locals:     Array!{LocalPlace}
    transfers:  Array!{Transfer}
    transferOf: Array!{u32}     // First transfer of each block, or `NoValue`, when there are transfers
    leavings:   Array!{ExitStore}
    leavingOf:  Array!{u32}     // First of them for each block, the same way

    saved:  Array!{CallSaved}     // Values that the calls destroy
    moves:  Array!{CallMove}
    moveAt: Array!{u32}     // First move of each instruction, or `NoValue`, when there are moves

    private
    {
        intervals: Array!{Interval}
        ranges:    Array!{LiveRange}
        clobbers:  Array!{Clobber}
        events:    Array!{BlockEvent}
        crossing:  Array!{u32}     // Values that cross blocks
        groups:    Array!{LiveGroup}
        exits:     Array!{BlockExit}
        costs:     Array!{f32}     // How often each block runs for one run of the function, more or less
        nearest:   Array!{u32}     // First block that goes to each block, or `NoValue`
        farthest:  Array!{u32}     // Last block that goes to each block, or zero
        liveIn:    Array!{u64}     // For the group being solved, values alive at the start of each block
        written:   Array!{u64}     // The same for the values written before they are read
        liveOut:   Array!{u64}     // For each group, values alive at the end of its blocks
        starts:    Array!{u32}     // First value that starts at each instruction
        slotEnds:  Array!{u32}
        previous:  Array!{u32}     // For each instruction, the one before that writes the same value, plus one
        spilled:   Array!{u32}
        retries:   Array!{Retry}
        edges:     Array!{BlockEdge}     // Predecessors of the blocks, as linked lists
        edgeHead:  Array!{u32}
        heads:     [32] u32     // Values that hold each register
    }
}

impl Allocator
{
    // Finds a place for the values of `body`, the code of function `index`, whose parameters are where `entry` puts them.
    mtd run(module: *const IrModule, index: u32, body: *Body, abi, entry: *const Abi)
    {
        let function = ref module.functions[index]
        .reset(body)
        .estimateCosts(body)
        .findCrossing(module, body, abi)
        .solveLiveness(body)
        .buildRanges(module, body, abi)
        .hintParameters(function, body, entry)
        .holdParameters(function, body)
        .mergeCopies(body)
        .scan(body, abi)
        .retrySpilled(function, body, abi)
        .saveAroundCalls(body, abi)
        .splitAtLoops(body, abi)
        .recomputeSpilled(body)
        .leaveInMemory(body)
        .assignSlots(function, body, entry)
        .placeMerged()
        .findWidened(body)
    }

    // Returns whether the place of `value` on the stack must hold zeros above its 32 bits.
    mtd const isWidened(value: u32)->bool => .intervals[.ownerOf(value)].isWidened

    // The last read of the whole group precedes the write of the result at this instruction.
    mtd const endsAtRead(value, at: u32)->bool => .intervals[.ownerOf(value)].end == at * 4 + 1

    // Returns how often `block` runs for one run of the function, more or less.
    mtd const costOf(block: u32)->f32 => .costs[block]

    // Returns whether parameter `value` is read before it is written.
    mtd const isLiveAtEntry(value: u32)->bool => .intervals[value].atEntry
}

private impl Allocator
{
    // Finds the values of 32 bits that share their place on the stack with the same one in 64 bits: writing the whole
    // place spares a read and a write.
    mtd findWidened(body: *const Body)
    {
        if .spilled.isEmpty()
        {
            return
        }

        for ref inst in body.insts where inst.op == .ExtendU and body.values[inst.a].type == .I32
        {
            let place = .places[inst.a]
            if place == .places[inst.dst] and
               place >= SpillBase and
               place < LoadedBase and
               not body.values[inst.a].dirty and
               not body.values[inst.a].remat
            {
                .intervals[.ownerOf(inst.a)].isWidened = true
            }
        }

        // A value of 64 bits can live there after its low half was read: the high one must stay.
        for ref inst in body.insts where inst.op == .Truncate and .ownerOf(inst.a) == .ownerOf(inst.dst)
        {
            .intervals[.ownerOf(inst.dst)].isWidened = false
        }
    }

    mtd reset(body: *const Body)
    {
        let count = body.values.count
        .places.clear()
        .places.resize(count)
        .places.fill(NoPlace)
        .intervals.clear()
        .intervals.resize(count)
        .ranges.clear()
        .clobbers.clear()
        .events.clear()
        .crossing.clear()
        .spilled.clear()
        .used       = 0
        .spillCount = 0
        for i in 32
        {
            .heads[i] = NoValue
        }
    }

    // Estimates how often each block runs, from the loops around it and from the conditions that lead to it.
    //
    // A call that is made once in a while must not cost its registers to a whole loop.
    mtd estimateCosts(body: *const Body)
    {
        const Rarest = 1_f32 / 64

        let count = cast(u32, body.blocks.count)
        .costs.clear()
        .costs.resize(count)
        .costs[0] = 1
        for ref block, index in body.blocks
        {
            let k    = cast(u32, index)
            let part = Math.clamp(.costs[k], Rarest, 1)
            .costs[k] = part * loopCost(block.depth)
            let last = ref body.insts[block.end - 1]
            if last.op == .Jump and last.form == .Table
            {
                let table = body.tables[last.b]
                let share = part / cast(f32, table.entryCount)
                for i in table.entryCount
                {
                    .addPath(k, body.tableEntries[table.firstEntry + i], share)
                }
            }
            else if last.op == .Jump
            {
                .addPath(k, last.a, part)
            }
            else if last.op == .Branch
            {
                let chance = .chanceOf(body, k, last)
                .addPath(k, last.a, part * chance)
                .addPath(k, last.b, part * (1 - chance))
            }
        }
    }

    // Records that `share` of the turns, or of the runs, go from a block to a next one.
    mtd addPath(from, target: u32, share: f32)
    {
        if target > from
        {
            .costs[target] += share
        }
    }

    // Returns how often the branch `last`, at the end of block `from`, goes to its first target.
    mtd chanceOf(body: *const Body, from: u32, last: *const Inst)->f32
    {
        const Rare = 0.25_f32

        // A loop goes on until it ends, and what comes next runs as often as what comes before.
        let depth = body.blocks[from].depth
        if last.a <= from or last.b <= from
        {
            return last.a <= from ? 0 : 1
        }

        let isInside = body.blocks[last.a].depth >= depth
        if isInside != (body.blocks[last.b].depth >= depth)
        {
            return isInside ? 1 - Rare : Rare
        }

        let isCalling = body.hasCall(last.a, last.a)
        if isCalling != body.hasCall(last.b, last.b)
        {
            return isCalling ? Rare : 1 - Rare
        }

        // Two values that can be anything are rarely equal.
        if not (last.flags & .Fused) or last.form != .None
        {
            return 0.5
        }

        let test = ref body.insts[last.c]
        if (test.op == .Eq or test.op == .Ne) and
           test.form == .None and
           not (test.type == .I8 and (test.flags & .ImmB) and test.imm < 2)
        {
            return (test.op == .Eq) == (last.flags & .Invert == .Zero) ? 0.35 : 0.65
        }

        return 0.5
    }

    // Records the first reference of `value` in `block`.
    mtd noteReference(value, block: u32, writes: bool)
    {
        let interval = ref .intervals[value]
        if interval.seen == block + 1
        {
            return
        }

        interval.seen = block + 1
        if not interval.owner
        {
            interval.owner = block + 1
            if writes
            {
                return
            }
        }

        if interval.crossing == NoValue
        {
            interval.crossing = cast(u32, .crossing.count)
            .crossing.add(value)
            if interval.owner != block + 1
            {
                .events.add(BlockEvent{interval.owner - 1, interval.crossing, true})
            }
        }

        .events.add(BlockEvent{block, interval.crossing, writes})
    }

    // Finds the values that live across blocks, and the registers the instructions destroy.
    mtd findCrossing(module: *const IrModule, body: *const Body, abi: *const Abi)
    {
        let values = body.values.storage()
        for block, index in body.blocks
        {
            let k = cast(u32, index)
            for i in block.first until block.end
            {
                let inst = ref body.insts[i]
                if .isSkipped(inst)
                {
                    continue
                }

                var uses: UseList
                body.collectUses(inst, ref uses)
                for u in uses.count where not values[uses.items[u]].remat
                {
                    .noteReference(uses.items[u], k, false)
                }

                if inst.op == .Call or
                   inst.op == .CallHost or
                   inst.op == .CallIndirect or
                   inst.op == .Nop
                {
                    for a in cast(u32, inst.imm) where not values[body.arguments[inst.b + a]].remat
                    {
                        .noteReference(body.arguments[inst.b + a], k, false)
                    }
                }

                if inst.dst != NoValue
                {
                    .noteReference(inst.dst, k, true)
                }

                let mask = clobbersOf(module, body, inst, abi)
                if mask
                {
                    .clobbers.add(Clobber{i * 4 + 2, mask, .costs[index]})
                    .used |= mask & abi.calleeSaved
                }
            }
        }
    }

    // Returns whether `inst` writes no code where it stands.
    #[Swag.Inline]
    mtd const isSkipped(inst: *const Inst)->bool
    {
        if inst.op == .Nop
        {
            return not (inst.flags & .Vector)
        }

        return inst.isFused()
    }

    func clobbersOf(module: *const IrModule, body: *const Body, inst: *const Inst, abi: *const Abi)->u32
    {
        switch inst.op
        {
        case .Nop:

            // The loops forget the high half of every register when they end.
            return body.vectorLoops[inst.a].clobbers | highClobbers(body)

        case .Packed:
            return vectorOpOf(cast(u32, inst.imm)) == .Sha256Rounds ? 1_u32 << Xmm0 : 0

        case .Call, .CallHost, .CallIndirect:

            // Nothing is left to keep when the function ends by a jump to the other one.
            if inst.form == .Last
            {
                return 0
            }

            var mask = abi.callerSaved
            if abi.kind == .SystemV and not abi.isSplit and inst.op == .Call and keepsLeafRegister(ref module.functions[inst.a])
            {
                mask &= ~LeafFloatMask
            }

            return mask | highClobbers(body) | body.writtenByCall(module, inst)

        case .DivS, .DivU, .RemS, .RemU:
            if not (inst.flags & .ImmB) or dividesByWideProduct(body, inst)
            {
                return (1_u32 << Rax) | (1_u32 << Rdx)
            }

        case .MulHigh:
            return 1_u32 << Rdx

        case .AtomicAnd, .AtomicOr, .AtomicXor, .AtomicCompare:
            return inst.dst == NoValue ? 0 : 1_u32 << Rax

        case .Shl, .ShrU:
            if inst.form == .Rotate and not (inst.flags & .ImmB)
            {
                return 1_u32 << Rcx
            }

        case .MemEqual:
            if comparesVectors(inst)
            {
                return inst.imm >= VectorBytes ? highClobbers(body) : 0
            }

            return (1_u32 << Rcx) | (1_u32 << Rsi) | (1_u32 << Rdi) | highClobbers(body)

        case .MemCopy, .MemZero:
            if inst.imm > MaxInlineBytes
            {
                return (1_u32 << Rax) |
                       (1_u32 << Rcx) |
                       (1_u32 << Rsi) |
                       (1_u32 << Rdi) |
                       highClobbers(body)
            }

        default:
            break
        }

        return 0
    }

    // Returns every vector register when some values need the high half, which no call keeps.
    func highClobbers(body: *const Body)->u32 => body.hasWide ? 0xFFFF_0000 : 0

    // Computes the values alive at the limits of each block.
    //
    // Most values are only alive in a few blocks that follow each other, so a group of them only looks
    // at the blocks around its events.
    mtd solveLiveness(body: *const Body)
    {
        .groups.clear()
        .liveOut.clear()
        .groups.resize((.crossing.count + 63) / 64)
        if .groups.isEmpty()
        {
            return
        }

        for ref event, i in .events
        {
            let group = ref .groups[event.value / 64]
            event.next   = group.events
            group.events = cast(u32, i)
            group.first  = Math.min(group.first, event.block)
            group.last   = Math.max(group.last, event.block)
        }

        .findExits(body)
        .liveIn.clear()
        .liveIn.resize(body.blocks.count + 1)
        .written.clear()
        .written.resize(body.blocks.count + 1)
        for ref group in .groups
        {
            group.base = cast(u32, .liveOut.count)
            if .solveGroup(body, group)
            {
                continue
            }

            // A parameter, or a variable that a path does not write, is alive before its first event.
            .liveOut.resize(group.base)
            group.first = 0
            discard .solveGroup(body, group)
        }
    }

    // Finds where each block goes, and how far the blocks that go to each one are.
    mtd findExits(body: *const Body)
    {
        let count = cast(u32, body.blocks.count)
        .exits.clear()
        .exits.reserve(count)
        .nearest.clear()
        .nearest.resize(count + 1)
        .nearest.fill(NoValue)
        .farthest.clear()
        .farthest.resize(count + 1)
        for block, index in body.blocks
        {
            let k      = cast(u32, index)
            let last   = ref body.insts[block.end - 1]
            let isJump = last.op == .Jump or last.op == .Branch
            var exit   = BlockExit{first: isJump ? last.a : count, second: last.op == .Branch ? last.b : isJump ? last.a : count}
            .noteExit(k, exit.first)
            .noteExit(k, exit.second)
            if isJump and last.form == .Table
            {
                exit.table = last.b
                let table = body.tables[last.b]
                for i in table.entryCount
                {
                    .noteExit(k, body.tableEntries[table.firstEntry + i])
                }
            }

            .exits.add(exit)
        }
    }

    #[Swag.Inline]
    mtd noteExit(from, target: u32)
    {
        .nearest[target]  = Math.min(.nearest[target], from)
        .farthest[target] = Math.max(.farthest[target], from)
    }

    // Finds where the values of `group` are alive, from its first block on.
    //
    // Returns false when one of them is alive in a block before that one.
    mtd solveGroup(body: *const Body, group: *LiveGroup)->bool
    {
        // What a loop reads stays alive up to its end.
        let first = group.first
        var last  = group.last
        var block = first
        while block <= last
        {
            last  = Math.max(last, .farthest[block])
            block += 1
        }

        group.last = last
        let ins     = .liveIn.storage()
        let written = .written.storage()
        var item    = group.events
        while item != NoValue
        {
            let event = ref .events[item]
            (event.writes ? written : ins)[event.block] |= 1_u64 << (event.value & 63)
            item = event.next
        }

        .liveOut.resize(group.base + last - first + 1)
        let outs    = .liveOut.storage() + group.base
        var changed = true
        while changed
        {
            changed = false
            var k = last + 1
            while k > first
            {
                k -= 1
                let exit = .exits[k]
                var out  = ins[exit.first] | ins[exit.second]
                if exit.table != NoValue
                {
                    let table = body.tables[exit.table]
                    for i in table.entryCount
                    {
                        out |= ins[body.tableEntries[table.firstEntry + i]]
                    }
                }

                outs[k - first] = out
                let live = ins[k] | (out & ~written[k])
                if live != ins[k]
                {
                    ins[k]  = live
                    changed = true
                }
            }
        }

        var isWhole = true
        for k in first to last
        {
            isWhole    = isWhole and (first == 0 or not ins[k] or .nearest[k] >= first)
            ins[k]     = 0
            written[k] = 0
        }

        return isWhole
    }

    // Makes `value` live from `from` to `end`. Ranges are given from the last one to the first one.
    mtd addRange(value, from, end: u32)
    {
        let interval = ref .intervals[value]
        if interval.range != NoValue
        {
            let head = ref .ranges[interval.range]
            if head.from <= end
            {
                head.from = Math.min(head.from, from)
                head.end  = Math.max(head.end, end)
                return
            }
        }
        else
        {
            interval.end = end
        }

        .ranges.add(LiveRange{from, end, interval.range})
        interval.range = cast(u32, .ranges.count - 1)
    }

    // Makes `value` start at `at`, where it is written.
    mtd startRange(value, at: u32)
    {
        let index = .intervals[value].range
        if index != NoValue
        {
            let head = ref .ranges[index]
            if head.from <= at and at < head.end
            {
                head.from = at
                return
            }
        }

        .addRange(value, at, at + 1)
    }

    mtd buildRanges(module: *const IrModule, body: *const Body, abi: *const Abi)
    {
        let values = body.values.storage()
        var k      = body.blocks.count
        while k
        {
            k -= 1
            let block = body.blocks[k]
            let from  = block.first * 4
            let cost  = .costs[k]
            for group, w in .groups where k >= group.first and k <= group.last
            {
                var live = .liveOut[group.base + k - group.first]
                while live
                {
                    .addRange(.crossing[w * 64 + Math.trailingZeros(live)], from, block.end * 4)
                    live &= live - 1
                }
            }

            var i = block.end
            while i > block.first
            {
                i -= 1
                let inst = ref body.insts[i]
                if .isSkipped(inst)
                {
                    continue
                }

                if inst.dst != NoValue
                {
                    .startRange(inst.dst, i * 4 + 3)
                    .intervals[inst.dst].cost += cost
                }

                // A divisor must survive the registers a division destroys, and so must the address and the
                // operand of an atomic operation.
                let isLate   = traits(inst.op) == .TwoOperands and not (inst.flags & .ImmB)
                let isAtomic = isAtomic(inst.op)
                var uses: UseList
                body.collectUses(inst, ref uses)
                for u in uses.count
                {
                    let value = uses.items[u]
                    if not values[value].remat
                    {
                        .addRange(value, from, i * 4 + (isLate and value == inst.b or isAtomic and (value == inst.a or value == inst.b) ? 3_u32 : 1))
                        .intervals[value].cost += cost
                    }
                }

                switch inst.op
                {
                case .Call, .CallHost, .CallIndirect: .addArguments(module, body, inst, abi, from, i, cost)
                case .Nop: .addVectorArguments(body, inst, from, i, cost)
                default:   .hint(body, inst, i)
                }
            }
        }
    }

    func loopCost(depth: u32)->f32
    {
        switch depth
        {
        case 0:  return 1
        case 1:  return 8
        case 2:  return 64
        default: return 512
        }
    }

    mtd addArguments(module: *const IrModule, body: *const Body, inst: *const Inst, abi: *const Abi, from, at: u32, cost: f32)
    {
        var cursor: ArgumentCursor
        cursor.start(inst.op == .Call ? ref module.functions[inst.a] : null)
        for a in cast(u32, inst.imm)
        {
            let value = body.arguments[inst.b + a]
            let reg   = cursor.next(abi, body.values[value].type)
            if not body.values[value].remat
            {
                .addRange(value, from, at * 4 + 1)
                .intervals[value].cost    += cost
                .intervals[value].hintReg = reg
            }
        }

        if inst.dst != NoValue
        {
            .intervals[inst.dst].hintReg = isInXmm(inst.type) ? Xmm0 : Rax
        }
    }

    // Keeps what a part of a vector loop reads away from the registers it works in.
    mtd addVectorArguments(body: *const Body, inst: *const Inst, from, at: u32, cost: f32)
    {
        for i in cast(u32, inst.imm)
        {
            let value = body.arguments[inst.b + i]
            if not body.values[value].remat
            {
                .addRange(value, from, at * 4 + 3)
                .intervals[value].cost += cost
            }
        }
    }

    // Records the registers that would spare a move around `inst`.
    mtd hint(body: *const Body, inst: *const Inst, at: u32)
    {
        switch inst.op
        {
        case .Return:
            if inst.a != NoValue
            {
                .intervals[inst.a].hintReg = isInXmm(inst.type) ? Xmm0 : Rax
            }

        case .Copy, .Truncate, .ExtendS, .ExtendU:
            .intervals[inst.dst].hintValue = inst.a
            if .intervals[inst.a].hintValue == NoValue
            {
                .intervals[inst.a].hintValue = inst.dst
            }

        case .DivS, .DivU, .RemS, .RemU:
            if not (inst.flags & .ImmB)
            {
                .intervals[inst.a].hintReg   = Rax
                .intervals[inst.dst].hintReg = inst.op == .DivS or inst.op == .DivU ? Rax : Rdx
            }
            else if inst.op == .RemS or inst.op == .RemU
            {
                .intervals[inst.dst].hintValue = inst.a
            }

        case .MulHigh:
            .intervals[inst.a].hintReg = Rdx

        case .Add, .Sub, .Mul, .And, .Or, .Xor, .Neg, .Not, .AddF, .SubF, .MulF, .DivF,
             .NegF, .Select, .CountOnes, .LeadingZeros, .TrailingZeros, .SwapBytes:
            .intervals[inst.dst].hintValue = inst.form == .None or inst.b == NoValue or inst.op == .Select and inst.form != .Count ? inst.a : inst.b
            .hintOperand(inst, at)

            // Keep a recurring high byte in BH, leaving AH, CH and DH
            // available to the intermediate results of the same loop.
            if inst.form == .Field and
               inst.imm == (8_u64 << 16 | 255) and
               body.values[inst.a].defs > 1 and
               .intervals[inst.a].hintReg == NoReg
            {
                .intervals[inst.a].hintReg = Rbx
            }

        case .Packed:
            let op    = vectorOpOf(cast(u32, inst.imm))
            let isSum = op >= .MulAdd and op <= .MulAdd52High and not (inst.flags & .MemB)
            .intervals[inst.dst].hintValue = isSum ? inst.c : inst.a != NoValue ? inst.a : inst.b

        case .AtomicAnd, .AtomicOr, .AtomicXor, .AtomicCompare:
            if inst.dst != NoValue
            {
                .intervals[inst.dst].hintReg = Rax
            }

        case .Shl, .ShrS, .ShrU:
            .intervals[inst.dst].hintValue = inst.a
            .hintOperand(inst, at)
            if inst.form == .Rotate and inst.b != NoValue
            {
                .intervals[inst.b].hintReg = Rcx
            }

        default:
            break
        }
    }

    // Gives to the operand whose register the result takes the one that a call or a return wants for this result: every step of
    // the computation of an argument is then in its register. The steps are seen from the last one to the first one.
    mtd hintOperand(inst: *const Inst, at: u32)
    {
        let result = ref .intervals[inst.dst]
        if inst.form == .None and
           inst.flags == .Zero and
           (traits(inst.op) & .Commutes) and
           not .endsWith(inst.a, at) and
           .endsWith(inst.b, at)
        {
            result.hintValue = inst.b
        }

        let source = result.hintValue
        if .endsWith(source, at) and .intervals[source].hintReg == NoReg
        {
            .intervals[source].hintReg = result.hintReg
        }
    }

    // Tells whether nothing after the instruction at `at`, which reads `value`, reads what it holds there. The ranges after this
    // instruction are known.
    mtd const endsWith(value, at: u32)->bool
    {
        if value == NoValue
        {
            return false
        }

        let range = .intervals[value].range
        return range != NoValue and .ranges[range].end == at * 4 + 1
    }

    // Keeps a parameter where it arrives for the whole function, when nothing else can be there.
    mtd holdParameters(function: *const IrFunction, body: *const Body)
    {
        for parameter, i in function.carried where parameter != 0 and body.held & (1_u32 << CarriedRegs[i])
        {
            let value    = cast(u32, parameter) - 1
            let interval = ref .intervals[value]
            interval.range = NoValue
            interval.end   = 0
            .addRange(value, 0, cast(u32, body.insts.count) * 4)
            .places[value] = CarriedRegs[i]
        }
    }

    mtd hintParameters(function: *const IrFunction, body: *const Body, abi: *const Abi)
    {
        var cursor: ArgumentCursor
        cursor.start(function)
        for value, i in body.values
        {
            if not value.isParam
            {
                break
            }

            let interval = ref .intervals[i]
            let reg      = cursor.next(abi, value.type)
            if interval.range != NoValue and .ranges[interval.range].from == 0
            {
                interval.hintReg = reg
                interval.atEntry = true
                if reg != NoReg
                {
                    // In memory, it would have to be stored first.
                    interval.cost += 1
                }
            }
        }
    }
}

// Values that share a place.
private impl Allocator
{
    // Gives one place to a value and to its copy when both are in use, as long as they are equal.
    //
    // Truncating an integer also keeps the register, and so does extending one whose register is
    // already clear above its type. Clearing it would change the values it was truncated from.
    mtd mergeCopies(body: *const Body)
    {
        var isReady = false
        var block   = 0_u32
        for ref inst, i in body.insts
        {
            while i >= body.blocks[block].end
            {
                block += 1
            }

            switch inst.op
            {
            case .Copy, .Truncate, .ExtendU: break
            default: continue
            }

            if body.values[inst.a].remat or (inst.op == .ExtendU and body.values[inst.a].dirty)
            {
                continue
            }

            let source = .ownerOf(inst.a)
            let target = .ownerOf(inst.dst)
            if source == target
            {
                .intervals[source].cost -= 2 * .costs[block]
                continue
            }

            if .intervals[source].range == NoValue or
               .intervals[target].range == NoValue or
               not .overlaps(ref .intervals[source], ref .intervals[target])
            {
                continue
            }

            if not isReady
            {
                isReady = true
                .linkDefinitions(body)
            }

            let at = cast(u32, i)
            if not .interferes(body, source, target, at) and not .interferes(body, target, source, at)
            {
                // A parameter stays the owner: the caller may have left it on the stack. Of two parameters, it is
                // the one whose first value is read.
                let isOwner = body.values[source].isParam and
                              (.intervals[source].atEntry or not body.values[target].isParam)
                let owner = isOwner ? source : target
                .merge(owner, isOwner ? target : source)

                // In one place, the copy reads and writes nothing.
                .intervals[owner].cost -= 2 * .costs[block]
            }
        }
    }

    mtd const ownerOf(value: u32)->u32
    {
        var owner = value
        while .intervals[owner].merged != NoValue
        {
            owner = .intervals[owner].merged
        }

        return owner
    }

    mtd linkDefinitions(body: *const Body)
    {
        .previous.clear()
        .previous.resize(body.insts.count)
        for ref inst, i in body.insts where inst.dst != NoValue and not .isSkipped(inst)
        {
            let interval = ref .intervals[inst.dst]
            .previous[i]     = interval.lastDef
            interval.lastDef = cast(u32, i) + 1
        }
    }

    // Returns whether an instruction other than `copy` gives `value` something else while `other` is in use.
    //
    // Both stand for all the values that share their place. Those in use together are equal, so another copy between
    // the two groups changes nothing either.
    mtd const interferes(body: *const Body, value, other, copy: u32)->bool
    {
        const MaxDefinitions = 16

        // The call writes the parameters.
        if .intervals[value].atEntry and .isLive(other, 0)
        {
            return true
        }

        var at = .intervals[value].lastDef
        for _ in MaxDefinitions
        {
            if not at
            {
                return false
            }

            if at - 1 != copy and
               not .isCopyAmong(body, at - 1, value, other) and
               .isLive(other, (at - 1) * 4 + 3)
            {
                return true
            }

            at = .previous[at - 1]
        }

        return true
    }

    // Returns whether instruction `at` only copies a value that has the place of `one` or of `other`.
    mtd const isCopyAmong(body: *const Body, at, one, other: u32)->bool
    {
        let inst = ref body.insts[at]
        if inst.op != .Copy or body.values[inst.a].remat
        {
            return false
        }

        let source = .ownerOf(inst.a)
        return source == one or source == other
    }

    // Returns whether `value` is in use at `position`, or may be.
    mtd const isLive(value, position: u32)->bool
    {
        const MaxRanges = 64

        var index = .intervals[value].range
        for _ in MaxRanges
        {
            if index == NoValue or .ranges[index].from > position
            {
                return false
            }

            if position < .ranges[index].end
            {
                return true
            }

            index = .ranges[index].next
        }

        return true
    }

    // Makes `owner` live wherever `other` does.
    mtd merge(owner, other: u32)
    {
        let into = ref .intervals[owner]
        let from = ref .intervals[other]
        from.merged   = owner
        into.isShared = true
        var last = other
        while .intervals[last].member != NoValue
        {
            last = .intervals[last].member
        }

        .intervals[last].member = into.member
        into.member = other
        into.cost   += from.cost
        into.end    = Math.max(into.end, from.end)
        if into.hintReg == NoReg
        {
            into.hintReg = from.hintReg
        }

        // Interleave the ranges, joining the ones that touch.
        var a = into.range
        var b = from.range
        last = NoValue
        while a != NoValue or b != NoValue
        {
            let isFirst = b == NoValue or (a != NoValue and .ranges[a].from <= .ranges[b].from)
            let next    = isFirst ? a : b
            if isFirst
            {
                a = .ranges[a].next
            }
            else
            {
                b = .ranges[b].next
            }

            if last != NoValue and .ranges[next].from <= .ranges[last].end
            {
                .ranges[last].end = Math.max(.ranges[last].end, .ranges[next].end)
                continue
            }

            if last == NoValue
            {
                into.range = next
            }
            else
            {
                .ranges[last].next = next
            }

            .ranges[next].next = NoValue
            last = next
        }

        // Both lists of definitions follow each other.
        var at = from.lastDef
        if at
        {
            while .previous[at - 1]
            {
                at = .previous[at - 1]
            }

            .previous[at - 1] = into.lastDef
            into.lastDef      = from.lastDef
        }
    }

    mtd placeMerged()
    {
        for i in .intervals.count where .intervals[i].merged != NoValue
        {
            .places[i] = .places[.ownerOf(cast(u32, i))]
        }
    }
}

// The scan itself.
private impl Allocator
{
    mtd scan(body: *const Body, abi: *const Abi)
    {
        .starts.clear()
        .starts.resize(body.insts.count)
        .starts.fill(NoValue)
        var i = .intervals.count
        while i
        {
            i -= 1
            let interval = ref .intervals[i]
            if interval.range != NoValue and interval.merged == NoValue
            {
                let start = ref .starts[.ranges[interval.range].from / 4]
                interval.next  = deref start
                deref start    = cast(u32, i)
                interval.first = interval.range
                .measure(interval)
            }
        }

        for at in .starts.count
        {
            var value = .starts[at]
            while value != NoValue
            {
                .allocate(value, cast(u32, at) * 4, isInXmm(body.values[value].type), abi)
                value = .intervals[value].next
            }
        }
    }

    mtd measure(interval: *Interval)
    {
        var index = interval.range
        while index != NoValue
        {
            let range = .ranges[index]
            interval.size += range.end - range.from
            index         = range.next
        }
    }

    mtd allocate(value, now: u32, float: bool, abi: *const Abi)
    {
        if .places[value] != NoPlace
        {
            return
        }

        let interval  = ref .intervals[value]
        let forbidden = .forbiddenOf(interval) | abi.reserved
        let order: [..] const Reg = float ? abi.floatOrder : abi.intOrder

        let hinted = .hintOf(interval)
        for reg in hinted
        {
            if reg != NoReg and
               isXmm(reg) == float and
               not (forbidden & (1_u32 << reg)) and
               .isUsable(reg, interval, abi) and
               .isFree(reg, interval, now)
            {
                .assign(value, reg)
                return
            }
        }

        for reg in order where not (forbidden & (1_u32 << reg))
        {
            if .isUsable(reg, interval, abi) and .isFree(reg, interval, now)
            {
                .assign(value, reg)
                return
            }
        }

        .evict(value, forbidden, order, abi)
    }

    // Returns the registers `interval` would rather have.
    mtd const hintOf(interval: *const Interval)->[3] Reg
    {
        var result: [3] Reg = [interval.hintReg, NoReg, NoReg]
        if interval.hintValue != NoValue
        {
            let place = .places[.ownerOf(interval.hintValue)]
            if place < 32
            {
                result[1] = cast(u8, place)
            }

            result[2] = .intervals[interval.hintValue].hintReg
        }

        return result
    }

    // Returns whether `reg` is worth using: saving a register costs as much as two memory accesses.
    #[Swag.Inline]
    mtd const isUsable(reg: Reg, interval: *const Interval, abi: *const Abi)->bool
    {
        let bit = 1_u32 << reg
        return not (abi.calleeSaved & bit) or (.used & bit) or interval.cost > 2
    }

    // Returns the registers destroyed while `interval` is alive.
    mtd const forbiddenOf(interval: *const Interval)->u32
    {
        if .clobbers.isEmpty()
        {
            return 0
        }

        let clobbers = .clobbers.storage()
        let count    = .clobbers.count
        var mask     = 0_u32
        var index    = interval.range
        while index != NoValue
        {
            // Find the first instruction past the start of the range.
            let range = ref .ranges[index]
            var low   = countFirst(.clobbers.toSlice(), it.at < range.from)
            while low < count and clobbers[low].at < range.end
            {
                // Successive calls destroy the same registers.
                mask |= clobbers[low].mask
                low  += 1
                if (mask & 0xFFFF_0000) and low + 8 < count and clobbers[low + 7].at < range.end
                {
                    low += .skipSame(low, range.end, mask)
                }
            }

            index = range.next
        }

        return mask
    }

    // Counts the next clobbers before `end` that add nothing to `mask`.
    mtd const skipSame(from: u64, end, mask: u32)->u64
    {
        var at = from
        while at < .clobbers.count and .clobbers[at].at < end and not (.clobbers[at].mask & ~mask)
        {
            at += 1
        }

        return at - from
    }

    // Returns whether no value of `reg` is alive together with `interval`.
    mtd isFree(reg: Reg, interval: *Interval, now: u32)->bool
    {
        var link = ref .heads[reg]
        while deref link != NoValue
        {
            let other = ref .intervals[deref link]
            if other.end <= now
            {
                deref link = other.active
                continue
            }

            while .ranges[other.range].end <= now
            {
                other.range = .ranges[other.range].next
            }

            if .overlaps(other, interval)
            {
                return false
            }

            link = ref other.active
        }

        return true
    }

    mtd const overlaps(a, b: *const Interval)->bool
    {
        let ranges = .ranges.storage()
        var i      = a.range
        var k      = b.range
        while i != NoValue and k != NoValue
        {
            if ranges[i].end <= ranges[k].from
            {
                i = ranges[i].next
            }
            else if ranges[k].end <= ranges[i].from
            {
                k = ranges[k].next
            }
            else
            {
                return true
            }
        }

        return false
    }

    mtd assign(value: u32, reg: Reg)
    {
        .places[value] = reg
        .used          |= 1_u32 << reg
        .intervals[value].active = .heads[reg]
        .heads[reg]    = value
    }

    // Gives `value` the register whose values are the cheapest to keep in memory, unless `value`
    // is cheaper still.
    mtd evict(value, forbidden: u32, order: [..] const Reg, abi: *const Abi)
    {
        let interval = ref .intervals[value]
        var best     = weightOf(interval)
        var bestReg  = NoReg
        for reg in order where not (forbidden & (1_u32 << reg))
        {
            if not .isUsable(reg, interval, abi)
            {
                continue
            }

            var weight = 0_f32
            var other  = .heads[reg]
            while other != NoValue and weight < best
            {
                if .overlaps(ref .intervals[other], interval)
                {
                    weight += weightOf(ref .intervals[other])
                }

                other = .intervals[other].active
            }

            if weight < best
            {
                best    = weight
                bestReg = reg
            }
        }

        if bestReg == NoReg
        {
            .spill(value)
            return
        }

        var link = ref .heads[bestReg]
        while deref link != NoValue
        {
            let other = deref link
            if .overlaps(ref .intervals[other], interval)
            {
                deref link = .intervals[other].active
                .spill(other)
            }
            else
            {
                link = ref .intervals[other].active
            }
        }

        .assign(value, bestReg)
    }

    func weightOf(interval: *const Interval)->f32 => interval.cost / cast(f32, interval.size + 100)

    mtd spill(value: u32)
    {
        .places[value] = SpillBase
        .spilled.add(value)
    }

    // Lists again all the values of each register, with all their ranges: the scan drops what ended.
    mtd restoreHeads()
    {
        for i in 32
        {
            .heads[i] = NoValue
        }

        for ref interval, i in .intervals where interval.first != NoValue
        {
            interval.range = interval.first
            let place = .places[i]
            if place < 32
            {
                interval.active = .heads[place]
                .heads[place]   = cast(u32, i)
            }
        }
    }

    // Gives a register to the spilled values that one can hold after all. The scan spills a value as soon
    // as another one needs its register, without looking for another register.
    mtd retrySpilled(function: *const IrFunction, body: *const Body, abi: *const Abi)
    {
        const MaxChecks = 20000

        if .spilled.isEmpty()
        {
            return
        }

        .restoreHeads()
        .retries.clear()
        for value in .spilled
        {
            .retries.add(Retry{value, weightOf(ref .intervals[value])})
        }

        .retries.sort(func(left, right)->s32 => left.weight > right.weight ? -1 : left.weight < right.weight ? 1 : left.value < right.value ? -1 : 1)
        var checks = 0_u32
        for retry in .retries
        {
            let value     = retry.value
            let interval  = ref .intervals[value]
            let forbidden = .forbiddenOf(interval) | abi.reserved

            // On System V a push can take the place of the only spill slot and align the stack for a call.
            // Saving the register then also spares the two instructions that adjust the stack pointer.
            let aligns = .spilled.count == 1 and
                         abi.kind == .SystemV and
                         interval.cost > 1 and
                         (forbidden & abi.callerSaved) == abi.callerSaved and
                         function.slots.isEmpty() and
                         body.vectorLoops.isEmpty() and
                         (Math.countOnes(.used & abi.calleeSaved) & 1) == 0

            let order: [..] const Reg = isInXmm(body.values[value].type) ? abi.floatOrder : abi.intOrder
            for reg in order where not (forbidden & (1_u32 << reg))
            {
                if not aligns and not .isUsable(reg, interval, abi)
                {
                    continue
                }

                var other = .heads[reg]
                while other != NoValue and not .overlaps(ref .intervals[other], interval)
                {
                    checks += 1
                    other  = .intervals[other].active
                }

                if other == NoValue
                {
                    .assign(value, reg)
                    break
                }
            }

            if checks > MaxChecks
            {
                break
            }
        }
    }

    // Computes again, where they are used, the spilled addresses and constants.
    mtd recomputeSpilled(body: *Body)
    {
        for value in .spilled
        {
            if .places[value] != SpillBase or .intervals[value].isShared
            {
                continue
            }

            let def = body.onlyDef(value)
            if not def or not (traits(def.op) & .Address) or not body.isRecomputable(def)
            {
                continue
            }

            // The loops that have it in a register read it from the stack first.
            var isLocal = false
            for ref local in .locals where local.value == value
            {
                isLocal = true
                break
            }

            if not isLocal
            {
                body.values[value].remat = true
                .places[value] = NoPlace
                def.flags      |= .Fused
            }
        }
    }

    // Reads again, where they are used, the spilled values that a load gives and that nothing writes in between. They
    // need no slot, and no copy to it.
    mtd leaveInMemory(body: *Body)
    {
        const MaxSteps = 20000_u32

        var steps = 0_u32
        for value in .spilled where .places[value] == SpillBase and not .intervals[value].isShared and steps < MaxSteps
        {
            let info = body.values[value]
            let def  = body.onlyDef(value)
            if not def or
               def.op != .Load or
               def.form != .None or
               def.flags != .Zero or
               def.type != info.type or
               info.isParam or
               sizeLog2(info.type) < 2 or
               not .isAddressKept(body, value, def.c) or
               .isWrittenOver(body, value, def, ref steps)
            {
                continue
            }

            var isLocal = false
            for ref local in .locals where local.value == value
            {
                isLocal = true
                break
            }

            if not isLocal
            {
                .places[value] = LoadedBase + def.c
                def.flags      |= .Fused
            }
        }
    }

    // Tells whether an address is still in registers wherever `value` is used, and past the instruction that uses it.
    mtd const isAddressKept(body: *const Body, value, index: u32)->bool
    {
        let address = ref body.addresses[index]
        if address.disp != cast(s64, cast #wrap(s32, address.disp)) or (address.kind == .Data and address.index != NoValue)
        {
            return false
        }

        for part in [address.kind == .Value ? address.base : NoValue, address.index] where part != NoValue
        {
            let interval = ref .intervals[part]
            if .places[part] >= 32 or
               body.values[part].remat or
               body.values[part].defs != 1 or
               interval.merged != NoValue or
               interval.isShared or
               interval.saved != NoValue
            {
                return false
            }

            var use  = .intervals[value].first
            var kept = interval.first
            while use != NoValue
            {
                let end = Memory.align(.ranges[use].end, 4)
                while kept != NoValue and .ranges[kept].end < end
                {
                    kept = .ranges[kept].next
                }

                if kept == NoValue or .ranges[kept].from > .ranges[use].from
                {
                    return false
                }

                use = .ranges[use].next
            }
        }

        return true
    }

    // Tells whether an instruction can write what `load` read while `value` is in use.
    mtd const isWrittenOver(body: *Body, value: u32, load: *const Inst, steps: *u32)->bool
    {
        let address = ref body.addresses[load.c]
        let base    = address.kind == .Value ? address.base : NoValue
        let size    = 1_u32 << sizeLog2(load.type)
        var use     = .intervals[value].first
        while use != NoValue
        {
            // The load itself is before the range that it starts.
            let range = .ranges[use]
            for i in (range.from + 3) / 4 until (range.end + 3) / 4
            {
                deref steps += 1
                let inst = ref body.insts[i]
                if inst.op == .Store
                {
                    if not body.areApart(inst.c, 1_u32 << sizeLog2(inst.type), load.c, size)
                    {
                        return true
                    }
                }
                else if (inst.op == .Nop and inst.flags & .Vector) or (traits(inst.op) & .Writes)
                {
                    return true
                }

                if inst.dst != NoValue and (inst.dst == base or inst.dst == address.index)
                {
                    return true
                }
            }

            use = range.next
        }

        return false
    }

    // Gives the spilled values their stack slots, shared by those that are never alive together.
    mtd assignSlots(function: *const IrFunction, body: *const Body, abi: *const Abi)
    {
        var cursor: ArgumentCursor
        cursor.start(function)
        for value, i in body.values
        {
            if not value.isParam
            {
                break
            }

            // An argument that arrived on the stack stays there.
            if cursor.next(abi, value.type) == NoReg and .places[i] == SpillBase
            {
                .places[i] = IncomingBase + cursor.stack - 1
            }
        }

        .slotEnds.clear()
        for at in .starts.count
        {
            if .spilled.isEmpty() and .saved.isEmpty()
            {
                break
            }

            var value = .starts[at]
            while value != NoValue
            {
                if .places[value] == SpillBase
                {
                    let count = Swag.max(1_u32 << sizeLog2(body.values[value].type), 8) / 8
                    .places[value] = SpillBase + .takeSlot(cast(u32, at) * 4, .intervals[value].end, count)
                }
                else if .intervals[value].saved != NoValue
                {
                    let saved = ref .saved[.intervals[value].saved]
                    let count = Swag.max(1_u32 << sizeLog2(saved.type), 8) / 8
                    saved.home = SpillBase + .takeSlot(cast(u32, at) * 4, .intervals[value].end, count)
                }

                value = .intervals[value].next
            }
        }

        .spillCount = cast(u32, .slotEnds.count)
    }

    // Reserves `count` slots in a row, and returns the first one.
    mtd takeSlot(from, end, count: u32)->u32
    {
        var free = 0_u32
        for i in cast(u32, Math.min(.slotEnds.count, 32))
        {
            free = .slotEnds[i] <= from ? free + 1 : 0
            if free == count
            {
                for k in count
                {
                    .slotEnds[i - k] = end
                }

                return i + 1 - count
            }
        }

        for _ in count
        {
            .slotEnds.add(end)
        }

        return cast(u32, .slotEnds.count) - count
    }
}
