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
    const GroupSize = 64_u64
    let groups = (module.functions.count + GroupSize - 1) / GroupSize
    var uses: ParameterUses
    uses.find(module, workers)
    Driver.forEachIndex(groups, workers, func|module, ref uses|(group: u64)
    {
        var sharer:   SlotSharer
        var deadCode: DeadCodeEliminator
        for i in group * GroupSize until Math.min((group + 1) * GroupSize, module.functions.count)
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
    slot:    u32 = NoValue     // Index of the slot, or `NoValue`
    offset:  u64
    isKnown: bool     // `offset` is the only one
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
    firstAccess: Array!{u32}     // Accesses of each block
    needed:      Array!{u64}     // Parts of each slot that are read after the start of each block, before they are written
    touched:     Array!{u64}     // Bits of the slots that can hold something at the start of each block
    after:       Array!{u64}     // The same at its end
    rows:        Array!{u64}     // Bits of the slots that hold something at the same time as each one
    state:       Array!{u64}
    live:        Array!{u64}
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

        // The first turn tells which slots are exposed.
        .findAccesses(function, uses)
        .findAccesses(function, uses)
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

        // A value that is written several times can point to more than one place.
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
                    deref known = place
                    changed     = true
                }
                else if known.slot != place.slot
                {
                    // Both are exposed, so it does not matter which one is there.
                    changed                      = changed or not .slots[known.slot].isExposed or not .slots[place.slot].isExposed
                    .slots[known.slot].isExposed = true
                    .slots[place.slot].isExposed = true
                    changed                      = changed or known.isKnown
                    known.isKnown                = false
                }
                else if known.isKnown and (not place.isKnown or place.offset != known.offset)
                {
                    known.isKnown = false
                    changed       = true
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
            return {inst.a, inst.imm, true}
        }

        if traits & .Compares
        {
            return {}
        }

        var result: SharedPlace
        let operands = [traits & .ReadsA ? inst.a : NoValue, traits & .ReadsB ? inst.b : NoValue, traits & .ReadsImm ? cast #wrap(u32, inst.imm) : NoValue]
        for value in operands where value != NoValue and .places[value].slot != NoValue
        {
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
        for ref block in function.blocks
        {
            .firstAccess.add(cast(u32, .accesses.count))
            for at in block.first until block.first + block.count
            {
                .findAccess(function, uses, at)
            }
        }

        .firstAccess.add(cast(u32, .accesses.count))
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
            if .slots[inst.a].isExposed
            {
                .accesses.add({inst: at, slot: inst.a})
            }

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
        let count = function.slots.count
        reset(ref .needed, function.blocks.count * count, 0)
        var changed = true
        while changed
        {
            changed = false
            for i in function.blocks.count
            {
                let block = cast(u32, function.blocks.count - 1 - i)
                .takeEnd(function, block)
                let first = .firstAccess[block]
                let end   = .firstAccess[block + 1]
                for k in end - first
                {
                    let access = ref .accesses[end - 1 - k]
                    .state[access.slot] = .state[access.slot] & ~access.written | access.read
                }

                for slot in count where .state[slot] != .needed[block * count + slot]
                {
                    .needed[block * count + slot] = .state[slot]
                    changed = true
                }
            }
        }
    }

    // Puts in `state` what the blocks after `block` need.
    mtd takeEnd(function: *IrFunction, block: u32)
    {
        let count = function.slots.count
        reset(ref .state, count, 0)
        let next = successorsOf(function.terminatorOf(block))
        for i in next.count
        {
            let successor = i == 0 ? next.first : next.second
            for slot in count
            {
                .state[slot] |= .needed[successor * count + slot]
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

                let next = successorsOf(function.terminatorOf(block))
                for word in .words
                {
                    .after[block * .words + word] = .live[word]
                    for i in next.count
                    {
                        let before = ref .touched[(i == 0 ? next.first : next.second) * .words + word]
                        if .live[word] & ~(deref before)
                        {
                            deref before |= .live[word]
                            changed      = true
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
        for block in cast(u32, function.blocks.count)
        {
            let first = .firstAccess[block]
            let end   = .firstAccess[block + 1]
            if first == end
            {
                continue
            }

            .takeEnd(function, block)
            reset(ref .live, .words, 0)
            for slot in count where .hasBit(ref .after, block, slot) and (.slots[slot].isExposed or .state[slot] != 0)
            {
                .live[slot / 64] |= 1_u64 << (slot & 63)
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

                for i in start until at
                {
                    .state[.accesses[i].slot] |= .accesses[i].read
                }

                for i in start until at
                {
                    // Before the first access, a slot only holds what another block left there.
                    let slot   = .accesses[i].slot
                    let isHeld = .hasBit(ref .touched, block, slot) or .isBefore(slot, first, start)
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

    // Tells whether an access from `first` up to `end` is to `slot`.
    mtd isBefore(slot, first, end: u32)->bool
    {
        for i in first until end where .accesses[i].slot == slot
        {
            return true
        }

        return false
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
