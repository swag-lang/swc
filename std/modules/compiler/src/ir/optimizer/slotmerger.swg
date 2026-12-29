#global internal

using Core

// Builds a stack variable where it goes next.
//
// `var r: T; ...; return r` fills a variable, then copies it to the memory of the result, and `x = f()` can receive
// the result apart before `x`. Such a variable becomes the place of the copy when nothing tells them apart: it is not
// read after the copy, and the place is not accessed while the variable holds something else.
//
// [[Compiler.SlotForwarder]] removes the copies whose source stays as it is; here the copy is the end of the source.
struct SlotMerger
{
    private
    {
        definitions: maybe *Definitions
        places:      Array!{MergedPlace}     // Where each value points
        states:      Array!{MergedSlot}      // The slots, then the memory of the result
        exposures:   Array!{Exposure}        // First place of each block where the address of a slot goes elsewhere
        code:        Array!{IrInst}
    }
}

// Where an address points.
private struct MergedPlace
{
    slot:    u32 = NoValue     // Index in the states, or `NoValue`
    offset:  s64
    isKnown: bool     // `offset` is the only one
    isMixed: bool     // The definitions of a variable disagree
}

private struct Exposure
{
    at:    u32
    block: u32
    next:  u32     // Index of the next one of the same slot, or `NoValue`
}

private struct MergedSlot
{
    isExposed: bool              // Its address goes elsewhere: anything can access it then
    exposure:  u32 = NoValue     // The last block where it does
    isTaken:   bool              // This run already changes it
    isRemoved: bool              // It is a part of `target` now
    accesses:  u32               // Number of instructions that access it
    target:    u32 = NoValue     // Index of the state it becomes a part of
    offset:    u64               // Offset in it
    copy:      u32 = NoValue     // Copy that goes away
}

private enum Access: u8
{
    None
    Unknown     // It can access any memory that is exposed
    Read
    Write
    Both
}

private const MaxMergeSteps = 200_u32     // Instructions visited before each copy

impl SlotMerger
{
    // Rewrites `function`, and tells whether a copy was removed. `graph` must be built.
    mtd run(module: *const IrModule, function: *IrFunction, graph: *FlowGraph)->bool
        where .code keeps function
        where .definitions keeps graph
        where function.code keeps me
        where ends .code
        where ends .exposures
        where ends .places
        where ends .states
        where ends function.values
        where ends graph
    {
        .definitions = graph.describeValues(function)
        .findPlaces(function)
        if not .hasCandidate(function)
        {
            return false
        }

        graph.findLoops()
        .findAccesses(module, function)
        var changed = false
        for i in cast(u32, function.blocks.count)
        {
            let block = function.blocks[i]
            for at in block.first until block.first + block.count where function.code[at].op == .MemCopy
            {
                if .merge(module, function, graph, i, at)
                {
                    changed = true
                }
            }
        }

        if changed
        {
            .rewrite(function)
        }

        return changed
    }
}

private impl SlotMerger
{
    mtd findPlaces(function: *IrFunction)
    {
        reset(ref .places, function.values.count, MergedPlace{})
        if function.hasNewResult and not .definitions!.isVariable[0]
        {
            .places[0] = {slot: cast(u32, function.slots.count), isKnown: true}
            if .definitions!.hasVariables
            {
                .findRepeatedPlaces(function)
            }
        }

        for ref inst in function.code where writesValue(inst) and not .definitions!.isVariable[inst.dst]
        {
            switch inst.op
            {
            case .SlotAddress:
                .places[inst.dst] = {slot: inst.a, offset: cast #bit (s64, inst.imm), isKnown: true}

            case .Copy:
                .places[inst.dst] = .places[inst.a]

            case .Add:
                let isLeft = .places[inst.a].slot != NoValue
                let other  = .definitions!.at[isLeft ? inst.b : inst.a]
                var place  = .places[isLeft ? inst.a : inst.b]
                if other != NoValue and
                   function.code[other].op == .Const and
                   not .definitions.isVariable[isLeft ? inst.b : inst.a]
                {
                    place.offset += #wrap cast #bit (s64, function.code[other].imm)
                }
                else
                {
                    place.isKnown = false
                }

                .places[inst.dst] = place

            default:
                break
            }
        }
    }

    // Each arm of a conditional expression can name the same destination slot. Establish that all writes
    // agree before following addresses derived from it, even in a block that comes before one of the arms.
    mtd findRepeatedPlaces(function: *IrFunction)
    {
        for ref inst in function.code where writesValue(inst) and inst.dst >= function.paramCount and .definitions!.writes[inst.dst] > 1
        {
            let place = ref .places[inst.dst]
            if place.isMixed
            {
                continue
            }

            var address: MergedPlace
            if inst.op == .SlotAddress
            {
                address = {slot: inst.a, offset: cast #bit(s64, inst.imm), isKnown: true}
            }
            else if inst.op == .Copy and inst.a == 0
            {
                address = .places[0]
            }

            if not address.isKnown or place.isKnown and not .isSamePlace(deref place, address)
            {
                deref place = {isMixed: true}
            }
            else
            {
                deref place = address
            }
        }
    }

    mtd hasCandidate(function: *IrFunction)->bool
    {
        for ref inst in function.code where inst.op == .MemCopy and .isCandidate(function, inst)
        {
            return true
        }

        return false
    }

    // Tells whether `copy` moves a whole slot to a known place of another one, or of the result.
    mtd isCandidate(function: *IrFunction, copy: *const IrInst)->bool
    {
        let source = .places[copy.b]
        let into   = .places[copy.a]
        let result = cast(u32, function.slots.count)
        if source.slot == NoValue or
           source.slot == result or
           into.slot == NoValue or
           into.slot == source.slot or
           not source.isKnown or
           not into.isKnown or
           source.offset != 0 or
           into.offset < 0 or
           function.slots[source.slot].size != copy.imm or
           function.slots[source.slot].isShown
        {
            return false
        }

        return into.slot == result or
               (not function.slots[into.slot].isShown and
                cast(u64, into.offset) + copy.imm <= function.slots[into.slot].size and
                function.slots[into.slot].align >= function.slots[source.slot].align and
                cast(u64, into.offset) % function.slots[source.slot].align == 0)
    }

    mtd findAccesses(module: *const IrModule, function: *IrFunction)
    {
        .states.clear()
        .states.resize(function.slots.count + 1)
        .exposures.clear()
        for block in cast(u32, function.blocks.count)
        {
            .findBlockAccesses(module, function, block)
        }
    }

    mtd findBlockAccesses(module: *const IrModule, function: *IrFunction, block: u32)
    {
        let range = function.blocks[block]
        for at in range.first until range.first + range.count
        {
            let inst = ref function.code[at]
            switch inst.op
            {
            case .SlotAddress:
                if .places[inst.dst].slot == NoValue
                {
                    .expose(inst.a, block, at)
                }

            case .Copy, .Add:

                // An address computed from another one is followed only when it points into the same slot.
                .exposeUnless(inst.a, .places[inst.dst].slot, block, at)
                if inst.op == .Add
                {
                    .exposeUnless(inst.b, .places[inst.dst].slot, block, at)
                }

            case .Load, .MemZero:
                .count(inst.a)

            case .MemEqual, .MemCopy:
                .count(inst.a)
                .count(inst.b)

            case .Store:
                .count(inst.a)
                .exposeUnless(inst.b, NoValue, block, at)

            default:
                let result = newResultOf(module, function, inst)
                .count(result)
                visitReads(function, inst)
                {
                    if deref operand != result
                    {
                        .exposeUnless(deref operand, NoValue, block, at)
                    }
                }
            }
        }
    }

    mtd count(address: u32)
    {
        let slot = address == NoValue ? NoValue : .places[address].slot
        if slot != NoValue
        {
            .states[slot].accesses += 1
        }
    }

    mtd exposeUnless(value, slot, block, at: u32)
    {
        let from = .places[value].slot
        if from != NoValue and from != slot
        {
            .expose(from, block, at)
        }
    }

    mtd expose(slot, block, at: u32)
    {
        let state = ref .states[slot]
        state.isExposed = true
        if state.exposure == NoValue or .exposures[state.exposure].block != block
        {
            .exposures.add({at, block, state.exposure})
            state.exposure = cast(u32, .exposures.count - 1)
        }
    }

    // Tells whether the address of `slot` can already be elsewhere at `at`, in `block`.
    //
    // It cannot when every place that gives the address comes after, and does not lead back there.
    mtd isExposedAt(graph: *const FlowGraph, slot, block, at: u32)->bool
    {
        var i = .states[slot].exposure
        while i != NoValue
        {
            let other = .exposures[i].block
            if other == block ? .exposures[i].at < at : not graph.dominates(block, other)
            {
                return true
            }

            var loop = graph.loopOf[block]
            while loop != NoValue
            {
                if graph.isInLoop(other, loop)
                {
                    return true
                }

                loop = graph.loops[loop].parent
            }

            i = .exposures[i].next
        }

        return false
    }

    // Returns what `inst` does with the bytes of `slot` from `first` until `end`.
    mtd accessOf(module: *const IrModule, function: *IrFunction, inst: *const IrInst, slot: u32, first, end: s64)->Access
    {
        let traits = traitsOf(inst)
        if (traits & (.Effect | .LoadsMemory)) == .Zero or
           inst.op == .Prefetch or
           (traits & .Ends and inst.op != .Trap)
        {
            return .None
        }

        var reads:  bool
        var writes: bool
        var isAway: bool     // Each address is that of a known slot
        switch inst.op
        {
        case .Load:
            reads  = .touches(inst.a, inst.imm, sizeOf(inst.type), slot, first, end)
            isAway = .places[inst.a].slot != NoValue

        case .Store:
            writes = .touches(inst.a, inst.imm, sizeOf(inst.type), slot, first, end)
            isAway = .places[inst.a].slot != NoValue

        case .MemZero:
            writes = .touches(inst.a, 0, inst.imm, slot, first, end)
            isAway = .places[inst.a].slot != NoValue

        case .MemCopy:
            writes = .touches(inst.a, 0, inst.imm, slot, first, end)
            reads  = .touches(inst.b, 0, inst.imm, slot, first, end)
            isAway = .places[inst.a].slot != NoValue and .places[inst.b].slot != NoValue

        case .MemEqual:
            reads  = .places[inst.a].slot == slot or .places[inst.b].slot == slot
            isAway = .places[inst.a].slot != NoValue and .places[inst.b].slot != NoValue

        default:
            let result = newResultOf(module, function, inst)
            writes = result != NoValue and .places[result].slot == slot
        }

        return reads and writes ? .Both : reads ? .Read : writes ? .Write : isAway ? .None : .Unknown
    }

    // Tells whether an access of `size` bytes, `step` after `address`, can be in the bytes of `slot` from `first` until `end`.
    mtd touches(address: u32, step, size: u64, slot: u32, first, end: s64)->bool
    {
        let place = .places[address]
        if place.slot != slot
        {
            return false
        }

        let start = place.offset + #wrap cast #bit (s64, step)
        return not place.isKnown or (start < end and start + #wrap cast #bit (s64, size) > first)
    }

    // Makes the source of the copy at `at` a part of its target, if it can be.
    mtd merge(module: *const IrModule, function: *IrFunction, graph: *const FlowGraph, block, at: u32)->bool
    {
        let copy   = function.code[at]
        let source = .places[copy.b]
        let into   = .places[copy.a]
        let result = cast(u32, function.slots.count)
        if not .isCandidate(function, ref copy) or
           .states[source.slot].isTaken or
           .states[into.slot].isTaken
        {
            return false
        }

        // The whole-function check for the result follows every arm. The local check for another
        // slot only reasons about one block and still requires single definitions.
        if into.slot != result and (.definitions!.isVariable[copy.a] or .definitions.isVariable[copy.b])
        {
            return false
        }

        if into.slot == result
        {
            // The caller sees the memory of the result: an address that something kept would still work there.
            if .states[result].isExposed or
               .states[source.slot].isExposed or
               not .isLast(module, function, source.slot, at)
            {
                return false
            }
        }
        else if not .isFilledBefore(module, function, graph, block, at)
        {
            return false
        }

        let state = ref .states[source.slot]
        state.isTaken   = true
        state.isRemoved = true
        state.target    = into.slot
        state.offset    = cast(u64, into.offset)
        state.copy      = at
        .states[into.slot].isTaken = true
        return true
    }

    // Tells whether two copies have the same places.
    mtd isSameCopy(a, b: *const IrInst)->bool
    {
        return a.op == .MemCopy and
               b.op == .MemCopy and
               a.imm == b.imm and
               .isSamePlace(.places[a.a], .places[b.a]) and
               .isSamePlace(.places[a.b], .places[b.b])
    }

    mtd isSamePlace(a, b: MergedPlace)->bool => a.slot == b.slot and a.isKnown and b.isKnown and a.offset == b.offset

    // Tells whether each access to the memory of the result comes when `slot` is not needed any more. The copy at `at`,
    // which each `return` can repeat, does not count.
    //
    // All of them must be at the end of the function, where nothing uses the slot after them.
    mtd isLast(module: *const IrModule, function: *IrFunction, slot, at: u32)->bool
    {
        let result = cast(u32, function.slots.count)
        for ref block in function.blocks
        {
            var isAfter = false
            for i in block.first until block.first + block.count
            {
                let inst = ref function.code[i]
                if not isAfter and .isSameCopy(inst, ref function.code[at])
                {
                    isAfter = true
                    continue
                }

                let access = .accessOf(module, function, inst, result, Swag.S64.Min, Swag.S64.Max)
                isAfter = isAfter or (access != .None and access != .Unknown)
                if isAfter
                {
                    let use = .accessOf(module, function, inst, slot, Swag.S64.Min, Swag.S64.Max)
                    if use != .None and use != .Unknown
                    {
                        return false
                    }
                }
            }

            if isAfter
            {
                let last = function.code[block.first + block.count - 1]
                if last.op == .Jump
                {
                    // The arms may share their final return, with no intervening access.
                    let exit = function.blocks[last.a]
                    if exit.count == 1 and function.code[exit.first].op == .Return
                    {
                        continue
                    }
                }

                if last.op != .Return
                {
                    return false
                }
            }
        }

        return true
    }

    // Tells whether the source of the copy at `at` is filled just before, in `block`, while nothing uses the target.
    //
    // All the writes come before all the reads, so that a turn of a loop leaves nothing for the next one.
    mtd isFilledBefore(module: *const IrModule, function: *IrFunction, graph: *const FlowGraph, block, at: u32)->bool
    {
        let source = .places[function.code[at].b].slot
        let into   = .places[function.code[at].a]
        let end    = into.offset + cast(s64, function.code[at].imm)
        if .states[source].isExposed
        {
            return false
        }

        let first   = function.blocks[block].first
        let isOpen  = .isExposedAt(graph, into.slot, block, at)
        var left    = .states[source].accesses - 1
        var i       = at
        var isWrite = false
        while left != 0
        {
            if i == first or at - i > MaxMergeSteps
            {
                return false
            }

            i -= 1
            let inst   = ref function.code[i]
            let target = .accessOf(module, function, inst, into.slot, into.offset, end)
            if target != .None and (target != .Unknown or isOpen)
            {
                return false
            }

            switch .accessOf(module, function, inst, source, Swag.S64.Min, Swag.S64.Max)
            {
            case .Read:
                if isWrite
                {
                    return false
                }

                left -= 1

            case .Write:
                isWrite = true
                left    -= 1

            case .Both:
                return false

            default:
                break
            }
        }

        return isWrite
    }

    mtd isRemovedCopy(function: *IrFunction, inst: *const IrInst)->bool
    {
        let source = .places[inst.b].slot
        return source != NoValue and
               .states[source].isRemoved and
               .isSameCopy(inst, ref function.code[.states[source].copy])
    }

    mtd rewrite(function: *IrFunction)
    {
        let result = cast(u32, function.slots.count)
        .code.clear()
        for ref block in function.blocks
        {
            let first = cast(u32, .code.count)
            for at in block.first until block.first + block.count
            {
                var inst = function.code[at]
                if inst.op == .MemCopy and .isRemovedCopy(function, inst)
                {
                    continue
                }

                if inst.op == .SlotAddress and .states[inst.a].isRemoved
                {
                    let state = .states[inst.a]
                    inst.imm += #wrap state.offset
                    if state.target != result
                    {
                        inst.a = state.target
                    }
                    else if inst.imm == 0
                    {
                        inst = {op: .Copy, type: .I64, dst: inst.dst, a: 0, position: inst.position}
                    }
                    else
                    {
                        let offset = function.addValue(.I64)
                        .code.add(IrInst{op: .Const, type: .I64, dst: offset, position: inst.position, imm: inst.imm})
                        inst = {op: .Add, type: .I64, dst: inst.dst, a: 0, b: offset, position: inst.position}
                    }
                }

                .code.add(inst)
            }

            deref block = IrBlock{first, cast(u32, .code.count) - first}
        }

        swap(ref function.code, ref .code)
    }
}

// Returns the address where `inst` writes the new result of the function that it calls, or `NoValue`.
private func newResultOf(module: *const IrModule, function: *IrFunction, inst: *const IrInst)->u32
{
    return inst.op == .Call and module.functions[inst.a].hasNewResult ? function.arguments[inst.b] : NoValue
}
