#global internal

using Core

// Shortens the clearing of a stack variable whose first or last bytes are written before they are read.
//
// A structure is cleared as a whole, then receives a copy or its fields: only what no write covers has to
// be cleared. The search stays in one block, up to the first instruction that can read the variable, and goes on in the
// loop that follows when it has a single block: an array is often declared, then filled from its first element on.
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

// Bytes that a loop writes, from the first one of the clearing.
private struct LoopFill
{
    first, end: s64
    covered:    u64     // Whole units of earlier, disjoint rows
    after:      u32 = NoValue     // Exit when no turn could read the cleared slot
}

private struct FillCounter
{
    index:        u32 = NoValue
    next:         u32
    first, limit: u64
}

private const UnitBytes = 8_u64
private const MaxUnits  = 64_u64
private const MaxSteps  = 96_u32     // Instructions visited after each clearing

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
                .trim(function, at, block)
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
    mtd trim(function: *IrFunction, at: u32, block: *const IrBlock)
    {
        let zero  = function.code[at]
        let place = .places[zero.a]

        // Without units, only a loop that writes all the bytes matters.
        let isCut = zero.imm % UnitBytes != 0 or zero.imm > MaxUnits * UnitBytes
        let units = isCut ? 0 : zero.imm / UnitBytes
        if place.slot == NoValue or not place.isKnown
        {
            return
        }

        // A transform can write an intermediate array first and then fill
        // the output in a second loop. Follow only a proven read-free exit.
        var covered   = 0_u64
        var current   = block
        var firstInst = at + 1
        for _ in 2
        {
            let end = current.first + current.count
            var i   = firstInst
            while i < Swag.min(end, firstInst + MaxSteps) and .follow(ref function.code[i], place, units, ref covered)
            {
                i += 1
            }

            if i != end - 1 or function.code[i].op != .Jump
            {
                break
            }

            let fill = .fillOf(function, function.code[i].a, current, place, units)
            if fill.first <= 0 and fill.end >= cast(s64, zero.imm)
            {
                .trims.add({at, 0, 0})
                return
            }

            if fill.after == NoValue
            {
                break
            }

            covered   |= fill.covered | unitsBetween(fill.first, fill.end, units)
            current   = ref function.blocks[fill.after]
            firstInst = current.first
        }

        if units == 0
        {
            return
        }

        let all  = Swag.U64.Max >> (MaxUnits - units)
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
        return unitsBetween(start, start + #wrap cast(s64, size), units)
    }

    mtd counterOf(function: *IrFunction, header: u32, before, block: *const IrBlock)->FillCounter
    {
        const MaxTurns = 1_u64 << 20

        // The loop counts by one up to a constant.
        let end  = block.first + block.count
        let last = function.code[end - 1]
        if last.op != .Branch or last.a != header or last.b == header
        {
            return FillCounter{}
        }

        let test = .instOf(function, last.dst, block.first, end)
        if test == null or
           not (test.op == .LtU or test.op == .LtS or test.op == .Ne) or
           sizeOf(test.type) < 4
        {
            return FillCounter{}
        }

        // The loop can update the index in place and compare that same value.
        let direct = .definitions!.isVariable[test.a]
        let update = direct ? .lastWrite(function, test.a, block.first, end) : NoValue
        if direct and (update == NoValue or function.code[update].a != test.a or update >= .definitions.at[last.dst])
        {
            return FillCounter{}
        }

        let sum   = direct ? ref function.code[update] : .instOf(function, test.a, block.first, end)
        let limit = .constantOf(function, test.b)
        if sum == null or sum.op != .Add or .constantOf(function, sum.b) != 1 or limit > MaxTurns
        {
            return FillCounter{}
        }

        let index = sum.a
        let from  = .lastWrite(function, index, before.first, before.first + before.count)
        let next  = .lastWrite(function, index, block.first, end)
        if from == NoValue or
           next == NoValue or
           not direct and
           (function.code[next].op != .Copy or function.code[next].a != test.a)
        {
            return FillCounter{}
        }

        let first = function.code[from].op == .Copy ? .constantOf(function, function.code[from].a) : Swag.U64.Max
        if first >= limit
        {
            return FillCounter{}
        }

        return FillCounter{index, next, first, limit}
    }

    // A row address is the slot base plus a multiple of the outer index.
    // Successive rows must touch or overlap for the full range to be written.
    mtd extendRows(function: *IrFunction, value: u32, place: SlotPlace, top: *const IrBlock, outer: FillCounter, part: *LoopFill)->bool
    {
        let end = top.first + top.count
        let row = .instOf(function, value, top.first, end)
        if row == null or row.op != .Add or part.end <= part.first
        {
            return false
        }

        for swapped in [false, true]
        {
            let base = .places[swapped ? row.b : row.a]
            if base.slot != place.slot or not base.isKnown
            {
                continue
            }

            let step = .stepOf(function, swapped ? row.a : row.b, outer.index, top.first, end)
            if step == 0 or step > part.end - part.first
            {
                return false
            }

            part.first += #wrap cast(s64, outer.first) * step
            part.end   += #wrap cast(s64, outer.limit - 1) * step
            return true
        }

        return false
    }

    // The clearing can go straight to a loop or to a row setup, inner loop and outer latch.
    // Neither loop can read the cleared slot or change the outer counter before the latch.
    mtd fillOf(function: *IrFunction, header: u32, before: *const IrBlock, place: SlotPlace, units: u64)->LoopFill
    {
        let top    = ref function.blocks[header]
        let last   = function.code[top.first + top.count - 1]
        let nested = last.op == .Jump
        let body   = nested ? last.a : header
        let block  = ref function.blocks[body]
        let end    = block.first + block.count
        let inner  = .counterOf(function, body, nested ? top : before, block)
        if inner.index == NoValue
        {
            return LoopFill{}
        }

        let index = inner.index
        let next  = inner.next
        var after = function.code[end - 1].b
        var outer: FillCounter
        if nested
        {
            let tail = ref function.blocks[after]
            after = function.code[tail.first + tail.count - 1].b
            outer = .counterOf(function, header, before, tail)
            if outer.index == NoValue or outer.index == index
            {
                return LoopFill{}
            }

            var unused: u64
            for section in [top, tail]
            {
                for at in section.first until section.first + section.count - 1
                {
                    let inst = ref function.code[at]
                    if not .follow(inst, place, 0, ref unused) or
                       writesValue(inst) and
                       inst.dst == outer.index and
                       at != outer.next
                    {
                        return LoopFill{}
                    }
                }
            }
        }

        // A single instruction writes the counter, and the addresses read it before that.
        var fill:    LoopFill
        var ignored: u64
        for at in block.first until end - 1
        {
            let inst = ref function.code[at]
            if not .follow(inst, place, 0, ref ignored) or
               writesValue(inst) and
               (inst.dst == index or inst.dst == outer.index) and
               at != next
            {
                return LoopFill{}
            }

            if inst.op != .Store
            {
                continue
            }

            let address = .instOf(function, inst.a, block.first, next)
            if address == null or address.op != .Add
            {
                continue
            }

            for isSwapped in [false, true]
            {
                let value = isSwapped ? address.b : address.a
                let base  = .places[value]
                let size  = cast(s64, sizeOf(inst.type))
                let step  = .stepOf(function, isSwapped ? address.a : address.b, index, block.first, next)
                if base.slot != place.slot or step == 0 or step > size
                {
                    continue
                }

                let start = base.offset + #wrap cast #bit (s64, inst.imm) - #wrap place.offset
                var part  = LoopFill{start + #wrap cast(s64, inner.first) * step, start + #wrap cast(s64, inner.limit - 1) * step + #wrap size}
                if not base.isKnown
                {
                    if outer.index == NoValue or not .extendRows(function, value, place, top, outer, ref part)
                    {
                        continue
                    }
                }

                if part.end <= part.first
                {
                    continue
                }

                // An unrolled loop can fill several adjacent rows with the same counter.
                if fill.end > fill.first and part.first <= fill.end and part.end >= fill.first
                {
                    fill.first = Swag.min(fill.first, part.first)
                    fill.end   = Swag.max(fill.end, part.end)
                }
                else
                {
                    fill.covered |= unitsBetween(fill.first, fill.end, units)
                    fill.first   = part.first
                    fill.end     = part.end
                }
            }
        }

        fill.after = after
        return fill
    }

    // Returns the only instruction that writes `value`, when it is one of those from `first` until `end`.
    mtd instOf(function: *IrFunction, value, first, end: u32)->maybe *const IrInst
    {
        let at = .definitions!.at[value]
        return .definitions.isVariable[value] or at == NoValue or at < first or at >= end ? null : ref function.code[at]
    }

    // Returns the number that `value` always is, or the largest one.
    mtd constantOf(function: *IrFunction, value: u32)->u64
    {
        let inst = .instOf(function, value, 0, cast(u32, function.code.count))
        return inst != null and inst.op == .Const ? inst.imm : Swag.U64.Max
    }

    mtd lastWrite(function: *IrFunction, value, first, end: u32)->u32
    {
        var result = NoValue
        for at in first until end where writesValue(ref function.code[at]) and function.code[at].dst == value
        {
            result = at
        }

        return result
    }

    // Returns how much `offset` grows when `index` grows by one, or zero when it is not a product of it. What computes it
    // is from `first` until `end`.
    mtd stepOf(function: *IrFunction, offset, index, first, end: u32)->s64
    {
        const MaxStep = 1024

        var step  = 1_s64
        var value = offset
        while value != index
        {
            let inst = .instOf(function, value, first, end)
            if inst == null
            {
                return 0
            }

            let factor = inst.op == .Shl or inst.op == .Mul ? .constantOf(function, inst.b) : 0
            switch inst.op
            {
            case .ExtendU, .ExtendS:           break
            case .Shl where factor < 10:       step <<= cast(u32, factor)
            case .Mul where factor <= MaxStep: step *= cast(s64, factor)
            default: return 0
            }

            if step > MaxStep
            {
                return 0
            }

            value = inst.a
        }

        return step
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

// Returns the units among the `units` first ones that the bytes from `first` until `end` cover entirely.
private func unitsBetween(first, end: s64, units: u64)->u64
{
    if first < 0 or end <= first or first >= cast(s64, units * UnitBytes)
    {
        return 0
    }

    let start = (cast(u64, first) + UnitBytes - 1) / UnitBytes
    let last  = Swag.min(cast(u64, end) / UnitBytes, units)
    return last <= start ? 0 : (Swag.U64.Max >> (MaxUnits - (last - start))) << cast(u32, start)
}

// Tells whether a write can follow a clearing in `function`, before anything is built.
func hasZeroToTrim(function: *const IrFunction)->bool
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
        if inst.op == .Store or inst.op == .MemCopy or inst.op == .Jump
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
