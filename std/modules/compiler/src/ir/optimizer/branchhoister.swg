#global internal

using Core

// Computes before a branch what both of its sides start by computing.
//
// ```text
// if op < 3:                              t = [home(key)]
//     x = [home(key)]                     if op < 3:
//     ...                                     x = t
// else:                                       ...
//     y = [home(key)]                     else:
//     ...                                     y = t
// ```
//
// The code is shorter, and a load that takes a long time no longer waits for a branch that the processor did not guess.
//
// A load only moves when nothing writes in memory before it on its side. Nothing else changes: each side always did
// this work. It runs after [[Compiler.WorkSinker]], which can leave the same work in each side of a branch.
struct BranchHoister
{
    private
    {
        entries:  Array!{u32}            // Number of blocks that go to each block
        shared:   Array!{SharedWork}     // What the sides of the branch compute, once for each operation
        states:   Array!{SideValue}      // What each value holds in the side being read
        side:     u32                    // Number of the side being read
        added:    Array!{IrInst}         // New instructions
        next:     Array!{u32}            // New one that follows each new one, in its block
        firstNew: Array!{u32}            // First new one at the end of each block, or `NoValue`
        lastNew:  Array!{u32}
        code:     Array!{IrInst}
    }
}

// Holds an operation whose operands are values of the block before the branch, or other operations of the list.
private struct SharedWork
{
    inst:     IrInst     // The first one that was found
    a, b:     WorkOperand
    places:   [2] u32     // Where each side computes it first, or `NoValue`
    isNeeded: bool
    result:   u32     // Value that holds it, once it is before the branch
}

private struct WorkOperand
{
    index:  u32     // A value, or an operation of the list
    isWork: bool
}

private struct SideValue
{
    side: u32     // Last side that wrote the value
    work: u32 = NoValue     // Operation that it holds, or `NoValue` for something else
}

private const MaxRead   = 32_u32     // Instructions that are read in each side
private const MaxShared = 32_u64

impl BranchHoister
{
    // Changes the function, and tells whether something moved.
    mtd run(function: *IrFunction)->bool
        where .code keeps function
        where function.code keeps me
        where ends .added
        where ends .code
        where ends .next
        where ends .shared
        where ends function.values
    {
        .countEntries(function)
        reset(ref .states, function.values.count, SideValue{})
        reset(ref .firstNew, function.blocks.count, NoValue)
        reset(ref .lastNew, function.blocks.count, NoValue)
        .added.clear()
        .next.clear()
        .side = 0

        // What comes before a branch can come before an earlier one too.
        var left = cast(u32, function.blocks.count)
        while left > 0
        {
            left -= 1
            let last = terminatorOf(function, left)
            if last.op == .Branch and
               last.a != last.b and
               .entries[last.a] == 1 and
               .entries[last.b] == 1 and
               last.a != left and
               last.b != left
            {
                .share(function, left, last.a, last.b)
            }
        }

        if .added.isEmpty()
        {
            return false
        }

        .rebuild(function)
        return true
    }
}

private impl BranchHoister
{
    func terminatorOf(function: *const IrFunction, block: u32)->IrInst
    {
        let range = function.blocks[block]
        return function.code[range.first + range.count - 1]
    }

    // The first block has one more entry: the function starts there.
    mtd countEntries(function: *const IrFunction)
    {
        reset(ref .entries, function.blocks.count, 0_u32)
        .entries[0] = 1
        for i in cast(u32, function.blocks.count)
        {
            let last = terminatorOf(function, i)
            if last.op == .Jump or last.op == .Branch
            {
                .entries[last.a] += 1
                if last.op == .Branch
                {
                    .entries[last.b] += 1
                }
            }
        }
    }

    // Moves to the end of `block` what its two sides share.
    mtd share(function: *IrFunction, block, one, other: u32)
    {
        .shared.clear()
        .readSide(function, one, 0)
        if .shared.isEmpty()
        {
            return
        }

        .readSide(function, other, 1)

        // A constant or an address only comes with the work that reads it.
        var isWorth = false
        var at      = .shared.count
        while at > 0
        {
            at -= 1
            let work = .shared.opIndexPtr(at)
            if work.places[0] == NoValue or work.places[1] == NoValue
            {
                work.isNeeded = false
                continue
            }

            if not work.isNeeded and not isWork(work.inst.op)
            {
                continue
            }

            work.isNeeded = true
            isWorth       = true
            if work.a.isWork
            {
                .shared[work.a.index].isNeeded = true
            }

            if work.b.isWork
            {
                .shared[work.b.index].isNeeded = true
            }
        }

        if not isWorth
        {
            return
        }

        for ref work in .shared where work.isNeeded
        {
            var inst = work.inst
            if traitsOf(inst.op) & .ReadsA
            {
                inst.a = .valueOf(work.a)
            }

            if traitsOf(inst.op) & .ReadsB
            {
                inst.b = .valueOf(work.b)
            }

            work.result = function.addValue(function.values[inst.dst])
            inst.dst    = work.result
            .append(block, inst)
            for place in work.places
            {
                let moved = .instAt(function, place)
                deref moved = IrInst{op: .Copy, type: function.values[work.result], dst: moved.dst, a: work.result, b: NoValue, position: moved.position}
            }
        }

        .states.resize(function.values.count)
    }

    mtd const valueOf(operand: WorkOperand)->u32 => operand.isWork ? .shared[operand.index].result : operand.index

    // Reads the first instructions of `block`, and lists those that could come before it.
    mtd readSide(function: *IrFunction, block, index: u32)
    {
        .side += 1
        let range   = function.blocks[block]
        var at      = range.first
        var isClear = true
        var isEnd   = false
        for _ in MaxRead
        {
            // The new instructions of the block come before its last one.
            if not isEnd and at == range.first + range.count - 1
            {
                isEnd = true
                at    = .firstNew[block] == NoValue ? NoValue : cast(u32, function.code.count) + .firstNew[block]
            }

            if at == NoValue
            {
                return
            }

            let inst = .instAt(function, at)
            let kind = traitsOf(inst.op)
            if writesValue(inst)
            {
                let work = .workOf(function, inst, at, index, isClear)
                .states[inst.dst] = SideValue{.side, work}
            }

            isClear = isClear and not (kind & .Effect)
            if isEnd
            {
                let after = .next[at - cast(u32, function.code.count)]
                at = after == NoValue ? NoValue : cast(u32, function.code.count) + after
            }
            else
            {
                at += 1
            }
        }
    }

    // Returns the operation of the list that `inst` computes, or `NoValue` when it must stay.
    mtd workOf(function: *const IrFunction, inst: *const IrInst, at, index: u32, isClear: bool)->u32
    {
        if inst.op == .Copy
        {
            return .states[inst.a].side == .side ? .states[inst.a].work : NoValue
        }

        if not canMove(inst.op) or (inst.op == .Load and not isClear)
        {
            return NoValue
        }

        let kind = traitsOf(inst.op)
        // What is not a value counts too, such as the slot of an address.
        var a = WorkOperand{inst.a, false}
        var b = WorkOperand{inst.b, false}
        if kind & .ReadsA and not .findOperand(inst.a, ref a)
        {
            return NoValue
        }

        if kind & .ReadsB and not .findOperand(inst.b, ref b)
        {
            return NoValue
        }

        for ref work, i in .shared where work.inst.op == inst.op and
                                         work.inst.type == inst.type and
                                         work.inst.imm == inst.imm and
                                         function.values[work.inst.dst] == function.values[inst.dst]
        {
            if work.inst.detail == inst.detail and
               work.a.index == a.index and
               work.a.isWork == a.isWork and
               work.b.index == b.index and
               work.b.isWork == b.isWork
            {
                if work.places[index] == NoValue
                {
                    work.places[index] = at
                }

                return cast(u32, i)
            }
        }

        // The second side only looks for what the first one computes.
        if index or .shared.count == MaxShared
        {
            return NoValue
        }

        .shared.add(SharedWork{inst: deref inst, a: a, b: b, places: [at, NoValue], result: NoValue})
        return cast(u32, .shared.count - 1)
    }

    mtd findOperand(value: u32, operand: *WorkOperand)->bool
    {
        let state = .states[value]
        if state.side != .side
        {
            deref operand = WorkOperand{value, false}
            return true
        }

        deref operand = WorkOperand{state.work, true}
        return state.work != NoValue
    }

    // Tells whether an operation always gives the same result from the same operands, and stops nothing.
    func canMove(op: IrOp)->bool
    {
        let kind = traitsOf(op)
        return kind & .Writes and
               op != .LoadThread and
               not (kind & (.ReadsImm | .ReadsDst | .ReadsList | .Effect | .Divides | .Compares)) and
               (op == .Load or not (kind & .LoadsMemory))
    }

    // Tells whether an operation is worth moving for itself.
    func isWork(op: IrOp)->bool
    {
        switch op
        {
        case .Const, .SlotAddress, .GlobalAddress, .FuncAddress, .HostAddress: return false
        case .ExtendS, .ExtendU, .Truncate, .BitCast: return false
        default: return true
        }
    }

    mtd instAt(function: *IrFunction, at: u32)->*IrInst
    {
        let count = cast(u32, function.code.count)
        return at < count ? function.code.opIndexPtr(at) : .added.opIndexPtr(at - count)
    }

    mtd append(block: u32, inst: IrInst)
    {
        let at = cast(u32, .added.count)
        .added.add(inst)
        .next.add(NoValue)
        if .lastNew[block] == NoValue
        {
            .firstNew[block] = at
        }
        else
        {
            .next[.lastNew[block]] = at
        }

        .lastNew[block] = at
    }

    mtd rebuild(function: *IrFunction)
    {
        .code.clear()
        for ref block, i in function.blocks
        {
            let first = cast(u32, .code.count)
            .code.add(function.code[block.first until block.first + block.count])
            let last = .code.popBack()
            var at   = .firstNew[i]
            while at != NoValue
            {
                .code.add(.added[at])
                at = .next[at]
            }

            .code.add(last)
            deref block = IrBlock{first, cast(u32, .code.count) - first}
        }

        swap(ref function.code, ref .code)
    }
}
