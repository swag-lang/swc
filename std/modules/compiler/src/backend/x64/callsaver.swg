#global internal
#global namespace X64

using Core

// Marks a value that lives in a register that the calls destroy, and has a copy on the stack.
struct CallSaved
{
    type: IrType     // Of the whole register
    reg:  Reg
    home: Place     // Where the copy is
}

// Moves a saved value around a call.
struct CallMove
{
    saved:   u32      // Index in `Allocator.saved`
    at:      u32      // Index of the call
    next:    u32      // Next one of the same call
    isStore: bool     // The copy is not up to date before the call
    isLoad:  bool     // Something reads the register before another call destroys it
}

// Cost of saving a value around a call: a write, a read, and a bit more. A copy that costs nothing in the end counts as two
// accesses to the value, and many instructions read memory for little.
private const CallCost = 2.5_f32

// Registers for the values that live across few calls.
//
// Few registers survive a call, and no vector register does for the programs of Linux. A value that finds
// none of them would stay in memory for its whole life, even when the calls are on a path that is taken
// rarely. Another register is better when the value is used much more often than these calls are made:
// it is then written to the stack before each call and read back after it.
//
// The registers that survive a call are not free either: a function that uses one saves it at its start and reads it
// back at its end. When its values can all live elsewhere for less than that, it is given back.
impl Allocator
{
    // Gives such a register to the spilled values that deserve it.
    internal mtd saveAroundCalls(body: *Body, abi: *const Abi)
        where ends .moveAt
        where ends .moves
        where ends .saved
    {
        const MaxSteps = 20000

        .saved.clear()
        .moves.clear()
        if .clobbers.isEmpty()
        {
            return
        }

        if .spilled.isEmpty()
        {
            .restoreHeads()
            .retries.clear()
        }

        // They are in the order of their weights since the registers were given again.
        var steps = 0_u32
        for retry in .retries where .places[retry.value] == SpillBase
        {
            .trySaving(body, abi, retry.value, ref steps)
            if steps > MaxSteps
            {
                break
            }
        }

        // Some instructions write such registers themselves.
        var written = 0_u32
        for clobber in .clobbers
        {
            written |= clobber.mask
        }

        for reg in abi.intOrder where .used & abi.calleeSaved & ~written & (1_u32 << reg)
        {
            .giveBack(body, abi, reg)
        }

        if .moves.isEmpty()
        {
            return
        }

        .moveAt.clear()
        .moveAt.resize(body.insts.count)
        .moveAt.fill(NoValue)
        for ref move, i in .moves
        {
            move.next        = .moveAt[move.at]
            .moveAt[move.at] = cast(u32, i)
        }
    }

    private mtd trySaving(body: *Body, abi: *const Abi, value: u32, steps: *u32)
    {
        // What a single instruction computes again needs no copy.
        let interval = ref .intervals[value]
        let def      = body.onlyDef(value)
        if interval.cost <= CallCost or
           not interval.isShared and
           def and
           (traits(def.op) & .Address) and
           body.isRecomputable(def)
        {
            return
        }

        var cost = 0_f32
        discard .saveIn(body, abi, value, abi.reserved, interval.cost, ref cost, steps)
    }

    // Moves the values of `reg`, which survives the calls, to other registers when they cost less than saving it.
    private mtd giveBack(body: *Body, abi: *const Abi, reg: Reg)
    {
        const SaveCost  = 2_f32     // A write at the start of the function, a read at its end
        const MaxValues = 8
        const MaxMoves  = 8

        var values: [MaxValues] u32
        var count = 0_u32
        var next  = .heads[reg]
        while next != NoValue
        {
            if count == MaxValues or .intervals[next].saved != NoValue
            {
                return
            }

            values[count] = next
            count         += 1
            next          = .intervals[next].active
        }

        let firstMove  = .moves.count
        let firstSaved = .saved.count
        var cost       = 0_f32
        var steps      = 0_u32
        for i in count
        {
            let value = values[i]
            if .saveIn(body, abi, value, abi.reserved | abi.calleeSaved, SaveCost, ref cost, ref steps) and
               .moves.count - firstMove <= MaxMoves
            {
                continue
            }

            // Every value goes back, the last one first.
            var k = i + 1
            while k
            {
                k -= 1
                let place = .places[values[k]]
                if place != reg
                {
                    .heads[place]      = .intervals[values[k]].active
                    .places[values[k]] = reg
                    .intervals[values[k]].saved = NoValue
                }
            }

            for other, at in values where at < count
            {
                .intervals[other].active = at + 1 < count ? values[at + 1] : NoValue
            }

            .moves.resize(firstMove)
            .saved.resize(firstSaved)
            return
        }

        .heads[reg] = NoValue
        .used       &= ~(1_u32 << reg)
    }

    // Gives `value` a register that is not in `avoided`, and saves it around the calls that destroy it. Returns false when `cost`,
    // to which that adds what it costs, goes past `limit`, or when there is no such register.
    private mtd saveIn(body: *Body, abi: *const Abi, value, avoided: u32, limit: f32, cost: *f32, steps: *u32)->bool
    {
        let interval  = ref .intervals[value]
        let firstMove = cast(u32, .moves.count)
        var forbidden = avoided
        var index     = interval.range
        while index != NoValue
        {
            let range = .ranges[index]
            index = range.next
            var at = .firstClobberFrom(range.from)
            while at < .clobbers.count and .clobbers[at].at < range.end
            {
                let clobber = .clobbers[at]
                at += 1
                deref steps += 1
                let inst = ref body.insts[clobber.at / 4]
                if not isCallOp(inst.op)
                {
                    forbidden |= clobber.mask
                    continue
                }

                deref cost += clobber.cost * CallCost
                if deref cost > limit
                {
                    .moves.resize(firstMove)
                    return false
                }

                .moves.add(CallMove{at: clobber.at / 4, isStore: true, isLoad: true})
            }
        }

        let type = .sharedType(body, value)
        let reg  = .registerFor(type, interval, forbidden, abi)
        if reg == NoReg
        {
            .moves.resize(firstMove)
            return false
        }

        .assign(value, reg)
        if .moves.count == firstMove
        {
            return true
        }

        .trimMoves(body, value, firstMove)
        interval.saved = cast(u32, .saved.count)
        for i in firstMove until cast(u32, .moves.count)
        {
            .moves[i].saved = interval.saved
        }

        .saved.add(CallSaved{type: type, reg: reg})
        return true
    }

    // Returns a type that holds all the values that share the place of `owner`.
    private mtd const sharedType(body: *const Body, owner: u32)->IrType
    {
        var result = body.values[owner].type
        if isInteger(result)
        {
            return .I64
        }

        var member = .intervals[owner].member
        while member != NoValue
        {
            result = sizeLog2(body.values[member].type) > sizeLog2(result) ? body.values[member].type : result
            member = .intervals[member].member
        }

        return result
    }

    // Returns the first clobber at `position` or after it.
    private mtd const firstClobberFrom(position: u32)->u64
    {
        var low  = 0_u64
        var high = .clobbers.count
        while low < high
        {
            let middle = (low + high) / 2
            if .clobbers[middle].at < position
            {
                low = middle + 1
            }
            else
            {
                high = middle
            }
        }

        return low
    }

    private mtd const registerFor(type: IrType, interval: *const Interval, forbidden: u32, abi: *const Abi)->Reg
    {
        // A parameter had better stay where it is.
        let hint = interval.hintReg
        if hint != NoReg and
           not (forbidden & (1_u32 << hint)) and
           .isUsable(hint, interval, abi) and
           .isUnused(hint, interval)
        {
            return hint
        }

        let order: [..] const Reg = isInXmm(type) ? abi.floatOrder : abi.intOrder
        for reg in order where not (forbidden & (1_u32 << reg)) and
                               .isUsable(reg, interval, abi) and
                               .isUnused(reg, interval)
        {
            return reg
        }

        return NoReg
    }

    // Returns whether no value of `reg` is alive together with `interval`, whose ranges are all there.
    private mtd const isUnused(reg: Reg, interval: *const Interval)->bool
    {
        var other = .heads[reg]
        while other != NoValue and not .overlaps(ref .intervals[other], interval)
        {
            other = .intervals[other].active
        }

        return other == NoValue
    }

    // Drops what the calls of a same block need not do when they follow each other.
    private mtd trimMoves(body: *const Body, value, first: u32)
    {
        const MaxDistance = 64_u32

        for i in first + 1 until cast(u32, .moves.count)
        {
            let before = ref .moves[i - 1]
            let after  = ref .moves[i]
            if after.at <= before.at or after.at - before.at > MaxDistance
            {
                continue
            }

            var isRead     = false
            var isWritten  = false
            var isStraight = true
            for k in before.at until after.at
            {
                let inst = ref body.insts[k]
                isStraight = isStraight and
                             inst.op != .Jump and
                             inst.op != .Branch and
                             inst.op != .Nop and
                             inst.op != .Return and
                             inst.op != .Trap
                isWritten = isWritten or inst.dst != NoValue and .ownerOf(inst.dst) == value
                isRead    = isRead or k != before.at and .reads(body, inst, value)
            }

            // The arguments of the second call are read once the values are stored.
            isRead = isRead or .reads(body, ref body.insts[after.at], value)
            if isStraight and not isWritten
            {
                after.isStore = false
                before.isLoad = isRead
            }
        }
    }

    private mtd const reads(body: *const Body, inst: *const Inst, value: u32)->bool
    {
        var uses: UseList
        body.collectUses(inst, ref uses)
        for u in uses.count where .ownerOf(uses.items[u]) == value
        {
            return true
        }

        for a in isCallOp(inst.op) ? cast(u32, inst.imm) : 0_u32 where .ownerOf(body.arguments[inst.b + a]) == value
        {
            return true
        }

        return false
    }
}

#[Swag.Inline]
private func isCallOp(op: IrOp)->bool => op == .Call or op == .CallHost or op == .CallIndirect
