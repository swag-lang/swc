#global internal

using Core

// Gives vectors of two numbers to a block that does the same work on neighboring places in memory.
//
// ```text
// dx = a.x - b.x                          d  = [a.x, a.y] - [b.x, b.y]
// dy = a.y - b.y                          dx = d[0], dy = d[1]
// n  = f(dx, dy)                          n  = f(dx, dy)
// v.x += dx * n                           [v.x, v.y] += d * [n, n]
// v.y += dy * n
// ```
//
// It starts from the stores of neighbors, and follows what they store as long as both come from the same operation.
// The twins that use each other are kept or left together, as only the whole tells what they bring: the numbers that
// the rest of the code also reads must be taken out of the vectors, and the ones that it computes put in them.
//
// Both do their work at the same time, so a part of the block without calls is written again in another order. An
// instruction still comes after what it reads, and after each access that can touch the same bytes.
//
// Every number gets the same operations in the same order, so no result changes.
struct TwinPacker
{
    private
    {
        reads:   Array!{u32}     // Number of reads of each value
        writes:  Array!{u32}     // Number of instructions that write it
        homes:   Array!{u32}     // The one of the part, when it is the only one and comes before the reads, or `NoValue`
        touches: Array!{u32}     // Last one of the part that accesses a value without home
        used:    Array!{u32}     // Reads of each value that a vector does
        first:   u32             // The part
        count:   u32
        steps:   Array!{TwinStep}     // Its instructions
        needs:   Array!{u32}          // What each one must come after
        access:  Array!{u32}          // Those that access memory
        twins:   Array!{Twins}
        open:    Array!{u32}          // Twins that are being placed
        packs:   Array!{TwinPack}     // Vectors made of two values
        code:    Array!{IrInst}
    }
}

private enum StepState: u8
{
    Waiting
    Open
    Placed
}

private struct TwinStep
{
    twins:     u32 = NoValue     // Those it belongs to
    firstNeed: u32
    needCount: u32
    state:     StepState
}

private struct Twins
{
    steps:     [2] u32
    isCrossed: bool     // The first two operands of the second one are exchanged
    isLeft:    bool     // The two instructions stay apart
    group:     u32      // One of the twins it is linked to, or itself
    gain:      s32      // For the first one of a group
    vector:    u32 = NoValue
}

private struct TwinPack
{
    values: [2] u32
    vector: u32
}

private const MinPart     = 12_u32     // Instructions of a part that is worth a look
private const MaxPart     = 4096_u32
private const MaxAccesses = 384_u64     // Each one is compared with the others
private const MaxTries    = 16
private const LaneSize    = 8_u64

impl TwinPacker
{
    // Changes the blocks that can be, and tells whether there was one.
    mtd run(function: *IrFunction)->bool
    {
        if not hasWork(function)
        {
            return false
        }

        .count(function)
        .code.clear()
        .code.reserve(function.code.count + function.code.count / 2)
        var isChanged = false
        for number in cast(u32, function.blocks.count)
        {
            let block = function.blocks[number]
            let first = cast(u32, .code.count)
            let end   = block.first + block.count
            let last  = function.terminatorOf(number)
            let loops = last.op == .Branch and (last.a == number or last.b == number)
            var at    = block.first
            while at < end
            {
                .findPart(function, at, end)
                let next = .first + .count
                if .count >= MinPart and .findTwins(function, loops and at == block.first and next + 1 == end)
                {
                    .writePart(function)
                    isChanged = true
                }
                else
                {
                    .code.add(function.code.toSlice()[.first until next])
                }

                // The one that ends the part stays there.
                if next < end
                {
                    .code.add(function.code[next])
                }

                at = next + 1
            }

            function.blocks[number] = IrBlock{first, cast(u32, .code.count) - first}
        }

        if isChanged
        {
            swap(ref function.code, ref .code)
        }

        return isChanged
    }

    private mtd count(function: *IrFunction)
    {
        reset(ref .homes, function.values.count, NoValue)
        reset(ref .touches, function.values.count, NoValue)
        reset(ref .used, function.values.count, 0_u32)
        reset(ref .reads, function.values.count, 0_u32)
        reset(ref .writes, function.values.count, 0_u32)
        for i in function.paramCount
        {
            .writes[i] = 1
        }

        for ref inst in function.code
        {
            visitReads(function, inst)
            {
                .reads[deref operand] += 1
            }

            if writesValue(inst)
            {
                .writes[inst.dst] += 1
            }
        }
    }
}

// Tells whether a block stores several numbers.
private func hasWork(function: *IrFunction)->bool
{
    for ref block in function.blocks where block.count >= MinPart
    {
        var stores = 0_u32
        for ref inst in function.code[block.first until block.first + block.count]
        {
            stores += inst.op == .Store and inst.type == .F64 ? 1 : 0
            if stores == 2
            {
                return true
            }
        }
    }

    return false
}

// Tells whether nothing can move over `inst`.
private func isFixed(inst: *const IrInst)->bool
{
    if inst.op == .Load or inst.op == .Store
    {
        return false
    }

    return traitsOf(inst.op) & (.Effect | .LoadsMemory | .Divides) != .Zero
}

// What must come before each instruction.
private impl TwinPacker
{
    // Takes the instructions from `at` on until one that does not move.
    mtd findPart(function: *IrFunction, at, end: u32)
    {
        .first = at
        .count = 0
        var accesses = 0_u64
        var next     = at
        while next < end and
              .count < MaxPart and
              accesses < MaxAccesses and
              not isFixed(ref function.code[next])
        {
            let op = function.code[next].op
            accesses += op == .Load or op == .Store ? 1 : 0
            .count   += 1
            next     += 1
        }
    }

    // Finds where the values are computed, and what each instruction needs.
    mtd readPart(function: *IrFunction)
    {
        reset(ref .steps, .count, TwinStep{})
        .needs.clear()
        .access.clear()
        .twins.clear()
        .packs.clear()
        for k in .count
        {
            let inst = ref function.code[.first + k]
            if writesValue(inst) and .writes[inst.dst] == 1
            {
                .homes[inst.dst] = k
            }
        }

        // A value that is read before it is written there comes from another turn of a loop.
        for k in .count
        {
            visitReads(function, ref function.code[.first + k])
            {
                let value = deref operand
                .used[value]    = 0
                .touches[value] = NoValue
                if .homes[value] != NoValue and .homes[value] >= k
                {
                    .homes[value]  = NoValue
                    .writes[value] = 2
                }
            }

            let dst = function.code[.first + k].dst
            if dst != NoValue
            {
                .touches[dst] = NoValue
            }
        }

        for k in .count
        {
            let step = ref .steps[k]
            let inst = ref function.code[.first + k]
            step.firstNeed = cast(u32, .needs.count)
            visitReads(function, inst)
            {
                .touch(deref operand, k)
            }

            if writesValue(inst)
            {
                .touch(inst.dst, k)
            }

            if inst.op == .Load or inst.op == .Store
            {
                for other in .access where .isAfter(function, k, other)
                {
                    .needs.add(other)
                }

                .access.add(k)
            }

            step.needCount = cast(u32, .needs.count) - step.firstNeed
        }
    }

    // Notes that instruction `k` accesses `value`. The accesses of one that changes keep their order.
    mtd touch(value, k: u32)
    {
        let home = .homes[value]
        if home != NoValue
        {
            if home != k
            {
                .needs.add(home)
            }

            return
        }

        if .writes[value] > 1
        {
            if .touches[value] != NoValue and .touches[value] != k
            {
                .needs.add(.touches[value])
            }

            .touches[value] = k
        }
    }

    // Tells whether access `k` must stay after access `other`.
    mtd isAfter(function: *IrFunction, k, other: u32)->bool
    {
        let a = ref function.code[.first + k]
        let b = ref function.code[.first + other]
        return (a.op == .Store or b.op == .Store) and not .areApart(function, a, b)
    }

    // Tells whether two accesses are known not to share a byte.
    mtd areApart(function: *IrFunction, a, b: *const IrInst)->bool
    {
        if a.a == b.a
        {
            return .writes[a.a] == 1 and areFar(a.imm, sizeOf(a.type), b.imm, sizeOf(b.type))
        }

        let one   = .objectOf(function, a.a)
        let other = .objectOf(function, b.a)
        if one == null or other == null
        {
            return false
        }

        if one.op != other.op or (one.op == .SlotAddress and one.a != other.a)
        {
            return true
        }

        return areFar(one.imm + #wrap a.imm, sizeOf(a.type), other.imm + #wrap b.imm, sizeOf(b.type))
    }

    // Returns the instruction of the part that gives the address `value` of a variable.
    mtd objectOf(function: *IrFunction, value: u32)->maybe *const IrInst
    {
        if .homes[value] == NoValue
        {
            return null
        }

        let inst = ref function.code[.first + .homes[value]]
        return inst.op == .SlotAddress or inst.op == .GlobalAddress ? inst : null
    }
}

// The choice of the twins.
private impl TwinPacker
{
    // Finds the twins of the part that make it faster, and tells whether there are some.
    mtd findTwins(function: *IrFunction, isLoop: bool)->bool
    {
        var stores = 0_u32
        for k in .count
        {
            let inst = ref function.code[.first + k]
            stores += inst.op == .Store and inst.type == .F64 ? 1 : 0
        }

        if stores < 2
        {
            return false
        }

        .readPart(function)

        // The number before comes last: it is often the one of the next group.
        for isAfter in [true, false]
        {
            for k in .access
            {
                let inst = ref function.code[.first + k]
                if inst.op == .Store and inst.type == .F64 and .steps[k].twins == NoValue
                {
                    .pairStore(function, k, isAfter)
                }
            }
        }

        if .twins.count
        {
            .pairProducts(function)
        }

        let isFound = .twins.count != 0 and
                      .breakCycles(function) and
                      .leaveLosses(function) and
                      (not isLoop or not .hasWholePairs(function))
        for k in .count
        {
            let dst = function.code[.first + k].dst
            if dst != NoValue and not isFound
            {
                .homes[dst] = NoValue
            }
        }

        return isFound
    }

    // When the two fields follow the same operations throughout the loop, let the backend
    // process several pairs at once. A vector of two here would prevent loop vectorization.
    mtd hasWholePairs(function: *IrFunction)->bool
    {
        for k in .access where .steps[k].twins == NoValue
        {
            return false
        }

        for ref pair, i in .twins
        {
            if pair.isLeft or pair.isCrossed
            {
                return false
            }

            for k in pair.steps
            {
                let inst = ref function.code[.first + k]
                if inst.op != .Store and .reads[inst.dst] != .used[inst.dst]
                {
                    return false
                }
            }

            for k in 3_u32
            {
                let lanes = .operandOf(function, cast(u32, i), k)
                if lanes[0] != lanes[1] and .sourceOf(lanes) == NoValue
                {
                    return false
                }
            }
        }

        return true
    }

    // A sum of two products can use both lanes already computed for
    // other users. Take the lanes out after the multiplication instead.
    mtd pairProducts(function: *IrFunction)
    {
        for k in .count
        {
            let sum = ref function.code[.first + k]
            if sum.op != .AddF or sum.type != .F64
            {
                continue
            }

            let one   = .homes[sum.a]
            let other = .homes[sum.b]
            if one == NoValue or
               other == NoValue or
               .steps[one].twins != NoValue or
               .steps[other].twins != NoValue
            {
                continue
            }

            let a = ref function.code[.first + one]
            let b = ref function.code[.first + other]
            if a.op == .MulF and
               b.op == .MulF and
               .sourceOf([a.a, b.a]) != NoValue and
               .sourceOf([a.b, b.b]) != NoValue
            {
                discard .pair(function, one, other)
            }
        }
    }

    // Finds the next store that writes the number after the one of store `k`, or before.
    mtd pairStore(function: *IrFunction, k: u32, isAfter: bool)
    {
        const MaxDistance = 96_u32
        let inst = ref function.code[.first + k]
        for next in .access where next > k and next < k + MaxDistance and .steps[next].twins == NoValue
        {
            let other = ref function.code[.first + next]
            if other.op != .Store or other.type != inst.type or other.a != inst.a
            {
                continue
            }

            if (isAfter ? other.imm - #wrap inst.imm : inst.imm - #wrap other.imm) == LaneSize
            {
                discard isAfter ? .pair(function, k, next) : .pair(function, next, k)
                return
            }
        }
    }

    // Makes twins of two instructions that do the same, and of what they read. Returns them, or `NoValue`.
    mtd pair(function: *IrFunction, one, other: u32)->u32
    {
        let old = .steps[one].twins
        if old != NoValue or .steps[other].twins != NoValue
        {
            return old == .steps[other].twins and .twins[old].steps[0] == one ? old : NoValue
        }

        let a = ref function.code[.first + one]
        let b = ref function.code[.first + other]
        if one == other or a.op != b.op or a.type != .F64 or b.type != .F64 or a.detail != b.detail
        {
            return NoValue
        }

        let isMemory = a.op == .Load or a.op == .Store
        if not isMemory and not isTwinWork(a.op)
        {
            return NoValue
        }

        if isMemory and (a.a != b.a or .writes[a.a] != 1 or b.imm != a.imm + #wrap LaneSize)
        {
            return NoValue
        }

        if a.op != .Store and (.homes[a.dst] != one or .homes[b.dst] != other)
        {
            return NoValue
        }

        if a.op >= .AddF and a.op <= .DivF and a.imm != b.imm
        {
            return NoValue
        }

        let twins = cast(u32, .twins.count)
        .twins.add(Twins{steps: [one, other], group: twins})
        .steps[one].twins   = twins
        .steps[other].twins = twins
        if a.op == .AddF or a.op == .MulF or a.op == .MulAddF
        {
            let straight = .likeness(function, a.a, b.a) + .likeness(function, a.b, b.b)
            let crossed  = .likeness(function, a.a, b.b) + .likeness(function, a.b, b.a)
            .twins[twins].isCrossed = crossed > straight
        }

        for i in 3_u32
        {
            let lanes = .operandOf(function, twins, i)
            if lanes[0] == lanes[1]
            {
                continue
            }

            let homeA = .homes[lanes[0]]
            let homeB = .homes[lanes[1]]
            if homeA != NoValue and homeB != NoValue
            {
                let source = .pair(function, homeA, homeB)
                if source != NoValue
                {
                    .twins[.groupOf(source)].group = .groupOf(twins)
                }
            }
        }

        return twins
    }

    // Returns the values of operand `i` of `twins`, or twice `NoValue` when it has none.
    mtd operandOf(function: *IrFunction, twins, i: u32)->[2] u32
    {
        let pair = ref .twins[twins]
        let a    = ref function.code[.first + pair.steps[0]]
        let b    = ref function.code[.first + pair.steps[1]]
        let has  = traitsOf(a.op)
        if a.op == .Load or
           (a.op == .Store and i != 1) or
           (i == 1 and not (has & .ReadsB)) or
           (i == 2 and not (has & .ReadsImm))
        {
            return [NoValue, NoValue]
        }

        switch i
        {
        case 0:  return [a.a, pair.isCrossed ? b.b : b.a]
        case 1:  return [a.b, pair.isCrossed ? b.a : b.b]
        default: return [cast(u32, a.imm), cast(u32, b.imm)]
        }
    }

    // Tells how well two values go together.
    mtd likeness(function: *IrFunction, a, b: u32)->u32
    {
        if a == b
        {
            return 3
        }

        let homeA = .homes[a]
        let homeB = .homes[b]
        if homeA == NoValue or homeB == NoValue
        {
            return 0
        }

        let old = .steps[homeA].twins
        if old != NoValue and old == .steps[homeB].twins
        {
            return .twins[old].steps[0] == homeA ? 4 : 0
        }

        let one   = ref function.code[.first + homeA]
        let other = ref function.code[.first + homeB]
        if one.op != other.op
        {
            return 0
        }

        if one.op == .Load
        {
            return one.a == other.a and (one.imm == other.imm or other.imm == one.imm + #wrap LaneSize) ? 3 : 0
        }

        return 2
    }

    mtd groupOf(twins: u32)->u32
    {
        var group = twins
        while .twins[group].group != group
        {
            group = .twins[group].group
        }

        return group
    }

    // Returns the twins that compute both values in this order, or `NoValue`.
    mtd sourceOf(lanes: [2] u32)->u32
    {
        let home = .homes[lanes[0]]
        let next = .homes[lanes[1]]
        if home == NoValue or next == NoValue or .steps[home].twins == NoValue
        {
            return NoValue
        }

        let twins = .steps[home].twins
        return .twins[twins].steps[0] == home and .twins[twins].steps[1] == next ? twins : NoValue
    }

    // Tells whether both values are the same number, which two instructions load.
    mtd isSameLoad(function: *IrFunction, lanes: [2] u32)->bool
    {
        let home = .homes[lanes[0]]
        let next = .homes[lanes[1]]
        if home == NoValue or next == NoValue
        {
            return false
        }

        let a = ref function.code[.first + home]
        let b = ref function.code[.first + next]
        if a.op != .Load or
           b.op != .Load or
           a.type != b.type or
           a.a != b.a or
           a.imm != b.imm or
           .writes[a.a] != 1
        {
            return false
        }

        // A store in between can change it.
        let step = .steps[Swag.max(home, next)]
        for need in .needs.toSlice()[step.firstNeed until step.firstNeed + step.needCount] where need > Swag.min(home, next)
        {
            return false
        }

        return true
    }

    // Leaves apart the twins that cannot do their work at the same time.
    mtd breakCycles(function: *IrFunction)->bool
    {
        for _ in MaxTries
        {
            if .placeAll(function, isWriting: false)
            {
                return true
            }

            let last  = .open.back()
            let twins = ref .twins[last]
            twins.isLeft = true
            .steps[twins.steps[0]].twins = NoValue
            .steps[twins.steps[1]].twins = NoValue
        }

        return false
    }

    // Leaves apart the groups that do not make the code faster, and tells whether others stay.
    mtd leaveLosses(function: *IrFunction)->bool
    {
        const MinGain = 4_s32
        for ref twins, i in .twins where not twins.isLeft
        {
            let gain = .gainOf(function, cast(u32, i))
            .twins[.groupOf(cast(u32, i))].gain += gain
        }

        // The rest of the code reads the second lanes one by one.
        for ref twins, i in .twins where not twins.isLeft
        {
            let inst = ref function.code[.first + twins.steps[1]]
            if inst.op != .Store and .reads[inst.dst] > .used[inst.dst]
            {
                .twins[.groupOf(cast(u32, i))].gain -= 1
            }
        }

        var isFound = false
        for i in cast(u32, .twins.count)
        {
            let twins = ref .twins[i]
            if twins.isLeft
            {
                continue
            }

            if .twins[.groupOf(i)].gain >= MinGain
            {
                isFound = true
                continue
            }

            twins.isLeft = true
            .steps[twins.steps[0]].twins = NoValue
            .steps[twins.steps[1]].twins = NoValue
        }

        .packs.clear()
        return isFound
    }

    // Returns the instructions that `twins` saves, without those that bring its operands together.
    mtd gainOf(function: *IrFunction, twins: u32)->s32
    {
        const Wait = 6_s32

        let pair = .twins[twins]
        let inst = ref function.code[.first + pair.steps[0]]
        var gain = 1_s32
        switch inst.op
        {
        case .DivF, .SqrtF:
            gain = 3

        case .NegF:
            gain = 0     // Part of the operation that reads it

        case .Load:
            gain = .waitsForStore(function, pair) ? -Wait : 1_s32

        default:
            break
        }

        for i in 3_u32
        {
            let lanes = .operandOf(function, twins, i)
            if lanes[0] == NoValue
            {
                continue
            }

            if .sourceOf(lanes) != NoValue
            {
                .used[lanes[0]] += 1
                .used[lanes[1]] += 1
            }
            else if .findPack(lanes) == NoValue
            {
                gain -= 1
                .packs.add(TwinPack{lanes, 0})
            }
        }

        return gain
    }

    // Tells whether a store writes a part of what `pair` loads. The processor then waits until it is in the cache.
    mtd waitsForStore(function: *IrFunction, pair: Twins)->bool
    {
        let load = ref function.code[.first + pair.steps[0]]
        for k in .access
        {
            let store = ref function.code[.first + k]
            if k > pair.steps[1] or store.op != .Store or store.type == .V128 or store.a != load.a
            {
                continue
            }

            if areFar(store.imm, sizeOf(store.type), load.imm, 2 * LaneSize)
            {
                continue
            }

            let twins = .steps[k].twins
            if twins == NoValue or function.code[.first + .twins[twins].steps[0]].imm != load.imm
            {
                return true
            }
        }

        return false
    }

    mtd findPack(lanes: [2] u32)->u32
    {
        for ref pack in .packs where pack.values[0] == lanes[0] and pack.values[1] == lanes[1]
        {
            return pack.vector
        }

        return NoValue
    }
}

private func isTwinWork(op: IrOp)->bool
{
    switch op
    {
    case .AddF, .SubF, .MulF, .DivF, .NegF, .SqrtF, .MulAddF: return true
    default: return false
    }
}

// The new code.
private impl TwinPacker
{
    mtd writePart(function: *IrFunction)
    {
        discard .placeAll(function, isWriting: true)
        for k in .count
        {
            let dst = function.code[.first + k].dst
            if dst != NoValue
            {
                .homes[dst] = NoValue
            }
        }
    }

    // Puts each instruction after what it needs. Returns false when twins need each other: the last ones that
    // are open are some of them.
    mtd placeAll(function: *IrFunction, isWriting: bool)->bool
    {
        .open.clear()
        for ref step in .steps
        {
            step.state = .Waiting
        }

        for k in .count where not .place(function, k, isWriting)
        {
            return false
        }

        return true
    }

    mtd place(function: *IrFunction, k: u32, isWriting: bool)->bool
    {
        if .steps[k].state != .Waiting
        {
            return .steps[k].state == .Placed
        }

        let number         = .steps[k].twins
        var lanes: [2] u32 = [k, k]
        if number != NoValue
        {
            lanes = .twins[number].steps
            .open.add(number)
        }

        .steps[lanes[0]].state = .Open
        .steps[lanes[1]].state = .Open
        for i in number != NoValue ? 2 : 1
        {
            let step = .steps[lanes[i]]
            for at in step.firstNeed until step.firstNeed + step.needCount
            {
                if not .place(function, .needs[at], isWriting)
                {
                    return false
                }
            }
        }

        .steps[lanes[0]].state = .Placed
        .steps[lanes[1]].state = .Placed
        if number != NoValue
        {
            .open.removeBack()
        }

        if isWriting
        {
            if number != NoValue
            {
                .writeTwins(function, number)
            }
            else
            {
                .code.add(function.code[.first + k])
            }
        }

        return true
    }

    mtd writeTwins(function: *IrFunction, number: u32)
    {
        let twins = .twins[number]
        let inst  = function.code[.first + twins.steps[0]]
        let other = function.code[.first + twins.steps[1]]
        var next  = IrInst{op: .Packed, type: .V128, dst: NoValue, position: inst.position}
        if inst.op == .Load or inst.op == .Store
        {
            next      = inst
            next.type = .V128
            if inst.op == .Store
            {
                next.b = .vectorOf(function, .operandOf(function, number, 1), inst.position)
                .code.add(next)
                return
            }
        }
        else if inst.op == .MulAddF
        {
            // The operation changes its first factor into the sum.
            var isNegated = false
            let a         = .factorOf(function, number, 0, ref isNegated)
            next.a      = .factorOf(function, number, 1, ref isNegated)
            next.b      = .vectorOf(function, .operandOf(function, number, 2), inst.position)
            next.imm    = a
            next.detail = packedDetail(.MulAdd, .F64, false, isNegated ? NegatedProduct : 0)
        }
        else
        {
            next.a   = .vectorOf(function, .operandOf(function, number, 0), inst.position)
            next.b   = next.a
            next.imm = next.a
            if traitsOf(inst.op) & .ReadsB
            {
                next.b = .vectorOf(function, .operandOf(function, number, 1), inst.position)
            }

            switch inst.op
            {
            case .AddF:
                next.detail = packedDetail(.Add, .F64, false)

            case .SubF:
                next.detail = packedDetail(.Sub, .F64, false)

            case .MulF:
                next.detail = packedDetail(.Mul, .F64, false)

            case .DivF:
                next.detail = packedDetail(.Div, .F64, false)

            case .SqrtF:
                next.detail = packedDetail(.Sqrt, .F64, false)

            default:
                next.b      = .emit(function, IrInst{op: .Const, type: .V128, dst: NoValue, imm: 1_u64 << 63, position: inst.position})
                next.detail = packedDetail(.Xor, .I64, false)
            }
        }

        let vector = .emit(function, next)
        .twins[number].vector = vector

        // The high lane needs a shuffle. Read it first, so that the
        // low lane can keep the register of the vector.
        for dst, k in [other.dst, inst.dst]
        {
            let detail = packedDetail(.Extract, .F64, false, cast(u8, 1 - k))
            .code.add(IrInst{op: .Packed, type: .F64, dst: dst, a: vector, b: vector, imm: vector, detail: detail, position: inst.position})
        }
    }

    // Returns a factor of a product, or its opposite when nothing else needs the sign to change.
    mtd factorOf(function: *IrFunction, number, i: u32, isNegated: *bool)->u32
    {
        let lanes  = .operandOf(function, number, i)
        let source = .sourceOf(lanes)
        let at     = function.code[.first + .twins[number].steps[0]].position
        if source != NoValue and function.code[.first + .twins[source].steps[0]].op == .NegF
        {
            deref isNegated = not deref isNegated
            return .vectorOf(function, .operandOf(function, source, 0), at)
        }

        return .vectorOf(function, lanes, at)
    }

    // Returns a vector with both values.
    mtd vectorOf(function: *IrFunction, lanes: [2] u32, position: u32)->u32
    {
        let source = .sourceOf(lanes)
        if source != NoValue
        {
            return .twins[source].vector
        }

        let old = .findPack(lanes)
        if old != NoValue
        {
            return old
        }

        let a      = lanes[0]
        let b      = lanes[1]
        var vector = .emit(function, IrInst{op: .Packed, type: .V128, dst: NoValue, a: a, b: a, imm: a, detail: packedDetail(.Splat, .F64, false), position: position})
        if a != b and not .isSameLoad(function, lanes)
        {
            vector = .emit(function, IrInst{op: .Packed, type: .V128, dst: NoValue, a: vector, b: b, imm: vector, detail: packedDetail(.Insert, .F64, false, 1), position: position})
        }

        // A value that changes gives another vector later.
        if .writes[a] == 1 and .writes[b] == 1
        {
            .packs.add(TwinPack{lanes, vector})
        }

        return vector
    }

    // Adds an instruction that computes a new value.
    mtd emit(function: *IrFunction, inst: IrInst)->u32
    {
        let value = function.addValue(inst.type)
        .code.add(inst)
        .code.backPtr().dst = value
        return value
    }
}
