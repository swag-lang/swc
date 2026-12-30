#global public

using Core

// Keeps a temporary stack variable in registers when the program only copies it as a whole or reads its leading integer.
//
// ```text
// kept = a; a = b; b = kept     // the exchange of two structures: `kept` needs no memory
// ```
//
// The copy can also supply a read of an integer at its start, when its first register holds the whole integer.
// When the program reads that integer just before copying a word, one load can supply both uses, even for a word
// outside the stack.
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

            carrier.readOnce(function)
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
    // When the program reads a field before copying the whole record,
    // a register can supply both the field and the store.
    mtd readOnce(f: *IrFunction)
    {
        .code.clear()
        var start = 0_u32
        var extra = 0_u32
        for ref block in f.blocks
        {
            let first = block.first
            let end   = first + block.count
            block.first += extra
            for at in first until end
            {
                let copy = ref f.code[at]
                if copy.op != .MemCopy or
                   copy.detail or
                   (copy.imm != 8 and copy.imm != 4 and copy.imm != 2)
                {
                    continue
                }

                let before = findRead(f, first, at, copy)
                if before == NoValue
                {
                    continue
                }

                let load         = f.code[before]
                let type: IrType = copy.imm == 8 ? .I64 : copy.imm == 4 ? .I32 : .I16
                let value        = f.addValue(type)
                .code.add(f.code.toSlice()[start until before])
                .code.add(IrInst{op: .Load, type: type, dst: value, a: copy.b, position: load.position})
                .code.add(IrInst{op: .Truncate, type: load.type, dst: load.dst, a: value, position: load.position})
                .code.add(f.code.toSlice()[before + 1 until at])
                .code.add(IrInst{op: .Store, type: type, dst: NoValue, a: copy.a, b: value, position: copy.position})
                start       = at + 1
                block.count += 1
                extra       += 1
            }
        }

        if extra
        {
            .code.add(f.code.toSlice()[start until f.code.count])
            swap(ref f.code, ref .code)
        }
    }

    // Search only this block and stop before a write, a possible trap
    // or a change to the source address.
    func findRead(f: *const IrFunction, first, at: u32, copy: *const IrInst)->u32
    {
        var i = at
        for _ in 12 where i > first
        {
            i -= 1
            let inst = ref f.code[i]
            if traitsOf(inst.op) & (.Effect | .Divides) or writesValue(inst) and inst.dst == copy.b
            {
                return NoValue
            }

            if inst.op == .Load and
               inst.a == copy.b and
               not inst.imm and
               isInteger(inst.type) and
               sizeOf(inst.type) < copy.imm
            {
                // A shift can turn into a byte or word load at an offset.
                // Keep that option when the next operation drops low bits.
                if i + 1 < at
                {
                    let step = ref f.code[i + 1]
                    if (step.op == .ShrU or step.op == .ShrS) and step.a == inst.dst
                    {
                        return NoValue
                    }
                }

                return i
            }
        }

        return NoValue
    }

    // Rewrites the copies and reads of the slots that can go in registers, and tells whether there was one.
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

        for ref inst in function.code
        {
            if inst.op == .SlotAddress and .values[inst.a] != NoValue
            {
                deref inst = IrInst{op: .Nop, dst: NoValue}
            }
            else if inst.op == .Load
            {
                // A leading integer occupies the low bits of the first word.
                let from = .valueOf(inst.a)
                if from != NoValue
                {
                    inst.op = function.values[from] == inst.type ? .Copy : .Truncate
                    inst.a  = from
                }
            }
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

    // Each copy covers a whole slot, so both sides use the same pieces, in the same order.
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

        // Keep a slot for partial writes, escaping addresses, or reads that
        // cannot use the low bits of the first integer register.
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
                    let size   = function.slots[slot].size
                    let prefix = inst.op == .Load and
                                 inst.imm == 0 and
                                 isInteger(inst.type) and
                                 size < 16 and
                                 sizeOf(inst.type) <= size
                    isKept[slot] = isKept[slot] or not prefix and (inst.op != .MemCopy or inst.imm != size)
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
