#global internal
#global namespace X64

using Core

// Marks a loop where some spilled values live in registers. It holds the blocks from `first` to `last`.
struct LoopRegion
{
    first:      u32
    last:       u32
    firstLocal: u32
    localCount: u32
}

// Gives a spilled value a register for the time of a loop.
struct LocalPlace
{
    value: u32
    reg:   Reg
}

// Moves a value between its stack slot and its register: at the end of a block that leads to the loop, or
// at the start of a block that the loop leads to.
struct Transfer
{
    value:  u32
    reg:    Reg
    isLoad: bool
    next:   u32     // Next one of the same block
}

// Moves a value back to its stack slot on the way from a block to `target`, which other paths reach too.
struct ExitStore
{
    value:  u32
    reg:    Reg
    target: u32
    next:   u32     // Next one of the same block
}

// Names a spilled value that a loop uses.
private struct LoopUse
{
    value:     u32
    count:     u32
    isWritten: bool
}

private const MaxLoopUses = 16

// Registers for the spilled values, inside loops.
//
// A value that stays in memory because of the rest of the function can still find a register that is free
// during a loop. It is then read before the loop, and written back after it if it changed.
impl Allocator
{
    // Finds registers for the spilled values that the loops use.
    internal mtd splitAtLoops(body: *const Body, abi: *const Abi)
        where ends .edgeHead
        where ends .edges
        where ends .leavingOf
        where ends .transferOf
    {
        .regions.clear()
        .locals.clear()
        .transfers.clear()
        .leavings.clear()
        if .spilled.isEmpty() or body.tables.count
        {
            return
        }

        var isReady = false
        for i in 1 until body.blocks.count where body.blocks[i].isLoop
        {
            if not isReady
            {
                isReady = true
                .findEdges(body)
            }

            .splitAt(body, abi, cast(u32, i))
        }
    }

    // Lists the predecessors of each block, the last one first.
    private mtd findEdges(body: *const Body)
    {
        .edgeHead.clear()
        .edgeHead.resize(body.blocks.count)
        .edgeHead.fill(NoValue)
        .edges.clear()
        .transferOf.clear()
        .transferOf.resize(body.blocks.count)
        .transferOf.fill(NoValue)
        .leavingOf.clear()
        .leavingOf.resize(body.blocks.count)
        .leavingOf.fill(NoValue)
        for block, i in body.blocks
        {
            let last = ref body.insts[block.end - 1]
            if last.op == .Jump or last.op == .Branch
            {
                .addPredecessor(last.a, cast(u32, i))
                if last.op == .Branch and last.b != last.a
                {
                    .addPredecessor(last.b, cast(u32, i))
                }
            }
        }
    }

    private mtd addPredecessor(block, from: u32)
    {
        .edges.add(BlockEdge{from, .edgeHead[block]})
        .edgeHead[block] = cast(u32, .edges.count - 1)
    }

    // Returns whether every predecessor of `block` is between `first` and `last`.
    private mtd const comesOnlyFrom(block, first, last: u32)->bool
    {
        var edge = .edgeHead[block]
        while edge != NoValue
        {
            if .edges[edge].from < first or .edges[edge].from > last
            {
                return false
            }

            edge = .edges[edge].next
        }

        return true
    }

    private mtd splitAt(body: *const Body, abi: *const Abi, header: u32)
    {
        // The last block that goes back ends the loop.
        let first = header
        let last  = .edges[.edgeHead[header]].from
        if last < first or (.regions.count and first <= .regions.back().last)
        {
            return
        }

        var uses: [MaxLoopUses] LoopUse
        let count = .findLoopUses(body, body.blocks[first].first, body.blocks[last].end, uses.buffer)
        if not count
        {
            return
        }

        for i in first + 1 until last + 1 where not .comesOnlyFrom(i, first, last)
        {
            return
        }

        // The registers must be free in the loop, and at the end of the blocks that lead to it.
        let span = cast(u32, .intervals.count)
        .intervals.add(Interval{})
        .addRange(span, body.blocks[first].first * 4, body.blocks[last].end * 4)
        var edge     = .edgeHead[header]
        var hasEntry = false
        while edge != NoValue
        {
            let from = .edges[edge].from
            edge = .edges[edge].next
            if from < first
            {
                hasEntry = true
                .addRange(span, (body.blocks[from].end - 1) * 4, body.blocks[from].end * 4)
            }
        }

        let forbidden  = .forbiddenOf(ref .intervals[span]) | abi.reserved
        let firstLocal = cast(u32, .locals.count)
        for i in count where hasEntry and .canLeave(body, uses[i], first, last)
        {
            let use = uses[i]
            let reg = .freeRegister(body, abi, use, span, forbidden)
            if reg == NoReg
            {
                continue
            }

            // The span takes this register too, so that no other loop uses it at the same places.
            let holder = cast(u32, .intervals.count)
            .intervals.add(Interval{range: .intervals[span].range, end: .intervals[span].end, active: .heads[reg]})
            .heads[reg] = holder
            .used       |= 1_u32 << reg
            var member = use.value
            while member != NoValue
            {
                .locals.add(LocalPlace{member, reg})
                member = .intervals[member].member
            }

            .addTransfers(body, use, reg, first, last)
        }

        let localCount = cast(u32, .locals.count) - firstLocal
        if localCount
        {
            .regions.add(LoopRegion{first, last, firstLocal, localCount})
        }
    }

    // Finds the spilled values that the instructions from `first` to `end` use, and returns their number.
    private mtd findLoopUses(body: *const Body, first, end: u32, uses: [*] LoopUse)->u32
    {
        var count = 0_u32
        for i in first until end
        {
            let inst = ref body.insts[i]
            if .isSkipped(inst)
            {
                continue
            }

            // What the vectors write is not known here.
            if inst.op == .Nop
            {
                return 0
            }

            var list: UseList
            body.collectUses(inst, ref list)
            for u in list.count
            {
                .noteLoopUse(body, list.items[u], false, uses, ref count)
            }

            if inst.dst != NoValue
            {
                .noteLoopUse(body, inst.dst, true, uses, ref count)
            }
        }

        return count
    }

    private mtd const noteLoopUse(body: *const Body, use: u32, isWritten: bool, uses: [*] LoopUse, count: *u32)
    {
        let value = .ownerOf(use)
        if .places[value] != SpillBase or body.values[value].remat
        {
            return
        }

        for i in deref count where uses[i].value == value
        {
            uses[i].count     += 1
            uses[i].isWritten = uses[i].isWritten or isWritten
            return
        }

        if deref count < MaxLoopUses
        {
            uses[deref count] = LoopUse{value, 1, isWritten}
            deref count       += 1
        }
    }

    // Returns whether the value can go back to memory wherever the loop ends.
    private mtd const canLeave(body: *const Body, use: LoopUse, first, last: u32)->bool
    {
        // An earlier loop that leads to this one may keep the value in a register.
        var edge = .edgeHead[first]
        while edge != NoValue
        {
            let from = .edges[edge].from
            for ref region in .regions where from >= region.first and from <= region.last
            {
                for i in region.localCount where .locals[region.firstLocal + i].value == use.value
                {
                    return false
                }
            }

            edge = .edges[edge].next
        }

        for i in first until last + 1 where use.isWritten
        {
            let end = ref body.insts[body.blocks[i].end - 1]
            if end.op != .Jump and end.op != .Branch
            {
                continue
            }

            for target in [end.a, end.op == .Branch ? end.b : end.a]
            {
                if (target < first or target > last) and
                   .isInUse(use.value, body.blocks[target].first * 4) and
                   not .comesOnlyFrom(target, first, last) and
                   not canStoreOnExit(end, i, first, last)
                {
                    return false
                }
            }
        }

        return true
    }

    // Returns whether block `at` can write values back after its last jump that stays in the loop. The other
    // blocks would jump over these moves at each turn.
    private func canStoreOnExit(end: *const Inst, at, first, last: u32)->bool
    {
        if end.op == .Jump
        {
            return true
        }

        let isInner = end.a >= first and end.a <= last
        let inside  = isInner ? end.a : end.b
        let outside = isInner ? end.b : end.a
        return inside >= first and
               inside <= last and
               (outside < first or outside > last) and
               inside != at + 1
    }

    // Returns whether `value` is in use at `position`.
    private mtd const isInUse(value, position: u32)->bool
    {
        var index = .intervals[value].range
        while index != NoValue and .ranges[index].from <= position
        {
            if position < .ranges[index].end
            {
                return true
            }

            index = .ranges[index].next
        }

        return false
    }

    private mtd const freeRegister(body: *const Body, abi: *const Abi, use: LoopUse, span, forbidden: u32)->Reg
    {
        let order: [..] const Reg = isInXmm(body.values[use.value].type) ? abi.floatOrder : abi.intOrder
        for reg in order where not (forbidden & (1_u32 << reg))
        {
            // A single read is not worth saving a register.
            if use.count == 1 and (abi.calleeSaved & ~.used & (1_u32 << reg))
            {
                continue
            }

            var other = .heads[reg]
            while other != NoValue and not .overlaps(ref .intervals[other], ref .intervals[span])
            {
                other = .intervals[other].active
            }

            if other == NoValue
            {
                return reg
            }
        }

        return NoReg
    }

    // Returns the value to read before a loop among those that share a place, which tells the size.
    //
    // The high half of a place only has a meaning when a value of 64 bits is alive there.
    private mtd const loadedAt(body: *const Body, owner, from: u32)->u32
    {
        var result = owner
        var member = owner
        while member != NoValue
        {
            if .isLiveOut(member, from)
            {
                result = member
                if body.values[member].type == .I64
                {
                    break
                }
            }

            member = .intervals[member].member
        }

        return result
    }

    // Returns the widest of the values that share a place.
    private mtd const widestOf(body: *const Body, owner: u32)->u32
    {
        var member = owner
        while member != NoValue
        {
            if body.values[member].type == .I64
            {
                return member
            }

            member = .intervals[member].member
        }

        return owner
    }

    // Returns whether `value` is alive at the end of a block.
    private mtd const isLiveOut(value, block: u32)->bool
    {
        let index = .intervals[value].crossing
        if index == NoValue
        {
            return false
        }

        let group = ref .groups[index / 64]
        return block >= group.first and
               block <= group.last and
               ((.liveOut[group.base + block - group.first] >> (index & 63)) & 1) != 0
    }

    private mtd addTransfers(body: *const Body, use: LoopUse, reg: Reg, first, last: u32)
    {
        var edge = .edgeHead[first]
        while edge != NoValue and .isInUse(use.value, body.blocks[first].first * 4)
        {
            if .edges[edge].from < first
            {
                .addTransfer(.edges[edge].from, .loadedAt(body, use.value, .edges[edge].from), reg, true)
            }

            edge = .edges[edge].next
        }

        let stored = .widestOf(body, use.value)
        for i in first until last + 1 where use.isWritten
        {
            let end = ref body.insts[body.blocks[i].end - 1]
            if end.op != .Jump and end.op != .Branch
            {
                continue
            }

            for target in [end.a, end.op == .Branch ? end.b : end.a]
            {
                if (target < first or target > last) and .isInUse(use.value, body.blocks[target].first * 4)
                {
                    if .comesOnlyFrom(target, first, last)
                    {
                        .addTransfer(target, stored, reg, false)
                    }
                    else if end.op == .Branch or target == end.a
                    {
                        .addExit(i, target, stored, reg)
                    }
                }
            }
        }
    }

    private mtd addExit(block, target, value: u32, reg: Reg)
    {
        // A jump lists its target twice.
        var at = .leavingOf[block]
        while at != NoValue
        {
            if .leavings[at].value == value
            {
                return
            }

            at = .leavings[at].next
        }

        .leavings.add(ExitStore{value, reg, target, .leavingOf[block]})
        .leavingOf[block] = cast(u32, .leavings.count - 1)
    }

    private mtd addTransfer(block, value: u32, reg: Reg, isLoad: bool)
    {
        // Several ways out can lead to one block.
        var at = .transferOf[block]
        while at != NoValue
        {
            if .transfers[at].value == value and
               .transfers[at].reg == reg and
               .transfers[at].isLoad == isLoad
            {
                return
            }

            at = .transfers[at].next
        }

        .transfers.add(Transfer{value, reg, isLoad, .transferOf[block]})
        .transferOf[block] = cast(u32, .transfers.count - 1)
    }
}
