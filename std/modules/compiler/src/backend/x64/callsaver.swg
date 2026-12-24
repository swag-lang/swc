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

// Registers for the values that live across few calls.
//
// Few registers survive a call, and no vector register does for the programs of Linux. A value that finds
// none of them would stay in memory for its whole life, even when the calls are on a path that is taken
// rarely. Another register is better when the value is used much more often than these calls are made:
// it is then written to the stack before each call and read back after it.
impl Allocator
{
    // Gives such a register to the spilled values that deserve it.
    internal mtd saveAroundCalls(body: *Body, abi: *const Abi)
    {
        const MaxSteps = 20000

        .saved.clear()
        .moves.clear()
        if .spilled.isEmpty() or .clobbers.isEmpty()
        {
            return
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
        // A call costs a write and a read, and a bit more: a copy that costs nothing in the end counts as two
        // accesses to the value, and many instructions read memory for little.
        const CallCost = 2.5_f32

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

        let firstMove = cast(u32, .moves.count)
        var calls     = 0_f32
        var forbidden = abi.reserved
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

                calls += clobber.cost
                if calls * CallCost > interval.cost
                {
                    .moves.resize(firstMove)
                    return
                }

                .moves.add(CallMove{at: clobber.at / 4, isStore: true, isLoad: true})
            }
        }

        let type = .sharedType(body, value)
        let reg  = .moves.count == firstMove ? NoReg : .registerFor(type, interval, forbidden, abi)
        if reg == NoReg
        {
            .moves.resize(firstMove)
            return
        }

        .assign(value, reg)
        .trimMoves(body, value, firstMove)
        interval.saved = cast(u32, .saved.count)
        for i in firstMove until cast(u32, .moves.count)
        {
            .moves[i].saved = interval.saved
        }

        .saved.add(CallSaved{type: type, reg: reg})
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
        let order: [..] const Reg = isInXmm(type) ? abi.floatOrder : abi.intOrder
        for reg in order where not (forbidden & (1_u32 << reg)) and .isUsable(reg, interval, abi)
        {
            var other = .heads[reg]
            while other != NoValue and not .overlaps(ref .intervals[other], interval)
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
