#global #[Swag.StrictSafety]
#global internal
#global namespace Semantic

using Core

// Finds which variable an address shows, whatever the order of the code.
struct AddressReader
{
    #[Swag.View]
    code:   maybe *IrFunction
    firsts: Array!{u32}     // For each value, the first instruction that gives it plus one, or zero
    nexts:  Array!{u32}     // For each instruction, the next one that gives the same value plus one, or zero
}

// Tells what an address starts from.
enum AddressRoot: u8
{
    Unknown
    Slot      // Variable `index` of the function
    Param     // What the parameter `index` shows
}

// Holds an address at a known distance of its root.
struct AddressPlace
{
    root:   AddressRoot
    index:  u32
    offset: u64
}

impl AddressPlace
{
    // Returns whether two places are in the same variable, or in what the same parameter shows.
    mtd const sharesRoot(other: AddressPlace)->bool => .root == other.root and .index == other.index
}

// Holds a call through a function value whose function is known.
struct KnownCall
{
    at:       u32
    target:   u32     // Function of the module
    slot:     u32     // Variable that holds the function value, or `NoValue`
    captures: u64     // Place in it of what a closure captured
}

impl AddressReader
{
    // Reads a function, forgetting the previous one.
    mtd read(code: *IrFunction)
        where .code keeps code
        where ends .firsts
        where ends .nexts
    {
        .code = code
        .firsts.clear()
        .nexts.clear()
        .firsts.resize(code.values.count)
        .nexts.resize(code.code.count)
        for ref inst, i in code.code where writesValue(inst)
        {
            .nexts[i]         = .firsts[inst.dst]
            .firsts[inst.dst] = cast(u32, i) + 1
        }
    }

    // Returns the only instruction that gives a value, or null.
    mtd const definitionOf(value: IrValue)->maybe *const IrInst
    {
        if value < .code!.paramCount or
           value >= .firsts.count or
           .firsts[value] == 0 or
           .nexts[.firsts[value] - 1] != 0
        {
            return null
        }

        return ref .code.code[.firsts[value] - 1]
    }

    // Returns the place that an address shows.
    mtd const placeOf(address: IrValue)->AddressPlace
    {
        const MaxDepth = 32
        var at     = address
        var offset = 0_u64
        for _ in MaxDepth
        {
            if at < .code!.paramCount
            {
                return .firsts[at] == 0 ? {.Param, at, offset} : {}
            }

            let inst = .definitionOf(at)
            if not inst
            {
                return {}
            }

            switch inst.op
            {
            case .SlotAddress:
                return {.Slot, inst.a, offset + #wrap inst.imm}

            case .Copy:
                at = inst.a

            case .Add:
                let number = .definitionOf(inst.b)
                if not number or number.op != .Const
                {
                    return {}
                }

                offset += #wrap number.imm
                at     = inst.a

            default:
                return {}
            }
        }

        return {}
    }

    // Returns the function whose address a value is, or `NoValue`.
    mtd const functionOf(value: IrValue)->u32
    {
        let inst = .definitionOf(value)
        return inst and inst.op == .FuncAddress ? inst.a : NoValue
    }

    // Returns whether each use of a variable by an instruction is one that `functionIn` and `isFresh` can follow: a read, a write
    // of known bytes, or an argument. Its address stays then in the code around.
    mtd const isFollowed(inst: *IrInst, slot: AddressPlace)->bool
    {
        var result = true
        visitReads(unwrap .code, inst)
        {
            let place = .placeOf(deref operand)
            if place.sharesRoot(slot)
            {
                result = result and .isPlainUse(inst, slot)
            }
        }

        return result
    }

    // Returns whether an instruction with the address of a variable does nothing else than these uses.
    private mtd const isPlainUse(inst: *const IrInst, slot: AddressPlace)->bool
    {
        switch inst.op
        {
        case .Load, .MemZero, .MemCopy, .MemEqual, .Call, .CallIndirect, .Eq, .Ne:
            return true

        case .Store:
            let stored = .placeOf(inst.b)
            return not stored.sharesRoot(slot)

        case .Copy, .Add:
            return .placeOf(inst.dst).root == slot.root

        default:
            return false
        }
    }

    // Adds to `result` the calls through a function value that always hold the same function.
    mtd findCalls(program: *const Program, result: *Array!{KnownCall})
        where ends result
    {
        for ref inst, i in .code!.code where inst.op == .CallIndirect
        {
            let load   = .definitionOf(inst.a)
            let place  = load and load.op == .Load ? .placeOf(load.a) : AddressPlace{}
            let start  = place.root == .Slot ? place.offset + #wrap load!.imm : 0_u64
            let target = place.root == .Slot ? .functionIn(program, {.Slot, place.index, start}) : .functionOf(inst.a)
            if target == NoValue
            {
                continue
            }

            var call = KnownCall{cast(u32, i), target, NoValue, 0}
            if program.functions[program.owners[target]].isClosure
            {
                // The closure receives the bytes that follow its address, after its other arguments.
                let count = program.module.functions[target].paramCount
                let given = count == inst.imm and count != 0 and place.root == .Slot ? .placeOf(.code.arguments[inst.b + count - 1]) : AddressPlace{}
                if given.root != .Slot or
                   given.index != place.index or
                   given.offset != start + #wrap 8 or
                   program.marks[target].errorValue == count - 1
                {
                    continue
                }

                call.slot     = place.index
                call.captures = given.offset
            }

            result.add(call)
        }
    }

    // Returns the only function whose address the 8 bytes at `place` ever hold, or `NoValue`. The call `receiver` is known to receive a
    // closure there.
    mtd const functionIn(program: *const Program, place: AddressPlace, receiver = NoValue)->u32
    {
        var result = NoValue
        let end    = place.offset + #wrap 8
        for ref inst, k in .code!.code
        {
            if not .isFollowed(inst, place)
            {
                return NoValue
            }

            switch inst.op
            {
            case .Store:
                let at = .placeOf(inst.a)
                if at.root != .Slot or
                   at.index != place.index or
                   at.offset + #wrap inst.imm >= end or
                   at.offset + #wrap inst.imm + #wrap 8 <= place.offset
                {
                    continue
                }

                let function = .functionOf(inst.b)
                if function == NoValue or result != NoValue and result != function or at.offset + #wrap inst.imm != place.offset
                {
                    return NoValue
                }

                result = function

            case .MemCopy, .MemZero:
                let at = .placeOf(inst.a)
                if at.root == .Slot and
                   at.index == place.index and
                   at.offset < end and
                   at.offset + #wrap inst.imm > place.offset
                {
                    return NoValue
                }

            // A callee has the address of the whole variable only to read it, or the one of what the closure captured.
            case .Call, .CallIndirect:
                for i in cast(u32, inst.imm)
                {
                    let at = .placeOf(.code.arguments[inst.b + i])
                    if at.root == .Slot and
                       at.index == place.index and
                       at.offset != end and
                       k != receiver and
                       (inst.op != .Call or not onlyReads(program, inst.a, i))
                    {
                        return NoValue
                    }
                }

            default:
                break
            }
        }

        return result
    }

    // Adds to `result` each value that the 8 bytes at `place` can hold. Returns false when one is not known.
    mtd const valuesIn(place: AddressPlace, result: *Array!{IrValue})->bool
        where ends result
    {
        let end = place.offset + #wrap 8
        for ref inst in .code!.code where inst.op == .Store or inst.op == .MemCopy
        {
            let at    = .placeOf(inst.a)
            let start = at.offset + #wrap (inst.op == .Store ? inst.imm : 0_u64)
            let size  = inst.op == .Store ? 8_u64 : inst.imm
            if at.root != .Slot or
               at.index != place.index or
               start >= end or
               start + #wrap size <= place.offset
            {
                continue
            }

            if inst.op == .MemCopy or start != place.offset or inst.type != .I64
            {
                return false
            }

            result.add(inst.b)
        }

        return not result.isEmpty()
    }
}

// Returns whether a function of the module does nothing else with the address at its argument `index` than read there, or call the
// closure that it is.
private func onlyReads(program: *const Program, target, index: u32)->bool
{
    if target >= program.owners.count
    {
        return false
    }

    let function = program.owners[target]
    let info     = ref program.functions[function]
    let param    = paramAt(program, info, index)
    return not writesArgument(program, function, index) or
           param != NoValue and
           program.types.kindOf(program.params[info.firstParam + param].type) == .Closure or
           isBorrowGuard(program.module.functions[target].name.toString())
}
