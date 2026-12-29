#global internal

using Core

// Finds which function a call through a constant or a stack variable runs.
//
// A closure given to a function that was copied in its caller leaves this, where `F` reads its captured
// values at the address that it receives:
//
// ```text
// [slot] = F
// loop
//     call [slot](..., slot + 8)
// ```
//
// The call could write the slot, as far as its code is unknown. But the first one runs `F`, and `F` only
// reads there, so that the next one runs `F` too. The same reasoning holds for any number of calls and of
// slots: all the writes of the function must store the same address there, and every call that receives
// the slot must run a function that only reads it.
struct IndirectResolver
{
    private
    {
        writes:    Array!{u32}     // Number of definitions of each value
        at:        Array!{u32}     // Index of the last one in the code
        stores:    Array!{SlotStore}
        targets:   Array!{SlotTarget}
        arguments: Array!{SlotArgument}
        targetOf:  Array!{u32}      // For each value, the item of `targets` that loads it, or `NoValue`
        isEscaped: Array!{bool}     // Slots that something unknown can write
        isDerived: Array!{bool}     // Values of a callee that depend on the address that it receives
        steps:     u32              // Instructions of callees that can still be read
    }
}

// Names a place in module data, a stack variable or neither.
private struct SlotPlace
{
    slot:   u32 = NoValue
    isData: bool
    offset: s64
}

// Holds a write of a slot. `function` is `NoValue` when it does not store the address of a function.
private struct SlotStore
{
    place:    SlotPlace
    size:     s64
    function: u32
}

// Holds a load of the address that a call runs.
private struct SlotTarget
{
    place:    SlotPlace
    at:       u32     // The load
    function: u32
}

// Holds a call that receives the address of a slot.
private struct SlotArgument
{
    slot:     u32
    index:    u32     // Index of the argument
    function: u32     // The callee, or `NoValue`
    target:   u32     // Then the item of `targets` that gives it
}

private const MaxAddressDepth = 8       // Instructions followed from an address to its slot
private const MaxReaderSize   = 400     // Instructions of a function that receives a slot
private const MaxSteps        = 20000_u32
private const AddressBytes    = 8_s64

impl IndirectResolver
{
    // Replaces the loads whose result is known by the address of the function, and tells whether there
    // was one.
    //
    // `index` is the one of `function`, and `links` holds the calls of the module and the functions whose
    // address is taken. The code of those that reach `function` too is not read: another thread can be
    // changing it.
    mtd run(module: *const IrModule, function: *IrFunction, index: u32, links: *const CallOrder, reads: *Array!{u32}, constants: [..] const ConstantTarget = [])->bool
    {
        let code = function.code.toSlice()

        // Few functions have such calls.
        var isFound: bool
        for ref inst in code where inst.op == .CallIndirect
        {
            isFound = true
            break
        }

        if not isFound or function.slots.isEmpty() and constants.count == 0
        {
            return false
        }

        isFound = .findTargets(function, code, constants)
        if .targets.isEmpty()
        {
            return isFound
        }

        .steps = MaxSteps
        .readUses(function, code)
        for ref target in .targets
        {
            target.function = .storedAt(target.place)
        }

        .refuteTargets(module, index, links, reads)
        for target in .targets where target.function != NoValue
        {
            let load = ref code[target.at]
            load.op  = .FuncAddress
            load.a   = target.function
            load.imm = 0
            isFound  = true
        }

        return isFound
    }
}

private impl IndirectResolver
{
    // Resolve constant targets at once and collect the ones that read a stack slot.
    mtd findTargets(function: *const IrFunction, code: [..] IrInst, constants: [..] const ConstantTarget)->bool
    {
        var changed = false
        let count   = function.values.count
        reset(ref .writes, count, 0)
        reset(ref .at, count, NoValue)
        reset(ref .targetOf, count, NoValue)
        reset(ref .isEscaped, function.slots.count, false)
        .targets.clear()
        .stores.clear()
        .arguments.clear()
        for i in function.paramCount
        {
            .writes[i] = 1
        }

        for ref inst, i in code where writesValue(inst)
        {
            .writes[inst.dst] += 1
            .at[inst.dst]     = cast(u32, i)
        }

        for ref inst in code where inst.op == .CallIndirect and .writes[inst.a] == 1 and .at[inst.a] != NoValue
        {
            let load = ref code[.at[inst.a]]
            if load.op != .Load or load.type != .I64 or .targetOf[inst.a] != NoValue
            {
                continue
            }

            var place = .placeOf(code, load.a)
            if place.slot != NoValue
            {
                place.offset      += #wrap cast #bit(s64, load.imm)
                .targetOf[inst.a] = cast(u32, .targets.count)
                .targets.add(SlotTarget{place, .at[inst.a], NoValue})
            }
            else if place.isData
            {
                let offset = cast #bit(u64, place.offset) + #wrap load.imm
                let found  = Slice.findSorted(constants, offset)
                if found != Swag.U64.Max
                {
                    load.op  = .FuncAddress
                    load.a   = constants[found].index
                    load.imm = 0
                    changed  = true
                }
            }
        }

        return changed
    }

    // Returns the place that `value` is the address of.
    mtd const placeOf(code: [..] const IrInst, value: u32)->SlotPlace
    {
        var at     = value
        var offset = 0_s64
        for _ in MaxAddressDepth
        {
            if .writes[at] != 1 or .at[at] == NoValue
            {
                return {}
            }

            let inst = ref code[.at[at]]
            switch inst.op
            {
            case .SlotAddress:
                return SlotPlace{inst.a, false, offset + #wrap cast #bit(s64, inst.imm)}

            case .GlobalAddress:
                return SlotPlace{NoValue, true, offset + #wrap cast #bit(s64, inst.imm)}

            case .Copy:
                at = inst.a

            case .Add:
                let isLeft = .isConstant(code, inst.a)
                let number = isLeft ? inst.a : inst.b
                if not isLeft and not .isConstant(code, number)
                {
                    return {}
                }

                offset += #wrap cast #bit(s64, code[.at[number]].imm)
                at     = isLeft ? inst.b : inst.a

            default:
                return {}
            }
        }

        return {}
    }

    mtd const isConstant(code: [..] const IrInst, value: u32)->bool
    {
        return .writes[value] == 1 and .at[value] != NoValue and code[.at[value]].op == .Const
    }

    // Finds all that writes the slots, and what else learns their address.
    mtd readUses(function: *const IrFunction, code: [..] const IrInst)
    {
        for ref inst in code
        {
            let traits = traitsOf(inst)
            switch inst.op
            {
            case .Load:
                continue

            case .Copy, .Add:

                // The result must be followed too.
                if .placeOf(code, inst.dst).slot != NoValue
                {
                    continue
                }

            case .Store:
                .escape(code, inst.b)
                .addStore(code, inst.a, inst.imm, sizeOf(inst.type), .functionOf(code, inst.b))
                continue

            case .MemZero:
                .addStore(code, inst.a, 0, inst.imm, NoValue)
                continue

            case .MemCopy:
                .addStore(code, inst.a, 0, inst.imm, NoValue)
                continue

            case .Call, .CallIndirect:
                for k in inst.imm
                {
                    let place = .placeOf(code, function.arguments[inst.b + k])
                    if place.slot != NoValue
                    {
                        let isDirect = inst.op == .Call
                        .arguments.add(SlotArgument{place.slot, cast(u32, k), isDirect ? inst.a : NoValue, isDirect ? NoValue : .targetOf[inst.a]})
                    }
                }

                continue

            default:
                if traits & .Compares
                {
                    continue
                }
            }

            if traits & .ReadsList
            {
                for k in inst.imm
                {
                    .escape(code, function.arguments[inst.b + k])
                }

                continue
            }

            for operand in [traits & .ReadsA ? inst.a : NoValue, traits & .ReadsB ? inst.b : NoValue, traits & .ReadsImm ? cast(u32, inst.imm) : NoValue, traits & .ReadsDst ? inst.dst : NoValue]
            {
                if operand != NoValue
                {
                    .escape(code, operand)
                }
            }
        }
    }

    // Tells that the address `value` goes where it is not followed.
    mtd escape(code: [..] const IrInst, value: u32)
    {
        let place = .placeOf(code, value)
        if place.slot != NoValue
        {
            .isEscaped[place.slot] = true
        }
    }

    // Returns the function that `value` is the address of, or `NoValue`.
    mtd const functionOf(code: [..] const IrInst, value: u32)->u32
    {
        if .writes[value] != 1 or .at[value] == NoValue
        {
            return NoValue
        }

        let inst = ref code[.at[value]]
        return inst.op == .FuncAddress ? inst.a : NoValue
    }

    mtd addStore(code: [..] const IrInst, address: u32, offset, size: u64, function: u32)
    {
        var place = .placeOf(code, address)
        if place.slot != NoValue
        {
            place.offset += #wrap cast #bit(s64, offset)
            .stores.add(SlotStore{place, cast #bit(s64, size), function})
        }
    }

    // Returns the only function whose address is ever stored at `place`, or `NoValue`.
    mtd const storedAt(place: SlotPlace)->u32
    {
        var function = NoValue
        for ref store in .stores where store.place.slot == place.slot
        {
            let distance = store.place.offset - #wrap place.offset
            if distance >= AddressBytes or distance <= -store.size
            {
                continue
            }

            let isSame = function == NoValue or function == store.function
            if distance != 0 or store.size != AddressBytes or store.function == NoValue or not isSame
            {
                return NoValue
            }

            function = store.function
        }

        return function
    }

    // Drops the targets that a call could change, until those that remain agree with each other.
    mtd refuteTargets(module: *const IrModule, index: u32, links: *const CallOrder, reads: *Array!{u32})
    {
        var isDone: bool
        while not isDone
        {
            isDone = true
            for argument in .arguments where not .isEscaped[argument.slot]
            {
                let function = argument.target != NoValue ? .targets[argument.target].function : argument.function
                if function != NoValue
                {
                    reads.add(function << 2 | cast(u32, KeptRead.Output))
                }

                if function == NoValue or
                   links.cycleOf[function] == links.cycleOf[index] or
                   not .onlyReads(ref module.functions[function], argument.index)
                {
                    .isEscaped[argument.slot] = true
                    isDone = false
                }
            }

            for ref target in .targets where target.function != NoValue and .isEscaped[target.place.slot]
            {
                target.function = NoValue
                isDone = false
            }
        }
    }

    // Tells whether `callee` does nothing but read memory with the address that parameter `index` holds.
    mtd onlyReads(callee: *const IrFunction, index: u32)->bool
    {
        const MaxRounds = 3

        // Its code can be another one when it runs.
        if callee.isKept
        {
            return false
        }

        // A callee can ignore the last arguments.
        if index >= callee.paramCount
        {
            return true
        }

        let size = cast(u32, callee.code.count)
        if size > MaxReaderSize or size > .steps
        {
            return false
        }

        .steps -= size
        reset(ref .isDerived, callee.values.count, false)
        .isDerived[index] = true
        var isStable: bool
        for _ in MaxRounds
        {
            isStable = true
            for ref inst in callee.code
            {
                let traits = traitsOf(inst)
                var reads  = false
                if traits & .ReadsList
                {
                    for k in inst.imm
                    {
                        reads = reads or .isDerived[callee.arguments[inst.b + k]]
                    }

                    reads = reads or (inst.op == .CallIndirect and .isDerived[inst.a])
                }
                else
                {
                    reads = (traits & .ReadsA and .isDerived[inst.a]) or
                            (traits & .ReadsB and .isDerived[inst.b]) or
                            (traits & .ReadsImm and .isDerived[cast(u32, inst.imm)]) or
                            (traits & .ReadsDst and .isDerived[inst.dst])
                }

                if not reads or inst.op == .Load or inst.op == .MemEqual or traits & .Compares
                {
                    continue
                }

                if inst.op == .MemCopy and not .isDerived[inst.a]
                {
                    continue
                }

                if inst.op != .Add and inst.op != .Sub and inst.op != .Copy
                {
                    return false
                }

                if not .isDerived[inst.dst]
                {
                    .isDerived[inst.dst] = true
                    isStable = false
                }
            }

            if isStable
            {
                return true
            }
        }

        return false
    }
}
