#global internal

using Core

// Shortens the clearing of a stack variable whose first or last bytes are written before they are read.
//
// A structure is cleared as a whole, then receives a copy or its fields: only what no write covers has to
// be cleared. The search stays in one block, up to the first instruction that can read the variable.
struct ZeroTrimmer
{
    private
    {
        definitions: maybe *Definitions
        places:      Array!{SlotPlace}
        isExposed:   Array!{bool}     // The address of the slot goes elsewhere: anything can access it
        trims:       Array!{ZeroTrim}
        code:        Array!{IrInst}
    }
}

// Where an address points.
private struct SlotPlace
{
    slot:      u32 = NoValue     // Slot it points into, or `NoValue`
    offset:    s64
    isKnown:   bool     // `offset` is the only one
    isForeign: bool     // It cannot point into a slot
}

private struct ZeroTrim
{
    at: u32
    first, count: u64     // Bytes left to clear
}

private const UnitBytes = 8_u64
private const MaxUnits  = 64_u64
private const MaxSteps  = 64_u32     // Instructions visited after each clearing

impl ZeroTrimmer
{
    // Rewrites `function`, and tells whether it changed. `graph` must be built.
    mtd run(function: *IrFunction, graph: *FlowGraph)->bool
        where .code keeps function
        where .definitions keeps graph
        where function.code keeps me
        where ends .code
        where ends .isExposed
        where ends .places
        where ends .trims
        where ends function.values
    {
        .definitions = graph.describeValues(function)
        .findPlaces(function)
        .findExposed(function)
        .trims.clear()
        for ref block in function.blocks
        {
            for at in block.first until block.first + block.count where function.code[at].op == .MemZero
            {
                .trim(function, at, block.first + block.count)
            }
        }

        if .trims.count == 0
        {
            return false
        }

        .rewrite(function)
        return true
    }
}

private impl ZeroTrimmer
{
    mtd findPlaces(function: *IrFunction)
    {
        reset(ref .places, function.values.count, SlotPlace{})
        for i in function.paramCount where not .definitions!.isVariable[i]
        {
            .places[i].isForeign = true
        }

        for ref inst in function.code where writesValue(inst) and not .definitions!.isVariable[inst.dst]
        {
            switch inst.op
            {
            case .SlotAddress:
                .places[inst.dst] = {slot: inst.a, offset: cast #bit (s64, inst.imm), isKnown: true}

            case .GlobalAddress:
                .places[inst.dst].isForeign = true

            case .Copy:
                .places[inst.dst] = .places[inst.a]

            case .Add:
                let isLeft = .places[inst.a].slot != NoValue or .places[inst.a].isForeign
                var place  = .places[isLeft ? inst.a : inst.b]
                let other  = .definitions!.at[isLeft ? inst.b : inst.a]
                let isStep = other != NoValue and
                             function.code[other].op == .Const and
                             not .definitions.isVariable[function.code[other].dst]
                if isStep
                {
                    place.offset += #wrap cast #bit (s64, function.code[other].imm)
                }
                else
                {
                    place.isKnown   = false
                    place.isForeign = false
                }

                .places[inst.dst] = place

            default:
                break
            }
        }
    }

    // An address computed from another one is followed only when it points into the same slot.
    mtd findExposed(function: *IrFunction)
    {
        reset(ref .isExposed, function.slots.count, false)
        for ref inst in function.code
        {
            switch inst.op
            {
            case .SlotAddress:
                if .definitions!.isVariable[inst.dst]
                {
                    .isExposed[inst.a] = true
                }

            case .Copy, .Add:
                let slot = .places[inst.dst].slot
                .exposeUnless(inst.a, slot)
                if inst.op == .Add
                {
                    .exposeUnless(inst.b, slot)
                }

            case .Load, .MemEqual, .MemZero, .MemCopy:
                break

            case .Store:
                .exposeUnless(inst.b, NoValue)

            default:
                visitReads(function, inst)
                {
                    .exposeUnless(deref operand, NoValue)
                }
            }
        }
    }

    mtd exposeUnless(value, slot: u32)
    {
        let from = .places[value].slot
        if from != NoValue and from != slot
        {
            .isExposed[from] = true
        }
    }

    // Finds what the writes after the clearing at `at` leave to clear.
    mtd trim(function: *IrFunction, at, end: u32)
    {
        let zero  = function.code[at]
        let place = .places[zero.a]
        let units = zero.imm / UnitBytes
        if place.slot == NoValue or
           not place.isKnown or
           units == 0 or
           units > MaxUnits or
           zero.imm % UnitBytes != 0
        {
            return
        }

        let all     = Swag.U64.Max >> (MaxUnits - units)
        var covered = 0_u64
        for i in at + 1 until Swag.min(end, at + 1 + MaxSteps)
        {
            if not .follow(ref function.code[i], place, units, ref covered)
            {
                break
            }
        }

        let left = all & ~covered
        if left == 0
        {
            .trims.add({at, 0, 0})
            return
        }

        let first = Swag.trailingZeros(left)
        let last  = MaxUnits - Swag.leadingZeros(left)
        if last - first < units
        {
            .trims.add({at, first * UnitBytes, (last - first) * UnitBytes})
        }
    }

    // Adds to `covered` what `inst` writes, or returns false when it can read what was cleared.
    mtd follow(inst: *const IrInst, place: SlotPlace, units: u64, covered: *u64)->bool
    {
        switch inst.op
        {
        case .Load:
            return not .canRead(inst.a, place.slot)

        case .Store:
            deref covered |= .unitsOf(inst.a, inst.imm, sizeOf(inst.type), place, units)

        case .MemZero:
            deref covered |= .unitsOf(inst.a, 0, inst.imm, place, units)

        case .MemCopy:
            if .canRead(inst.b, place.slot)
            {
                return false
            }

            deref covered |= .unitsOf(inst.a, 0, inst.imm, place, units)

        default:
            return (traitsOf(inst) & (.Effect | .LoadsMemory | .Ends | .Divides)) == .Zero
        }

        return true
    }

    mtd canRead(address, slot: u32)->bool
    {
        let place = .places[address]
        return place.slot != NoValue ? place.slot == slot : .isExposed[slot] and not place.isForeign
    }

    // Returns the units of the clearing at `place` that a write of `size` bytes, `step` after `address`, covers entirely.
    mtd unitsOf(address: u32, step, size: u64, place: SlotPlace, units: u64)->u64
    {
        let target = .places[address]
        if target.slot != place.slot or
           not target.isKnown or
           size < UnitBytes or
           size > MaxUnits * UnitBytes
        {
            return 0
        }

        let start = target.offset + #wrap cast #bit (s64, step) - #wrap place.offset
        if start < 0 or start >= cast(s64, units * UnitBytes)
        {
            return 0
        }

        let first = (cast(u64, start) + UnitBytes - 1) / UnitBytes
        let last  = Swag.min((cast(u64, start) + size) / UnitBytes, units)
        return last <= first ? 0 : (Swag.U64.Max >> (MaxUnits - (last - first))) << cast(u32, first)
    }

    mtd rewrite(function: *IrFunction)
    {
        .code.clear()
        var next = 0_u64
        for ref block in function.blocks
        {
            let first = cast(u32, .code.count)
            for at in block.first until block.first + block.count
            {
                var inst = function.code[at]
                if next == .trims.count or .trims[next].at != at
                {
                    .code.add(inst)
                    continue
                }

                let trim = .trims[next]
                next += 1
                if trim.count == 0
                {
                    continue
                }

                let place   = .places[inst.a]
                let address = function.addValue(.I64)
                let offset  = cast #bit (u64, place.offset) + #wrap trim.first
                .code.add(IrInst{op: .SlotAddress, type: .I64, dst: address, a: place.slot, position: inst.position, imm: offset})
                inst.a   = address
                inst.imm = trim.count
                .code.add(inst)
            }

            deref block = IrBlock{first, cast(u32, .code.count) - first}
        }

        swap(ref function.code, ref .code)
    }
}

// Tells whether a write can follow a clearing in `function`, before anything is built.
func hasZeroToTrim(function: *IrFunction)->bool
{
    if function.slots.count == 0
    {
        return false
    }

    var steps = 0_u32     // Instructions left to visit after the last clearing
    for ref inst in function.code
    {
        if inst.op == .MemZero
        {
            if steps != 0
            {
                return true
            }

            steps = MaxSteps + 1
        }
        else if steps == 0
        {
            continue
        }

        steps -= 1
        if inst.op == .Store or inst.op == .MemCopy
        {
            return true
        }

        if traitsOf(inst) & (.Effect | .Ends) and inst.op != .MemZero
        {
            steps = 0
        }
    }

    return false
}
