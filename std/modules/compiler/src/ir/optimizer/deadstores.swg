#global #[Swag.StrictSafety]
#global internal

using Core

// Removes what a function writes in a variable that nothing reads afterward, on any path.
//
// Only the variables of [[Compiler.PrivateSlots]] are looked at. A moved value is the common case: its source is
// cleared for a drop that turned out to be useless.
struct DeadStores
{
    private
    {
        #[Swag.View]
        definitions: maybe *Definitions
        own:         PrivateSlots
        words:       u32             // Words that hold one bit for each slot
        reads:       Array!{u64}     // Slots that each block reads before it writes the whole of them
        writes:      Array!{u64}     // Slots that each block writes whole first
        live:        Array!{u64}     // Slots that are still read after the start of each block
        current:     Array!{u64}
        isDead:      Array!{bool}     // For each instruction
        code:        Array!{IrInst}
    }
}

impl DeadStores
{
    // Rewrites `function`, and tells whether something was removed. `graph` must be built.
    mtd run(function: *IrFunction, graph: *FlowGraph, callees: *const CalleeUses)->bool
        where ends .code
        where ends .isDead
        where ends .writes
        where ends .reads
        where ends .own.isPrivate
        where .definitions keeps graph
        where ends .own.isRead
        where ends .own.roots
    {
        const MaxWords = 200_000_u64

        if function.slots.isEmpty()
        {
            return false
        }

        .definitions = graph.describeValues(function)
        .own.find(function, graph, .definitions, callees)
        .words = cast(u32, (function.slots.count + 63) / 64)
        let count = function.blocks.count * .words
        if not .own.hasAny or count > MaxWords
        {
            return false
        }

        reset(ref .reads, count, 0)
        reset(ref .writes, count, 0)
        for block in graph.order
        {
            .summarize(function, callees, block)
        }

        .live = .reads
        .spread(function, graph)
        reset(ref .isDead, function.code.count, false)
        var hasDead = false
        for block in graph.order
        {
            hasDead = .findDead(function, callees, block) or hasDead
        }

        if hasDead
        {
            .remove(function)
        }

        return hasDead
    }
}

private impl DeadStores
{
    // Calls `stmt` with each private slot that `inst` reads.
    #[Swag.Macro]
    mtd visitSlots(function: *IrFunction, inst: *const IrInst, callees: *const CalleeUses, stmt: #code(slot: u32))
    {
        var found: [2] u32 = [NoValue, NoValue]
        switch inst.op
        {
        case .Load:
            found[0] = .own.of(inst.a)

        case .MemCopy:
            found[0] = .own.of(inst.b)

        case .MemEqual:
            found = [.own.of(inst.a), .own.of(inst.b)]

        case .Call:
            for value, i in function.argumentsOf(inst)
            {
                let given = .own.of(value)
                if given != NoValue and callees.ofArgument(inst, i).isRead
                {
                    #inject(stmt, slot = given)
                }
            }

        default:
            break
        }

        for read in found where read != NoValue
        {
            #inject(stmt, slot = read)
        }
    }

    // Returns the slot that `inst` writes, or `NoValue`.
    mtd writtenBy(inst: *const IrInst)->u32
    {
        return inst.op == .Store or inst.op == .MemZero or inst.op == .MemCopy ? .own.of(inst.a) : NoValue
    }

    // Tells whether `inst` writes every byte of `slot`.
    mtd isWhole(function: *IrFunction, inst: *const IrInst, slot: u32)->bool
    {
        let address = ref function.code[.definitions!.at[inst.a]]
        let size    = inst.op == .Store ? inst.imm == 0 ? cast(u64, sizeOf(inst.type)) : 0 : inst.imm
        return address.op == .SlotAddress and address.imm == 0 and size >= function.slots[slot].size
    }

    mtd summarize(function: *IrFunction, callees: *const CalleeUses, block: u32)
    {
        let first = block * .words
        let range = function.blocks[block]
        for k in range.count
        {
            let inst = ref function.code[range.first + range.count - 1 - k]
            let into = .writtenBy(inst)
            if into != NoValue and .isWhole(function, inst, into)
            {
                .reads[first + into / 64]  &= ~(1_u64 << (into & 63))
                .writes[first + into / 64] |= 1_u64 << (into & 63)
            }

            .visitSlots(function, inst, callees)
            {
                .reads[first + slot / 64] |= 1_u64 << (slot & 63)
            }
        }
    }

    mtd spread(function: *IrFunction, graph: *const FlowGraph)
    {
        var changed = true
        while changed
        {
            changed = false
            for k in graph.order.count
            {
                let block = graph.order[graph.order.count - 1 - k]
                for word in .words
                {
                    let at    = block * .words + word
                    let after = .liveAfter(function, block, word) & ~.writes[at] | .reads[at]
                    if after != .live[at]
                    {
                        .live[at] = after
                        changed   = true
                    }
                }
            }
        }
    }

    // Returns 64 slots that are still read after `block`.
    mtd liveAfter(function: *IrFunction, block, word: u32)->u64
    {
        let last = function.terminatorOf(block)
        switch last.op
        {
        case .Jump:   return .live[last.a * .words + word]
        case .Branch: return .live[last.a * .words + word] | .live[last.b * .words + word]
        default:      return 0
        }
    }

    mtd findDead(function: *IrFunction, callees: *const CalleeUses, block: u32)->bool
    {
        .current.clear()
        for word in .words
        {
            .current.add(.liveAfter(function, block, word))
        }

        var hasDead = false
        let range   = function.blocks[block]
        for k in range.count
        {
            let at   = range.first + range.count - 1 - k
            let inst = ref function.code[at]
            let into = .writtenBy(inst)
            if into != NoValue
            {
                let bit = 1_u64 << (into & 63)
                if not (.current[into / 64] & bit)
                {
                    .isDead[at] = true
                    hasDead     = true
                    continue
                }

                if .isWhole(function, inst, into)
                {
                    .current[into / 64] &= ~bit
                }
            }

            .visitSlots(function, inst, callees)
            {
                .current[slot / 64] |= 1_u64 << (slot & 63)
            }
        }

        return hasDead
    }

    mtd remove(function: *IrFunction)
    {
        .code.clear()
        rewriteBlocks(function, ref .code)
        {
            for at in block.first until block.first + block.count where not .isDead[at]
            {
                .code.add(function.code[at])
            }
        }
    }
}
