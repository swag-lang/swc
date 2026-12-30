#global public

using Core

// Gives the same place in the frame to the stack variables that never hold something at the same time.
//
// The copy of a function in its caller brings its variables, so a long function has many that only matter in a few
// of its instructions. The frame becomes smaller, and more of it is close enough to the stack pointer for the short
// form of the instructions.
//
// Two variables in one place are one variable for the other passes, which know less about it: call it after them, and
// not when a debugger shows the variables. At most `workers` threads take part, or one per processor when it is zero, and the
// result does not depend on their number.
func shareSlots(module: *IrModule, workers = 0_u32)
{
    var uses: ParameterUses
    uses.find(module, workers)
    forEachGroup(module.functions.count, workers, func|module, ref uses|(start, end: u64)
    {
        var sharer:   SlotSharer
        var deadCode: DeadCodeEliminator
        for i in start until end
        {
            let function = ref module.functions[i]
            if function.slots.count > 1 and sharer.run(function, ref uses)
            {
                deadCode.compact(function)
            }
        }
    })
}

// Where a value points.
private struct SharedPlace
{
    offset:  u64
    slot:    u32 = NoValue     // Index of the slot, or `NoValue`
    isKnown: bool     // `offset` is the only one
    isRead:  bool     // An instruction that was already looked at reads the value
}

private struct SharedSlot
{
    isExposed: bool     // Its address goes elsewhere: anything can access it from then on
    shift:     u32      // Each bit of a mask stands for this many bytes, as a power of two
    all:       u64      // Mask of the whole slot
}

// An instruction that accesses a slot.
private struct SlotAccess
{
    inst:    u32
    slot:    u32
    read:    u64     // Parts that it can read
    written: u64     // Parts that it always writes, and writes whole
}

private struct SlotSharer
{
    places:      Array!{SharedPlace}
    slots:       Array!{SharedSlot}
    accesses:    Array!{SlotAccess}
    firstAccess: Array!{u32}         // Accesses of each block
    next:        Array!{#type [2] u32}     // The blocks after each one, or `NoValue`
    needed:      Array!{u64}         // Parts of each slot that are read after the start of each block, before they are written
    wanted:      Array!{u64}         // Bits of the slots whose parts are in `needed`, for each block. Nothing is written for the others
    state:       Array!{u64}         // The parts at one place
    held:        Array!{u64}         // Bits of the slots that can have some in `state`
    exposed:     Array!{u64}         // Bits of the slots that anything can read, which are in none of these
    touched:     Array!{u64}         // Bits of the slots that can hold something at the start of each block
    after:       Array!{u64}         // The same at its end
    rows:        Array!{u64}         // Bits of the slots that hold something at the same time as each one
    live:        Array!{u64}
    isStart:     Array!{bool}     // A later block jumps back to this one
    changedAt:   Array!{u64}      // Last place, in the turns over the blocks, where each block needed more
    earliest:    Array!{u32}      // First access to each slot, in the block that is looked at
    order:       Array!{u32}
    frames:      Array!{u32}     // The slots that others become, whose rows hold the conflicts of all of them
    target:      Array!{u32}
    words:       u64     // Words of a set of slots
}

private const MaxSlots = 1024_u64
private const MaxParts = 1_u64 << 20     // Blocks times slots

private impl SlotSharer
{
    mtd run(function: *IrFunction, uses: *const ParameterUses)->bool
    {
        let count = function.slots.count
        if count > MaxSlots or count * function.blocks.count > MaxParts
        {
            return false
        }

        for ref slot in function.slots where slot.isShown
        {
            return false
        }

        .findPlaces(function)

        .findAccesses(function, uses)
        .dropAddresses(function)
        .words = (count + 63) / 64
        .findNeeded(function)
        .findTouched(function)
        .findConflicts(function)
        return .choose(function)
    }

    mtd findPlaces(function: *IrFunction)
    {
        reset(ref .places, function.values.count, SharedPlace{})
        .slots.clear()
        for ref slot in function.slots
        {
            var shift = 0_u32
            while cast(u64, slot.size) > 64_u64 << shift
            {
                shift += 1
            }

            let parts = (cast(u64, slot.size) + (1_u64 << shift) - 1) >> shift
            .slots.add({shift: shift, all: parts >= 64 ? Swag.U64.Max : (1_u64 << parts) - 1})
        }

        // A value that is written several times can point to more than one place. Another turn only matters when one was read
        // before it was known.
        var changed = true
        while changed
        {
            changed = false
            for ref inst in function.code where writesValue(inst) and isComputed(inst)
            {
                let place = .placeOf(inst)
                let known = ref .places[inst.dst]
                if place.slot == NoValue
                {
                    continue
                }

                if known.slot == NoValue
                {
                    changed       = changed or known.isRead
                    known.slot    = place.slot
                    known.offset  = place.offset
                    known.isKnown = place.isKnown
                }
                else if known.slot != place.slot
                {
                    // Both are exposed, so it does not matter which one is there.
                    .slots[known.slot].isExposed = true
                    .slots[place.slot].isExposed = true
                    changed                      = changed or known.isKnown and known.isRead
                    known.isKnown                = false
                }
                else if known.isKnown and (not place.isKnown or place.offset != known.offset)
                {
                    known.isKnown = false
                    changed       = changed or known.isRead
                }
            }
        }
    }

    // Returns where the result of `inst` points, and exposes the other slots that it can point to.
    mtd placeOf(inst: *const IrInst)->SharedPlace
    {
        let traits = traitsOf(inst.op)
        if inst.op == .SlotAddress
        {
            return {slot: inst.a, offset: inst.imm, isKnown: true}
        }

        if traits & .Compares
        {
            return {}
        }

        var result: SharedPlace
        let operands = [traits & .ReadsA ? inst.a : NoValue, traits & .ReadsB ? inst.b : NoValue, traits & .ReadsImm ? cast #wrap(u32, inst.imm) : NoValue]
        for value in operands where value != NoValue
        {
            .places[value].isRead = true
            if .places[value].slot == NoValue
            {
                continue
            }

            if result.slot == NoValue
            {
                result         = .places[value]
                result.isKnown = inst.op == .Copy and result.isKnown
            }
            else if result.slot != .places[value].slot
            {
                .slots[result.slot].isExposed         = true
                .slots[.places[value].slot].isExposed = true
            }
        }

        return result
    }

    mtd findAccesses(function: *IrFunction, uses: *const ParameterUses)
    {
        .accesses.clear()
        .firstAccess.clear()
        .next.clear()
        for ref block in function.blocks
        {
            .firstAccess.add(cast(u32, .accesses.count))
            for at in block.first until block.first + block.count
            {
                .findAccess(function, uses, at)
            }

            let next = successorsOf(ref function.code[block.first + block.count - 1])
            .next.add([next.first, next.count == 2 ? next.second : NoValue])
        }

        .firstAccess.add(cast(u32, .accesses.count))
    }

    // Removes the accesses that only take the address of a slot, for the slots that are not exposed.
    mtd dropAddresses(function: *const IrFunction)
    {
        var count = 0_u32
        var from  = 0_u32
        for block in function.blocks.count
        {
            let end = .firstAccess[block + 1]
            for at in from until end
            {
                let access = .accesses[at]
                if .slots[access.slot].isExposed or function.code[access.inst].op != .SlotAddress
                {
                    .accesses[count] = access
                    count += 1
                }
            }

            from = end
            .firstAccess[block + 1] = count
        }

        .accesses.truncate(count)
    }

    mtd findAccess(function: *IrFunction, uses: *const ParameterUses, at: u32)
    {
        let inst   = ref function.code[at]
        let traits = traitsOf(inst)
        let a      = traits & .ReadsA ? inst.a : NoValue
        let b      = traits & .ReadsB ? inst.b : NoValue
        switch inst.op
        {
        case .SlotAddress:
            .accesses.add({inst: at, slot: inst.a})

        case .Load:
            .access(at, a, inst.imm, sizeOf(inst.type), true, false)

        case .Store:
            .access(at, a, inst.imm, sizeOf(inst.type), false, true)
            .expose(b)

        case .MemCopy:
            .access(at, a, 0, inst.imm, false, true)
            .access(at, b, 0, inst.imm, true, false)

        case .MemZero:
            .access(at, a, 0, inst.imm, false, true)

        case .MemEqual:
            .access(at, a, 0, Swag.U32.Max, true, false)
            .access(at, b, 0, Swag.U32.Max, true, false)

        case .Call:
            for value, i in rangeOf(ref function.arguments, inst.b, inst.imm) where .places[value].slot != NoValue
            {
                if uses.ofArgument(inst, i).isKept
                {
                    .expose(value)
                }

                .access(at, value, 0, Swag.U32.Max, true, false)
            }

        case .Prefetch, .Branch:
            break

        default:
            if isComputed(inst)
            {
                // The addresses of two variables are never equal.
                if traits & .Compares and
                   a != NoValue and
                   b != NoValue and
                   .places[a].slot != .places[b].slot and
                   .places[a].slot != NoValue and
                   .places[b].slot != NoValue
                {
                    .expose(a)
                    .expose(b)
                }

                break
            }

            .expose(a)
            .expose(b)
            if traits & .ReadsImm
            {
                .expose(cast(u32, inst.imm))
            }

            if traits & .ReadsList
            {
                for value in rangeOf(ref function.arguments, inst.b, inst.imm)
                {
                    .expose(value)
                }
            }
        }
    }

    mtd expose(value: u32)
    {
        if value != NoValue and .places[value].slot != NoValue
        {
            .slots[.places[value].slot].isExposed = true
        }
    }

    // Adds the access of `inst` to `size` bytes at `offset` from the address `value`.
    mtd access(inst, value: u32, offset, size: u64, isRead, isWritten: bool)
    {
        let place = .places[value]
        if place.slot == NoValue or not size
        {
            return
        }

        let slot   = .slots[place.slot]
        let first  = place.offset + #wrap offset
        var result = SlotAccess{inst: inst, slot: place.slot}
        if isRead
        {
            let isInside = place.isKnown and first < 64_u64 << slot.shift and size <= 64_u64 << slot.shift
            result.read = isInside ? slot.all & maskBetween(first >> slot.shift, (first + size - 1) >> slot.shift) : slot.all
        }

        let part = 1_u64 << slot.shift
        if isWritten and
           place.isKnown and
           first < 64_u64 << slot.shift and
           size <= 64_u64 << slot.shift
        {
            // Only the parts that it fills.
            let from = (first + part - 1) >> slot.shift
            let end  = (first + size) >> slot.shift
            result.written = from < end ? slot.all & maskBetween(from, end - 1) : 0
        }

        .accesses.add(result)
    }

    // Finds what each block still needs of the slots, from the last block to the first one.
    mtd findNeeded(function: *IrFunction)
    {
        // Another turn only matters when a block that a later one jumps back to needs more.
        let count = function.slots.count
        .findStarts(function)
        .needed.resizeUninitialized(function.blocks.count * count)
        reset(ref .wanted, function.blocks.count * .words, 0)
        reset(ref .state, count, 0)
        reset(ref .held, .words, 0)
        reset(ref .changedAt, function.blocks.count, 0)
        var changed = true
        var turn    = 0_u64
        while changed
        {
            changed = false
            turn    += function.blocks.count
            for i in function.blocks.count
            {
                // Nothing is new for a block when those after it did not change since the last turn.
                let block = cast(u32, function.blocks.count - 1 - i)
                if turn > function.blocks.count and not .hasNews(block, turn + i - function.blocks.count)
                {
                    continue
                }

                .takeEnd(block)
                let first = .firstAccess[block]
                let end   = .firstAccess[block + 1]
                for k in end - first
                {
                    let access = ref .accesses[end - 1 - k]
                    if not .slots[access.slot].isExposed
                    {
                        .state[access.slot] &= ~access.written
                        .need(access)
                    }
                }

                for word in .words
                {
                    let known = .wanted[block * .words + word]
                    var found = 0_u64
                    var rest  = .held[word]
                    while rest
                    {
                        let bit   = Swag.trailingZeros(rest)
                        let slot  = word * 64 + bit
                        let parts = .state[slot]
                        let it    = ref .needed[block * count + slot]
                        rest &= rest - 1
                        if parts and (known >> bit & 1 == 0 or deref it != parts)
                        {
                            deref it = parts
                            changed  = changed or .isStart[block]
                            .changedAt[block] = turn + i
                        }

                        found |= parts ? 1_u64 << bit : 0
                    }

                    .wanted[block * .words + word] = found
                }
            }
        }
    }

    // Tells whether a block after `block` changed at `place` or later.
    mtd const hasNews(block: u32, place: u64)->bool
    {
        for successor in .next[block] where successor != NoValue and .changedAt[successor] >= place
        {
            return true
        }

        return false
    }

    // Adds to `state` what an access reads.
    mtd need(access: *const SlotAccess)
    {
        if access.read
        {
            .state[access.slot]     |= access.read
            .held[access.slot / 64] |= 1_u64 << (access.slot & 63)
        }
    }

    // Finds the blocks that a later one jumps back to.
    mtd findStarts(function: *IrFunction)
    {
        reset(ref .isStart, function.blocks.count, false)
        for block in cast(u32, function.blocks.count)
        {
            for successor in .next[block] where successor != NoValue
            {
                if successor <= block
                {
                    .isStart[successor] = true
                }
            }
        }
    }

    // Puts in `state` what the blocks after `block` need.
    mtd takeEnd(block: u32)
    {
        let count = .slots.count
        for word in .words
        {
            var rest = .held[word]
            .held[word] = 0
            while rest
            {
                .state[word * 64 + Swag.trailingZeros(rest)] = 0
                rest &= rest - 1
            }
        }

        for successor in .next[block] where successor != NoValue
        {
            for word in .words
            {
                var rest = .wanted[successor * .words + word]
                .held[word] |= rest
                while rest
                {
                    let slot = word * 64 + Swag.trailingZeros(rest)
                    .state[slot] |= .needed[successor * count + slot]
                    rest         &= rest - 1
                }
            }
        }
    }

    // Finds the slots that something was done with before each block.
    mtd findTouched(function: *IrFunction)
    {
        reset(ref .touched, function.blocks.count * .words, 0)
        reset(ref .after, function.blocks.count * .words, 0)
        reset(ref .live, .words, 0)
        var changed = true
        while changed
        {
            changed = false
            for block in cast(u32, function.blocks.count)
            {
                for word in .words
                {
                    .live[word] = .touched[block * .words + word]
                }

                for at in .firstAccess[block] until .firstAccess[block + 1]
                {
                    let slot = .accesses[at].slot
                    .live[slot / 64] |= 1_u64 << (slot & 63)
                }

                for word in .words
                {
                    .after[block * .words + word] = .live[word]
                    for successor in .next[block] where successor != NoValue
                    {
                        let before = ref .touched[successor * .words + word]
                        if .live[word] & ~(deref before)
                        {
                            deref before |= .live[word]
                            changed      = changed or successor <= block
                        }
                    }
                }
            }
        }
    }

    // Finds the slots that hold something when another one is accessed.
    mtd findConflicts(function: *IrFunction)
    {
        let count = function.slots.count
        reset(ref .rows, count * .words, 0)
        reset(ref .earliest, count, 0)
        reset(ref .exposed, .words, 0)
        for slot in count where .slots[slot].isExposed
        {
            .exposed[slot / 64] |= 1_u64 << (slot & 63)
        }

        for block in cast(u32, function.blocks.count)
        {
            let first = .firstAccess[block]
            let end   = .firstAccess[block + 1]
            if first == end
            {
                continue
            }

            .takeEnd(block)
            for word in .words
            {
                .live[word] = .after[block * .words + word] & (.exposed[word] | .held[word])
            }

            for i in reversed(end - first)
            {
                .earliest[.accesses[first + i].slot] = first + i
            }

            var at = end
            while at > first
            {
                // Every access of one instruction happens at the same time.
                var start = at - 1
                while start > first and .accesses[start - 1].inst == .accesses[at - 1].inst
                {
                    start -= 1
                }

                for i in start until at
                {
                    .live[.accesses[i].slot / 64] |= 1_u64 << (.accesses[i].slot & 63)
                }

                for i in start until at
                {
                    for word in .words
                    {
                        .rows[.accesses[i].slot * .words + word] |= .live[word]
                    }
                }

                for i in start until at
                {
                    .state[.accesses[i].slot] &= ~.accesses[i].written
                }

                for i in start until at where not .slots[.accesses[i].slot].isExposed
                {
                    .need(ref .accesses[i])
                }

                for i in start until at
                {
                    // Before the first access, a slot only holds what another block left there.
                    let slot   = .accesses[i].slot
                    let isHeld = .hasBit(ref .touched, block, slot) or .earliest[slot] < start
                    if not isHeld or .state[slot] == 0 and not .slots[slot].isExposed
                    {
                        .live[slot / 64] &= ~(1_u64 << (slot & 63))
                    }
                }

                at = start
            }
        }

        for slot in count
        {
            for other in count where .rows[slot * .words + other / 64] >> (other & 63) & 1
            {
                .rows[other * .words + slot / 64] |= 1_u64 << (slot & 63)
            }
        }
    }

    #[Swag.Inline]
    mtd const hasBit(set: *const Array!{u64}, row, bit: u64)->bool => set[row * .words + bit / 64] >> (bit & 63) & 1 != 0

    // Puts each slot, the largest ones first, in the first place that it can take.
    mtd choose(function: *IrFunction)->bool
    {
        let count = cast(u32, function.slots.count)
        .order.clear()
        for i in count
        {
            .order.add(i)
        }

        .order.sort(func|function|(left, right)
        {
            let a = function.slots[left].size
            let b = function.slots[right].size
            return a != b ? b <=> a : left <=> right
        })

        reset(ref .target, count, NoValue)
        .frames.clear()
        var isShared = false
        for slot in .order
        {
            for frame in .frames where not .hasBit(ref .rows, frame, slot)
            {
                .target[slot] = frame
                for word in .words
                {
                    .rows[frame * .words + word] |= .rows[slot * .words + word]
                }

                let kept = ref function.slots[frame]
                kept.align = Math.max(kept.align, function.slots[slot].align)
                isShared   = true
                break
            }

            if .target[slot] == NoValue
            {
                .target[slot] = slot
                .frames.add(slot)
            }
        }

        if isShared
        {
            for ref inst in function.code where inst.op == .SlotAddress
            {
                inst.a = .target[inst.a]
            }
        }

        return isShared
    }
}

// Returns the bits from `first` to `last`, which is included.
#[Swag.Inline]
private func maskBetween(first, last: u64)->u64
{
    let end = Math.min(last, 63_u64)
    return first > end ? 0 : Swag.U64.Max >> (63 - end) & Swag.U64.Max << first
}
