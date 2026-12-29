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
    values: Array!{u32}     // First of the consecutive values of each slot, or `NoValue`
    copies: Array!{u32}     // Instructions that copy from or to a slot
    code:   Array!{IrInst}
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

        var hasParts: bool
        for index in .copies
        {
            let inst   = ref function.code[index]
            let target = .valueOf(inst.a)
            let source = .valueOf(inst.b)
            if target == NoValue and source == NoValue
            {
                continue
            }

            // Keep the in-place rewrite for a slot that fits in one register.
            let type = function.values[target != NoValue ? target : source]
            if sizeOf(type) == inst.imm
            {
                deref inst = partOf(inst, type, target, source, 0)
            }
            else
            {
                hasParts = true
            }
        }

        if hasParts
        {
            .expand(function)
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

    // `[a] = slot` stores a piece, `slot = [b]` loads it, and `slot = slot` copies it.
    func partOf(inst: *const IrInst, type: IrType, target, source, offset: u32)->IrInst
    {
        return target == NoValue ?
               IrInst{op: .Store, type: type, dst: NoValue, a: inst.a, b: source, imm: offset, position: inst.position} :
               source == NoValue ?
               IrInst{op: .Load, type: type, dst: target, a: inst.b, imm: offset, position: inst.position} :
               IrInst{op: .Copy, type: type, dst: target, a: source, position: inst.position}
    }

    // Only whole copies remain, so both sides use the same pieces, in the same order.
    mtd expand(function: *IrFunction)
    {
        .code.clear()
        for ref block in function.blocks
        {
            let first = cast(u32, .code.count)
            for i in block.first until block.first + block.count
            {
                let inst = ref function.code[i]
                if inst.op != .MemCopy or not .expandCopy(function, inst)
                {
                    .code.add(deref inst)
                }
            }

            deref block = IrBlock{first, cast(u32, .code.count) - first}
        }

        swap(ref function.code, ref .code)
    }

    mtd expandCopy(function: *const IrFunction, inst: *const IrInst)->bool
    {
        let target = .valueOf(inst.a)
        let source = .valueOf(inst.b)
        if target == NoValue and source == NoValue
        {
            return false
        }

        var offset, part: u32
        while offset < inst.imm
        {
            let into = target == NoValue ? NoValue : target + part
            let from = source == NoValue ? NoValue : source + part
            let type = function.values[into != NoValue ? into : from]
            .code.add(partOf(inst, type, into, from, offset))
            offset += sizeOf(type)
            part   += 1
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
            isKept[i] = slot.isShown or slot.isCopy or not slot.size or slot.size > 32 or slot.size % 4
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
                    var size = function.slots[slot].size
                    .values[slot] = cast(u32, function.values.count)
                    while size
                    {
                        let type = size >= 16 ? IrType.V128 : size >= 8 ? .I64 : .I32
                        discard function.addValue(type)
                        size -= sizeOf(type)
                    }

                    isFound = true
                }
            }
        }

        return isFound
    }
}
