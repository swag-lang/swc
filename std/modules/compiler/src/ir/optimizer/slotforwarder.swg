#global internal

using Core

// Reads in its source a stack variable that only holds a copy of it.
//
// A parameter given by value, or `let a = b`, copies a whole aggregate to read a few of its fields. The
// copy goes away when it is the only write of the variable, comes before each of its reads, and when
// nothing can write to the source from the copy to a read. Small aggregates never come here:
// [[Compiler.SlotPromoter]] turned them into values.
struct SlotForwarder
{
    private
    {
        definitions: maybe *Definitions
        roots:       Array!{u32}     // Slot each value points into, or `NoValue`
        states:      Array!{ForwardedSlot}
        writes:      Array!{MemoryWrite}
        reads:       Array!{Merge}     // Blocks that read each slot, as linked lists
        lastRead:    Array!{u32}       // Last read of the current slot in each block, or `NoValue`
        isNeeded:    Array!{bool}      // The current slot is read after the end of the block
        visited:     Array!{u32}
        code:        Array!{IrInst}
        maskReads:   Array!{u32}
        maskWrites:  Array!{MaskUpdate}
    }
}

private struct MaskUpdate
{
    index: u32 = NoValue
    bits:  u32
}

private struct ForwardedSlot
{
    isExposed: bool     // Its address goes elsewhere: anything can access it
    writes:    u32      // Number of instructions that write to it
    copy:      u32 = NoValue     // Copy that fills it, the only write of a slot to forward
    block:     u32      // Block of that copy
    source:    u32      // Address it reads from
    firstRead: u32 = NoValue
}

private struct MemoryWrite
{
    at:    u32
    block: u32
    root:  u32     // Slot it writes to, or `NoValue` for any memory
}

private const MaxVisits = 4096     // Blocks visited for all the slots of a function

impl SlotForwarder
{
    // Rewrites `function`, and tells whether a copy was removed. `graph` must be built.
    //
    // The source can be another copy, that a next call can forward.
    mtd run(module: *const IrModule, function: *IrFunction, graph: *FlowGraph)->bool
    {
        .definitions = graph.describeValues(function)
        .findRoots(function)
        .findAccesses(module, function)

        var budget  = cast(s64, MaxVisits)
        var changed = false
        for i in cast(u32, function.slots.count)
        {
            let isForwarded = .canForward(function, graph, i, ref budget)
            changed = changed or isForwarded
            if not isForwarded
            {
                .states[i].copy = NoValue
            }
        }

        if changed
        {
            .rewrite(function)
        }

        return changed
    }
}

private impl SlotForwarder
{
    // Finds the values that always point into the same slot.
    mtd findRoots(function: *IrFunction)
    {
        reset(ref .roots, function.values.count, NoValue)
        for ref inst in function.code where writesValue(inst) and not .definitions!.isVariable[inst.dst]
        {
            switch inst.op
            {
            case .SlotAddress: .roots[inst.dst] = inst.a
            case .Copy, .Sub:  .roots[inst.dst] = .roots[inst.a]
            case .Add:         .roots[inst.dst] = .roots[inst.a] != NoValue ? .roots[inst.a] : .roots[inst.b]
            default:           break
            }
        }
    }

    // Classes what each instruction does with the addresses of the slots.
    mtd findAccesses(module: *const IrModule, function: *IrFunction)
    {
        .states.clear()
        .states.resize(function.slots.count)
        .writes.clear()
        .reads.clear()
        for ref slot, i in function.slots
        {
            .states[i].isExposed = slot.isShown
        }

        for ref block, i in function.blocks
        {
            for at in block.first until block.first + block.count
            {
                let inst = ref function.code[at]
                switch inst.op
                {
                case .SlotAddress:
                    if .definitions!.isVariable[inst.dst]
                    {
                        .states[inst.a].isExposed = true
                    }

                case .Copy, .Add, .Sub:
                    .follow(inst)

                case .Load:
                    .addRead(inst.a, cast(u32, i))

                case .MemEqual:
                    .addRead(inst.a, cast(u32, i))
                    .addRead(inst.b, cast(u32, i))

                case .Store:
                    .addWrite(inst.a, at, cast(u32, i))
                    .expose(inst.b)

                case .MemZero:
                    .addWrite(inst.a, at, cast(u32, i))

                case .MemCopy:
                    .addRead(inst.b, cast(u32, i))
                    .addWrite(inst.a, at, cast(u32, i))
                    let slot = .roots[inst.a]
                    if slot != NoValue
                    {
                        let state = ref .states[slot]
                        let size  = function.slots[slot].size
                        state.copy   = inst.imm == size and .isStartOf(function, inst.a) ? at : NoValue
                        state.block  = cast(u32, i)
                        state.source = inst.b
                    }

                default:
                    visitReads(function, inst)
                    {
                        .expose(deref operand)
                    }

                    let isOpening = inst.op == .Call and module.functions[inst.a].isOpening
                    if traitsOf(inst.op) & .Effect and
                       not (traitsOf(inst.op) & .Ends) and
                       inst.op != .Prefetch and
                       not isOpening
                    {
                        .writes.add({at, cast(u32, i), NoValue})
                    }
                }
            }
        }
    }

    // An address computed from another one stays known only when it always points into the same slot.
    mtd follow(inst: *const IrInst)
    {
        let root = .roots[inst.dst]
        if root == NoValue or root != .roots[inst.a]
        {
            .expose(inst.a)
        }

        if inst.op != .Copy and (root == NoValue or root != .roots[inst.b] or root == .roots[inst.a])
        {
            .expose(inst.b)
        }
    }

    mtd expose(value: u32)
    {
        if .roots[value] != NoValue
        {
            .states[.roots[value]].isExposed = true
        }
    }

    mtd addRead(address, block: u32)
    {
        let slot = .roots[address]
        if slot != NoValue
        {
            .reads.add({block, .states[slot].firstRead})
            .states[slot].firstRead = cast(u32, .reads.count - 1)
        }
    }

    mtd addWrite(address, at, block: u32)
    {
        let slot = .roots[address]
        .writes.add({at, block, slot})
        if slot != NoValue
        {
            .states[slot].writes += 1
        }
    }

    // Tells whether `value` is the address of the first byte of a slot.
    mtd isStartOf(function: *IrFunction, value: u32)->bool
    {
        let inst = ref function.code[.definitions!.at[value]]
        return inst.op == .SlotAddress and inst.imm == 0
    }

    mtd canForward(function: *IrFunction, graph: *const FlowGraph, slot: u32, budget: *s64)->bool
    {
        let state = .states[slot]
        if state.copy == NoValue or
           state.isExposed or
           state.writes != 1 or
           .definitions!.isVariable[state.source]
        {
            return false
        }

        // Its own source must stay where it is.
        let root = .roots[state.source]
        if root != NoValue and (root == slot or .states[root].copy != NoValue)
        {
            return false
        }

        // The source replaces the address of the slot, so it must be known at that point.
        for ref block, i in function.blocks
        {
            for at in block.first until block.first + block.count
            {
                let inst = ref function.code[at]
                if inst.op == .SlotAddress and
                   inst.a == slot and
                   not .isKnownAt(graph, state.source, at, cast(u32, i))
                {
                    return false
                }
            }
        }

        return .findNeeds(function, graph, slot, budget) and
               not .isSourceWritten(state, root, .isGiven(function, state.source))
    }

    // Tells whether `value` is an address the function received, which none of its slots can have.
    mtd isGiven(function: *IrFunction, value: u32)->bool
    {
        const MaxSteps = 4
        var address = value
        for _ in MaxSteps
        {
            if .definitions!.isVariable[address]
            {
                return false
            }

            let at = .definitions.at[address]
            if at == NoValue
            {
                return address < function.paramCount
            }

            let inst = function.code[at]
            if inst.op != .Add or
               .definitions.at[inst.b] == NoValue or
               function.code[.definitions.at[inst.b]].op != .Const
            {
                return false
            }

            address = inst.a
        }

        return false
    }

    mtd isKnownAt(graph: *const FlowGraph, value, at, block: u32)->bool
    {
        let definition = .definitions!.at[value]
        if definition == NoValue
        {
            return true
        }

        let home = .definitions.block[value]
        return home == block ? definition < at : graph.dominates(home, block)
    }

    // Finds where `slot` is still to be read. Returns false when a read can come before the copy.
    mtd findNeeds(function: *IrFunction, graph: *const FlowGraph, slot: u32, budget: *s64)->bool
    {
        let state = .states[slot]
        reset(ref .lastRead, function.blocks.count, NoValue)
        reset(ref .isNeeded, function.blocks.count, false)
        .visited.clear()
        deref budget -= function.blocks.count
        var read = state.firstRead
        while read != NoValue
        {
            let block = .reads[read].value
            read = .reads[read].next
            if .lastRead[block] != NoValue
            {
                continue
            }

            let range = function.blocks[block]
            for at in range.first until range.first + range.count where .readsSlot(ref function.code[at], slot)
            {
                if block == state.block and at < state.copy
                {
                    return false
                }

                .lastRead[block] = at
            }

            if not graph.dominates(state.block, block)
            {
                return false
            }

            .visited.add(block)
        }

        // Going up from a read, the copy is always met, since its block comes first.
        while .visited.count != 0
        {
            let block = .visited.popBack()
            if block == state.block
            {
                continue
            }

            for before in graph.predecessorsOf(block)
            {
                deref budget -= 1
                if not .isNeeded[before]
                {
                    .isNeeded[before] = true
                    .visited.add(before)
                }
            }

            if deref budget < 0
            {
                return false
            }
        }

        return true
    }

    mtd readsSlot(inst: *const IrInst, slot: u32)->bool
    {
        switch inst.op
        {
        case .Load:     return .roots[inst.a] == slot
        case .MemEqual: return .roots[inst.a] == slot or .roots[inst.b] == slot
        case .MemCopy:  return .roots[inst.b] == slot
        default:        return false
        }
    }

    // Tells whether something can write to the source of the copy before the last read of the slot.
    mtd isSourceWritten(state: ForwardedSlot, root: u32, isGiven: bool)->bool
    {
        let isPrivate = root != NoValue and not .states[root].isExposed
        for ref write in .writes where write.at != state.copy
        {
            if write.block == state.block and write.at < state.copy
            {
                continue
            }

            let last = .lastRead[write.block]
            if not .isNeeded[write.block] and (last == NoValue or write.at > last)
            {
                continue
            }

            // Two slots never meet, and the address of a private one is only where it was found.
            let isApart = write.root != NoValue
                          ? root != NoValue ? write.root != root : isGiven or not .states[write.root].isExposed
                          : isPrivate
            if not isApart
            {
                return true
            }
        }

        return false
    }

    mtd rewrite(function: *IrFunction)
    {
        .code.clear()
        rewriteBlocks(function, ref .code)
        {
            for at in block.first until block.first + block.count
            {
                let inst = function.code[at]
                if inst.op == .SlotAddress and .states[inst.a].copy != NoValue
                {
                    let source = .states[inst.a].source
                    let offset = function.addValue(.I64)
                    .code.add(IrInst{op: .Const, type: .I64, dst: offset, position: inst.position, imm: inst.imm})
                    .code.add(IrInst{op: .Add, type: .I64, dst: inst.dst, a: source, b: offset, position: inst.position})
                    continue
                }

                let slot = inst.op == .MemCopy ? .roots[inst.a] : NoValue
                if slot == NoValue or .states[slot].copy != at
                {
                    deref append(ref .code) = inst
                }
            }
        }
    }
}

// Tells whether `function` can have a copy to remove, before anything is built.
func hasSlotCopy(function: *IrFunction)->bool
{
    if function.slots.count == 0
    {
        return false
    }

    for ref inst in function.code where inst.op == .MemCopy
    {
        return true
    }

    return false
}


// Keeps four masks in a vector when a private array is zeroed and every
// other write ORs bits into a lane selected by a two-bit index.
impl SlotForwarder
{
    mtd packMaskSlot(module: *const IrModule, f: *IrFunction, graph: *FlowGraph)->bool
    {
        if f.code.count > 2400
        {
            return false
        }

        var hasMasks = false
        for ref slot in f.slots where slot.size == 16 and not slot.isShown
        {
            hasMasks = true
            break
        }

        if not hasMasks
        {
            return false
        }

        .definitions = graph.describeValues(f)
        .findRoots(f)
        .findAccesses(module, f)
        for ref slot, i in f.slots where slot.size == 16 and not slot.isShown
        {
            let index = cast(u32, i)
            let state = ref .states[index]
            if not state.isExposed and state.writes >= 5 and .maskPlan(f, graph, index)
            {
                return true
            }
        }

        return false
    }
}

private impl SlotForwarder
{
    mtd maskPlan(f: *IrFunction, graph: *const FlowGraph, slot: u32)->bool
    {
        reset(ref .maskWrites, f.code.count, MaskUpdate{})
        reset(ref .maskReads, f.values.count, 0_u32)
        for ref inst in f.code
        {
            visitReads(f, inst)
            {
                .maskReads[deref operand] += 1
            }
        }

        var clear = NoValue
        var home  = NoValue
        for ref write in .writes where write.root == slot
        {
            let inst = ref f.code[write.at]
            if inst.op == .MemZero and clear == NoValue and inst.imm == 16 and .isStartOf(f, inst.a)
            {
                clear = write.at
                home  = write.block
                continue
            }

            let update = .maskUpdate(f, write.at)
            if update.index == NoValue or write.at < f.blocks[write.block].first + 2
            {
                return false
            }

            .maskWrites[write.at] = update
        }

        if clear == NoValue
        {
            return false
        }

        for block in graph.order
        {
            let item = f.blocks[block]
            for at in item.first until item.first + item.count - 1
            {
                let inst = ref f.code[at]
                if inst.op == .MemEqual or inst.op == .MemCopy
                {
                    if .roots[inst.a] == slot or .roots[inst.b] == slot
                    {
                        return false
                    }
                }
                else if at != clear and (inst.op == .Load or inst.op == .Store) and .roots[inst.a] == slot
                {
                    if not graph.dominates(home, block) or (block == home and at <= clear)
                    {
                        return false
                    }

                    if inst.op == .Load and
                       (at + 2 >= item.first + item.count - 1 or .maskWrites[at + 2].index == NoValue) and
                       (inst.type != .I32 or not .isStartOf(f, inst.a) or inst.imm > 12 or inst.imm & 3)
                    {
                        return false
                    }
                }
            }
        }

        .emitMasks(f, slot, clear)
        return true
    }

    mtd maskUpdate(f: *IrFunction, at: u32)->MaskUpdate
    {
        if at < 2
        {
            return {}
        }

        let defs  = unwrap .definitions
        let store = ref f.code[at]
        let mix   = ref f.code[at - 1]
        let load  = ref f.code[at - 2]
        let addr  = defs.instructionOf(f, store.a)
        if store.op != .Store or store.type != .I32 or store.imm != 0 or
           mix.op != .Or or mix.type != .I32 or mix.dst != store.b or .maskReads[mix.dst] != 1 or
           load.op != .Load or load.type != .I32 or load.imm != 0 or load.a != store.a or .maskReads[load.dst] != 1 or
           defs.isVariable[load.dst] or defs.isVariable[mix.dst] or
           (mix.a != load.dst and mix.b != load.dst) or
           not addr or addr.op != .Add or .roots[addr.a] != .roots[store.a] or not .isStartOf(f, addr.a)
        {
            return {}
        }

        let scale = defs.instructionOf(f, addr.b)
        if not scale or scale.op != .Shl or scale.type != .I64 or defs.numberOf(f, scale.b, 0) != 2
        {
            return {}
        }

        let edge = defs.instructionOf(f, scale.a)
        let mask = edge and edge.op == .ExtendU ? defs.instructionOf(f, edge.a) : edge
        if not mask or mask.op != .And or defs.numberOf(f, mask.b, 4) > 3
        {
            return {}
        }

        return {scale.a, mix.a == load.dst ? mix.b : mix.a}
    }

    mtd emitMasks(f: *IrFunction, slot, clear: u32)
    {
        let state = f.addValue(.V128)
        let pos   = f.code[clear].position
        .code.clear()
        var lanes = NoValue
        rewriteBlocks(f, ref .code)
        {
            if index == 0
            {
                let zero = f.constant(ref .code, .I32, 0, pos)
                lanes = f.compute(ref .code, packedInst(packedDetail(.Splat, .I32, false), zero, zero, pos))
                for lane in 1 until 4
                {
                    let value = f.constant(ref .code, .I32, lane, pos)
                    lanes = f.compute(ref .code, packedInst(packedDetail(.Insert, .I32, false, cast(u8, lane)), lanes, value, pos))
                }
            }

            let end = block.first + block.count
            for at in block.first until end
            {
                let inst = f.code[at]
                if at == clear
                {
                    let zero = f.constant(ref .code, .I32, 0, pos)
                    var init = packedInst(packedDetail(.Splat, .I32, false), zero, zero, pos)
                    init.dst = state
                    .code.add(init)
                }
                else if .maskWrites[at].index != NoValue
                {
                    let update = .maskWrites[at]
                    let lane   = f.compute(ref .code, IrInst{op: .Truncate, type: .I32, a: update.index, position: inst.position})
                    let seek   = f.compute(ref .code, packedInst(packedDetail(.Splat, .I32, false), lane, lane, inst.position))
                    let equal  = f.compute(ref .code, packedInst(packedDetail(.Eq, .I32, false), lanes, seek, inst.position))
                    let bits   = f.compute(ref .code, packedInst(packedDetail(.Splat, .I32, false), update.bits, update.bits, inst.position))
                    let picked = f.compute(ref .code, packedInst(packedDetail(.And, .I32, false), equal, bits, inst.position))
                    var add    = packedInst(packedDetail(.Or, .I32, false), state, picked, inst.position)
                    add.dst    = state
                    .code.add(add)
                }
                else if (at + 1 < end and .maskWrites[at + 1].index != NoValue) or
                        (at + 2 < end and .maskWrites[at + 2].index != NoValue)
                {
                    continue
                }
                else if inst.op == .Load and .roots[inst.a] == slot
                {
                    var take = packedInst(packedDetail(.Extract, .I32, false, cast(u8, inst.imm / 4)), state, state, inst.position)
                    take.dst = inst.dst
                    .code.add(take)
                }
                else
                {
                    .code.add(inst)
                }
            }
        }
    }
}
