#global internal
#global namespace Semantic

using Core, Swag

// A sort takes a value out of a block, shifts the others, and puts it back. Until then, the block has its place in a variable of the
// function, and the object of the block is still the only owner: nothing has ended. Such a move is not an event. The other rules stay:
// a place without a value cannot be read or left so, and a call that ends what the value owns ends it for every view.
//
// A variable is such a place when it takes its values from the elements of one block that a parameter gives, and does nothing with them
// but put them back there. It is released only when it is empty on every way to there, which ends nothing.

// What the variables of a function hold for the elements of a block.
private const NotHeld = NoValue - 1

// A move into a variable that holds for a block, or out of it.
struct StayTake
{
    at:     u32     // Index of the instruction
    slot:   u32
    isInto: bool
}

impl MemoryChecker
{
    // Marks the move of an element of the block of a parameter to another one, to a variable or back.
    private mtd readStay(mark: *const TakeMark, from, into: IrValue)
    {
        let move = .events.backPtr()
        let type = move.place.type
        if type == Native.Invalid
        {
            return
        }

        let source = .blockOfElement(from, mark.sourceOffset, mark.size, type)
        let target = .blockOfElement(into, mark.targetOffset, mark.size, type)
        let taken  = .wholeVariable(from, mark.sourceOffset, mark.size, type)
        let given  = .wholeVariable(into, mark.targetOffset, mark.size, type)
        if source != NoValue and source == target
        {
            move.isStay = true
        }
        else if source != NoValue and given != NoValue
        {
            move.isStay = true
            move.stayIn = given
            .holdFor(given, source)
            .stayTakes.add({move.at, given, true})
        }
        else if target != NoValue and taken != NoValue
        {
            move.isStay = true
            move.stayIn = taken
            .holdFor(taken, target)
            .stayTakes.add({move.at, taken, false})
        }
        else
        {
            if taken != NoValue
            {
                .holdFor(taken, NotHeld)
            }

            if given != NoValue
            {
                .holdFor(given, NotHeld)
            }
        }
    }

    // Returns whether a variable only holds values for a block, which still owns them.
    private mtd const holdsForBlock(slot: u32)->bool => .stayBlocks[slot] != NoValue and .stayBlocks[slot] != NotHeld

    private mtd holdFor(slot, block: u32)
    {
        let held = .stayBlocks[slot]
        .stayBlocks[slot] = held == NoValue or held == block ? block : NotHeld
    }

    // Returns the parameter whose block has the element of this type that an address leads to, or `NoValue`.
    private mtd blockOfElement(address: IrValue, offset, size: u64, type: TypeId)->u32
    {
        let base = .baseOf[address]
        if base >= (unwrap .code).paramCount or
           .writes[base] != 0 or
           .regionOf[base] == NoValue or
           .graph.find(.regionOf[base]) != .graph.find(.regionOf[address]) or
           size != .program!.types.sizeOf(type) or
           hasCases(unwrap .program, type, 0)
        {
            return NoValue
        }

        let region = .graph.find(.regionOf[address])
        return .graph.regions[region].type == type and .placeAt(address, offset, size).first == 0 ? base : NoValue
    }

    // Returns the variable of this type that an address is the start of, or `NoValue`.
    private mtd wholeVariable(address: IrValue, offset, size: u64, type: TypeId)->u32
    {
        let slot = .slotOf[address]
        if slot == NoValue or offset != 0 or size != .program!.types.sizeOf(type) or (unwrap .code).slots[slot].size != size
        {
            return NoValue
        }

        return slot
    }

    // Returns the variable that an address is in, or `NoValue`.
    private mtd const variableBehind(address: IrValue)->u32
    {
        if address == NoValue
        {
            return NoValue
        }

        let base = .baseOf[address]
        return base == NoValue ? .slotOf[address] : .slotOf[base]
    }

    // Removes the moves that leave the value to its block, once all the code tells what the variables do with their values.
    private mtd keepStays()
    {
        var isStay: bool
        for ref event in .events
        {
            isStay = isStay or event.isStay
        }

        if not isStay
        {
            return
        }

        .findCopiesOut()
        .findReleases()
        var ends:  Array!{u32}
        var count = 0_u64
        for i in .events.count
        {
            let event = .events[i]
            if event.isStay and (event.stayIn == NoValue or .stayBlocks[event.stayIn] != NotHeld)
            {
                continue
            }

            // Releasing a variable that is empty ends nothing.
            if event.kind == .Drops
            {
                let slot = .variableBehind(event.place.base)
                if slot != NoValue and .stayBlocks[slot] != NoValue and .stayBlocks[slot] != NotHeld
                {
                    ends.add(event.at)
                    continue
                }
            }

            .events[count] = event
            count         += 1
        }

        .events.resize(count)

        // No clause says these ends.
        count = 0
        for drop in .drops where not ends.contains(drop.at)
        {
            .drops[count] = drop
            count        += 1
        }

        .drops.resize(count)
    }

    // Refuses the variables that can be released while they hold a value: it would end what the views of the block show.
    private mtd findReleases()
    {
        // A bit for each variable that can hold, by instruction.
        const MaxHeld = 64_u32
        let code = unwrap .code
        var into, out, released: Array!{u64}
        into.resize(code.code.count + 1)
        out.resize(code.code.count + 1)
        released.resize(code.code.count + 1)
        var isReleased: bool
        for ref event in .events where event.kind == .Drops
        {
            let slot = .variableBehind(event.place.base)
            if slot == NoValue or .stayBlocks[slot] == NoValue
            {
                continue
            }

            if slot >= MaxHeld
            {
                .holdFor(slot, NotHeld)
                continue
            }

            released[event.at] |= 1_u64 << slot
            isReleased         = true
        }

        if not isReleased
        {
            return
        }

        // Any other code that can write in a variable fills it too: all but the constants that give it its default value again.
        for ref inst, i in code.code
        {
            into[i] |= .filledBy(inst)
        }

        for take in .stayTakes where take.slot < MaxHeld
        {
            if take.isInto
            {
                into[take.at] |= 1_u64 << take.slot
            }
            else
            {
                out[take.at] |= 1_u64 << take.slot
            }
        }

        // What each block can hold when it starts, until no turn of a loop adds to it.
        var entry: Array!{u64}
        entry.resize(code.blocks.count)
        var isChanged = true
        while isChanged
        {
            isChanged = false
            for ref block, b in code.blocks
            {
                var held = entry[b]
                for at in block.first until block.first + block.count
                {
                    var bad = released[at] & held
                    while bad != 0
                    {
                        .holdFor(cast(u32, Math.trailingZeros(bad)), NotHeld)
                        bad &= bad - 1
                    }

                    held = held & ~out[at] | into[at]
                }

                var next = successorsOf(ref code.code[block.first + block.count - 1])
                .takeApartEdge(block, ref next.first, ref next.second)
                for goal in [next.first, next.second] where goal != NoValue
                {
                    if entry[goal] | held != entry[goal]
                    {
                        entry[goal] |= held
                        isChanged    = true
                    }
                }
            }
        }
    }

    // Removes the edge that a move takes when its two places are one, which a variable and another place never are.
    private mtd const takeApartEdge(block: IrBlock, first, second: *u32)
    {
        let code = unwrap .code
        let last = ref code.code[block.first + block.count - 1]
        if last.op != .Branch
        {
            return
        }

        for at in block.first until block.first + block.count
        {
            let test = ref code.code[at]
            if test.dst != last.dst or test.op != .Eq and test.op != .Ne or not .isAddress(test.a) or not .isAddress(test.b)
            {
                continue
            }

            let left  = .variableBehind(test.a)
            let right = .variableBehind(test.b)
            if left != right and (left != NoValue and .stayBlocks[left] != NoValue or right != NoValue and .stayBlocks[right] != NoValue)
            {
                deref (test.op == .Eq ? first : second) = NoValue
            }
        }
    }

    // Returns the bit of each variable that an instruction can give a value to.
    private mtd filledBy(inst: IrInst)->u64
    {
        switch inst.op
        {
        case .Store, .AtomicStore:
            return .constants[inst.b] != AnyOffset or .isConstant(inst.b) ? 0_u64 : .heldBit(inst.a)

        case .MemCopy:
            return .isConstant(inst.b) ? 0_u64 : .heldBit(inst.a)

        case .Call, .CallHost, .CallIndirect:
            // A release fills nothing, and the guards of the runtime that follow the accesses write nothing of the program.
            if .isReleaseOrGuard(inst)
            {
                return 0
            }

            var result = 0_u64
            for arg in rangeOf(ref (unwrap .code).arguments, inst.b, inst.imm)
            {
                result |= .heldBit(arg)
            }

            return result

        default:
            return 0
        }
    }

    private mtd const isReleaseOrGuard(inst: IrInst)->bool
    {
        if inst.op != .Call
        {
            return false
        }

        let callee = .signatures!.calledBy(ref inst)
        if callee == NoValue
        {
            return false
        }

        let program = unwrap .program
        let symbol  = program.functions[callee].symbol
        let name    = symbol != 0 ? program.names.get(program.symbols[symbol].name) : ""
        return program.functions[callee].hook & .Drop or name == "opDrop" or
               .signatures.of(callee).isRuntime and Utf8.startsWith(name, "__guard")
    }

    // Returns whether an address is that of a constant, which owns nothing.
    private mtd isConstant(address: IrValue)->bool => .isAddress(address) and .graph.isFixed(.graph.find(.regionOf[address]))

    private mtd const heldBit(address: IrValue)->u64
    {
        if not .isAddress(address)
        {
            return 0
        }

        let slot = .variableBehind(address)
        return slot < 64 and .stayBlocks[slot] != NoValue ? 1_u64 << slot : 0_u64
    }

    // Refuses the variables whose bytes go elsewhere without a move: a result, a copy or a store out of the block that they hold for.
    private mtd findCopiesOut()
    {
        let code = unwrap .code
        var read: Array!{u32}
        reset(ref read, .regionOf.count, NoValue)
        for ref inst, i in code.code
        {
            switch inst.op
            {
            case .Load:
                let slot = .variableBehind(inst.a)
                if slot != NoValue and .stayBlocks[slot] != NoValue
                {
                    read[inst.dst] = slot
                }

            case .Copy:
                if read[inst.a] != NoValue
                {
                    read[inst.dst] = read[inst.a]
                }

            case .Store:
                if read[inst.b] != NoValue
                {
                    .judgeCopyOut(read[inst.b], inst.a)
                }

            case .MemCopy:
                let slot = .variableBehind(inst.b)
                if slot != NoValue and .stayBlocks[slot] != NoValue and not .isDuplicated(i + 1, inst.a)
                {
                    .judgeCopyOut(slot, inst.a)
                }

            case .Return:
                if inst.a != NoValue and read[inst.a] != NoValue
                {
                    .holdFor(read[inst.a], NotHeld)
                }

            default:
                break
            }
        }
    }

    // A copy that the hook of the type completes, as for an array given to an inline function, owns what it shows: it takes nothing from
    // the value.
    private mtd const isDuplicated(at: u64, target: IrValue)->bool
    {
        let code = unwrap .code
        if at >= code.code.count or target == NoValue
        {
            return false
        }

        let inst = ref code.code[at]
        if inst.op != .Call or inst.imm != 1 or .variableBehind(code.arguments[inst.b]) != .variableBehind(target)
        {
            return false
        }

        let callee = .signatures!.calledBy(inst)
        if callee == NoValue
        {
            return false
        }

        let program = unwrap .program
        let symbol  = program.functions[callee].symbol
        return program.functions[callee].hook & LifetimeFlags.PostCopy or symbol != 0 and program.names.get(program.symbols[symbol].name) == "opPostCopy"
    }

    private mtd judgeCopyOut(slot: u32, target: IrValue)
    {
        let block = .stayBlocks[slot]
        if block == NotHeld or .variableBehind(target) == slot or target != NoValue and .baseOf[target] == block
        {
            return
        }

        .holdFor(slot, NotHeld)
    }
}
