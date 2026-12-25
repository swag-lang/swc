#global public

using Core

// Keeps in a register what a stack variable only carries from one place in memory to another.
//
// ```text
// kept = a; a = b; b = kept     // the exchange of two structures: `kept` needs no memory
// ```
//
// The function that copies such a variable can still write its fields when it goes in its caller, and a register that has all
// of them would be in the way there. Call it after the optimizer, before [[Compiler.shareSlots]], and not when a debugger shows
// the variables. At most `workers` threads take part, or one per processor when it is zero, and the result does not depend on
// their number.
func carryCopies(module: *IrModule, workers = 0_u32)
{
    forEachGroup(module.functions.count, workersFor(module, workers), func|module|(start, end: u64)
    {
        var carrier:  CopyCarrier
        var deadCode: DeadCodeEliminator
        for i in start until end
        {
            let function = ref module.functions[i]
            if not function.slots.isEmpty() and carrier.run(function)
            {
                deadCode.compact(function)
            }
        }
    })
}

private struct CopyCarrier
{
    slotOf: Array!{u32}     // Slot whose address each value is, or `NoValue`
    writes: Array!{u32}
    values: Array!{u32}     // Value that takes the place of each slot, or `NoValue`
    copies: Array!{u32}     // Instructions that copy from or to a slot
}

private impl CopyCarrier
{
    // Rewrites the copies of the slots that nothing else accesses, and tells whether there was one.
    mtd run(function: *IrFunction)->bool
    {
        if not .findSlots(function)
        {
            return false
        }

        for index in .copies
        {
            let inst   = ref function.code[index]
            let target = .valueOf(inst.a)
            let source = .valueOf(inst.b)
            if target == NoValue and source == NoValue
            {
                continue
            }

            // `[a] = slot` stores the value, `slot = [b]` loads it, and `slot = slot` copies it.
            let type = function.values[target != NoValue ? target : source]
            deref inst = target == NoValue ?
                         IrInst{op: .Store, type: type, dst: NoValue, a: inst.a, b: source, position: inst.position} :
                         source == NoValue ?
                         IrInst{op: .Load, type: type, dst: target, a: inst.b, position: inst.position} :
                         IrInst{op: .Copy, type: type, dst: target, a: source, position: inst.position}
        }

        for ref inst in function.code where inst.op == .SlotAddress and .values[inst.a] != NoValue
        {
            deref inst = IrInst{op: .Nop, dst: NoValue}
        }

        for ref slot, i in function.slots where .values[i] != NoValue
        {
            slot.size  = 0
            slot.align = 1
        }

        return true
    }

    mtd valueOf(address: u32)->u32 => .slotOf[address] != NoValue ? .values[.slotOf[address]] : NoValue

    // Gives a value to each slot that is only copied as a whole, and tells whether there is one.
    mtd findSlots(function: *IrFunction)->bool
    {
        reset(ref .slotOf, function.values.count, NoValue)
        reset(ref .writes, function.values.count, 0)
        reset(ref .values, function.slots.count, NoValue)
        .copies.clear()
        for ref inst, i in function.code
        {
            if writesValue(inst)
            {
                .writes[inst.dst] += 1
            }

            if inst.op == .SlotAddress
            {
                .slotOf[inst.dst] = inst.a
            }
            else if inst.op == .MemCopy
            {
                .copies.add(cast(u32, i))
            }
        }

        // A slot stays when anything does something else with it.
        var isKept: Array!{bool}
        isKept.resize(function.slots.count)
        for ref slot, i in function.slots
        {
            isKept[i] = slot.isShown or slot.isCopy or (slot.size != 4 and slot.size != 8 and slot.size != 16)
        }

        for ref inst in function.code
        {
            if inst.op == .SlotAddress
            {
                isKept[inst.a] = isKept[inst.a] or inst.imm != 0 or .writes[inst.dst] != 1
                continue
            }

            visitReads(function, inst)
            {
                let slot = .slotOf[deref operand]
                if slot != NoValue
                {
                    isKept[slot] = isKept[slot] or inst.op != .MemCopy or inst.imm != function.slots[slot].size
                }
            }
        }

        var isFound: bool
        for index in .copies
        {
            for address in [function.code[index].a, function.code[index].b]
            {
                let slot = .slotOf[address]
                if slot != NoValue and not isKept[slot] and .values[slot] == NoValue
                {
                    let size = function.slots[slot].size
                    .values[slot] = function.addValue(size == 4 ? .I32 : size == 8 ? .I64 : .V128)
                    isFound       = true
                }
            }
        }

        return isFound
    }
}
