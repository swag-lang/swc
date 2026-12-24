#global internal
#global namespace Semantic

using Core

// Finds the reads of memory that give the same value, and the computations made again on the same values.
//
// [[Compiler.GuardProver]] knows what a value is, and nothing of memory. In a copy of the code that nobody runs, each value that
// an earlier instruction already has becomes a copy of this one. What memory holds is forgotten at each write that can
// reach it, and at each call that does not promise to write nothing.
struct MemoryReader
{
    private
    {
        code:     maybe *IrFunction
        graph:    maybe *const FlowGraph
        writes:   maybe *const Array!{CallWrite}     // What each call can write
        states:   [..] const AllocatorMark = []      // Where the allocators are
        inState:  Array!{bool}                // Values that come from what an allocator holds
        firsts:   Array!{u32}                 // For each value, the first instruction that gives it plus one, or zero
        nexts:    Array!{u32}                 // For each instruction, the next one that gives the same value plus one, or zero
        same:     Array!{IrValue}             // For each value given once, the one that it is a copy of
        shared:   Array!{bool}                // Slots whose address is known elsewhere than in the reads and the writes
        blockOf:  Array!{u32}                 // Block of each instruction
        killers:  Array!{u32}                 // Instructions that write memory, in the order of the code
        firstOf:  Array!{u32}                 // First of them in each block, with one block more
        entries:  Array!{Entry}
        heads:    HashTable!{u64, u32}        // Last entry of each key plus one
        between:  Array!{u32}                 // Blocks between two instructions
        isMarked: Array!{bool}                // The same, by block
        from:     u32                         // Block that `between` starts from
        goal:     u32                         // Block that it goes to, or `NoValue` when it is not known
        steps:    u32                         // What can still be looked at
    }
}

// Tells what a call can write of what its caller reads. The first 64 arguments have a bit.
struct CallWrite
{
    isAll: bool     // Everything that others see
    lent:  u64      // Arguments that it only reads
    given: u64      // Arguments that tell where its result and its error go
}

// Remembers a value that an instruction gives, or that memory has after it.
private struct Entry
{
    inst:   IrInst      // The computation, on the values that `same` tells
    place:  Place       // What a read is about
    at:     u32
    holder: IrValue     // Value that has the result, which never changes
    next:   u32         // Entry before it with the same key plus one, or zero
}

private enum PlaceKind: u8
{
    Value      // The address is the one that value `index` holds
    Slot       // Variable `index` of the function
    Global     // The data of the program
}

// Tells where an address is.
private struct Place
{
    kind:    PlaceKind
    index:   u32
    isExact: bool     // `offset` is known
    offset:  s64
    size:    u64
    isState: bool    // It belongs to an allocator, and each call can change it
}

private const AnySize  = 0x4000_0000_u64
private const MaxSteps = 4_000_000_u32
private const MaxLinks = 32

impl MemoryReader
{
    // Writes copies in `code` for what is known already. `writes` has one entry for each instruction.
    mtd run(code: *IrFunction, graph: *const FlowGraph, writes: *const Array!{CallWrite}, states: [..] const AllocatorMark)
    {
        .states = states
        .inState.clear()
        .inState.resize(code.values.count)
        .code   = code
        .graph  = graph
        .writes = writes
        .steps  = MaxSteps
        .goal   = NoValue
        .readValues()
        .findShared()
        .findKillers()
        .entries.clear()
        .heads.clear()
        .between.clear()
        .isMarked.clear()
        .isMarked.resize(code.blocks.count)
        for block in graph.order
        {
            let range = code.blocks[block]
            for at in range.first until range.first + range.count
            {
                .visit(at)
            }
        }

        .code   = null
        .graph  = null
        .writes = null
        .states = []
    }
}

private impl MemoryReader
{
    mtd readValues()
    {
        let code = unwrap .code
        .firsts.clear()
        .nexts.clear()
        .same.clear()
        .blockOf.clear()
        .firsts.resize(code.values.count)
        .nexts.resize(code.code.count)
        .blockOf.resize(code.code.count)
        for i in code.values.count
        {
            .same.add(cast(u32, i))
        }

        for block in (unwrap .graph).order
        {
            let range = code.blocks[block]
            for at in range.first until range.first + range.count
            {
                .blockOf[at] = block
                let inst = ref code.code[at]
                if writesValue(inst)
                {
                    .nexts[at]        = .firsts[inst.dst]
                    .firsts[inst.dst] = at + 1
                }
            }
        }
    }

    // Returns whether a value has one definition, which gives it before each of its reads.
    mtd const isFixed(value: IrValue)->bool
    {
        let first = .firsts[value]
        return value < .code!.paramCount ? first == 0 : first != 0 and .nexts[first - 1] == 0
    }

    // Returns the only instruction that gives a value, or null.
    mtd const definitionOf(value: IrValue)->maybe *const IrInst
    {
        return value >= .code!.paramCount and .isFixed(value) ? ref .code.code[.firsts[value] - 1] : null
    }

    // Returns the place that an address and an offset show.
    mtd const placeOf(address: IrValue, offset, size: u64)->Place
    {
        const MaxDepth = 16
        var result = Place{index: address, isExact: true, offset: cast #bit (s64, offset), size: size}
        for _ in MaxDepth
        {
            result.index = .same[result.index]
            let before = result
            let inst   = .definitionOf(result.index)
            if not inst
            {
                break
            }

            switch inst.op
            {
            case .SlotAddress:
                result.kind   = .Slot
                result.index  = inst.a
                result.offset += #wrap cast #bit (s64, inst.imm)
                return result

            case .GlobalAddress:
                result.kind   = .Global
                result.index  = 0
                result.offset += #wrap cast #bit (s64, inst.imm)
                return result

            case .Copy:
                break

            case .Add, .Sub:
                let number = .definitionOf(.same[inst.b])
                if number and number.op == .Const
                {
                    let change = cast #bit (s64, number.imm)
                    result.offset = inst.op == .Add ? result.offset + #wrap change : result.offset - #wrap change
                }
                else if inst.op == .Add and .startsKnown(inst.a)
                {
                    result.isExact = false
                }
                else
                {
                    return result
                }

            default:
                return result
            }

            // What comes from a variable is what it had at this moment.
            if not .isFixed(inst.a)
            {
                return before
            }

            result.index = inst.a
        }

        return result
    }

    // Returns whether an address starts from a variable of the function or from the data of the program.
    mtd const startsKnown(address: IrValue)->bool
    {
        const MaxDepth = 16
        var at = address
        for _ in MaxDepth
        {
            let inst = .definitionOf(.same[at])
            if not inst
            {
                return false
            }

            switch inst.op
            {
            case .SlotAddress, .GlobalAddress: return true
            case .Copy, .Add, .Sub:            at = inst.a
            default:                           return false
            }
        }

        return false
    }

    // Finds the variables whose address goes somewhere else than in a read, a write or another address.
    mtd findShared()
    {
        let code = unwrap .code
        .shared.clear()
        .shared.resize(code.slots.count)
        for block in (unwrap .graph).order
        {
            let range = code.blocks[block]
            for at in range.first until range.first + range.count
            {
                let inst = ref code.code[at]
                switch inst.op
                {
                case .Load, .MemZero, .MemEqual, .MemCopy, .Eq, .Ne, .LtU, .LeU:
                    continue

                // What the callee only reads, or gives back as its result, does not change after the call.
                case .Call:
                    let call = ref .writes![at]
                    for i in inst.imm where not hasBit(call.lent | call.given, i)
                    {
                        .share(code.arguments[inst.b + i])
                    }

                    continue

                case .Copy, .Add, .Sub:
                    if .isFixed(inst.dst)
                    {
                        .share(inst.op == .Copy ? NoValue : inst.b)
                        continue
                    }

                case .Store:
                    .share(inst.b)
                    continue

                default:
                    break
                }

                visitReads(code, inst)
                {
                    .share(deref operand)
                }
            }
        }
    }

    mtd share(value: IrValue)
    {
        // The address of the variable can be below the depth that `placeOf` follows.
        var at = value
        while at != NoValue
        {
            let inst = .definitionOf(at)
            if not inst
            {
                return
            }

            switch inst.op
            {
            case .SlotAddress:
                .shared[inst.a] = true
                return

            case .Copy, .Add, .Sub:
                at = inst.a

            default:
                return
            }
        }
    }

    mtd findKillers()
    {
        let code = unwrap .code
        .killers.clear()
        .firstOf.clear()
        for ref range in code.blocks
        {
            .firstOf.add(cast(u32, .killers.count))
            for at in range.first until range.first + range.count
            {
                switch code.code[at].op
                {
                case .Store, .MemCopy, .MemZero, .Vector, .Call, .CallHost, .CallIndirect,
                     .AtomicLoad, .AtomicStore, .AtomicAdd, .AtomicAnd, .AtomicOr, .AtomicXor, .AtomicExchange, .AtomicCompare:
                    .killers.add(at)

                default:
                    break
                }
            }
        }

        .firstOf.add(cast(u32, .killers.count))
    }

    mtd visit(at: u32)
    {
        let code = unwrap .code
        let inst = ref code.code[at]
        switch inst.op
        {
        case .Store:
            inst.a = .valueAt(inst.a, at)
            if .isFixed(inst.b) and code.values[inst.b] == inst.type
            {
                let read = IrInst{op: .Load, type: inst.type, a: 0, b: 0}
                .remember(read, .placeAt(inst, at), at, .same[inst.b])
            }

        case .MemCopy:
            inst.a = .valueAt(inst.a, at)
            .followCopy(at, inst)

        case .MemZero:
            inst.a = .valueAt(inst.a, at)

        case .Load:
            let read  = IrInst{op: .Load, type: inst.type, a: 0, b: 0}
            let place = .placeAt(inst, at)
            .inState[inst.dst] = place.isState
            .reuse(at, read, place)
            if place.isState and .isFixed(inst.dst)
            {
                .inState[.same[inst.dst]] = true
            }

        default:
            if not writesValue(inst) or traitsOf(inst.op) & (IrTraits.Effect | .ReadsImm | .LoadsMemory)
            {
                break
            }

            if inst.op == .Copy
            {
                if not .isFixed(inst.a)
                {
                    .reuse(at, {op: .Copy, type: code.values[inst.a], a: inst.a, b: 0}, {})
                }
                else if .isFixed(inst.dst)
                {
                    .same[inst.dst] = .same[inst.a]
                }
                else
                {
                    .remember({op: .Copy, type: .code.values[inst.dst], a: inst.dst, b: 0}, {}, at, .same[inst.a])
                }

                break
            }

            var known = IrInst{op: inst.op, type: inst.type, a: inst.a, b: inst.b, detail: inst.detail, imm: inst.imm}
            known.a = traitsOf(inst.op) & .ReadsA ? .valueAt(inst.a, at) : inst.a
            known.b = traitsOf(inst.op) & .ReadsB ? .valueAt(inst.b, at) : inst.b
            .reuse(at, known, {})
        }
    }

    // Returns the first value that is the same as `value` at an instruction.
    mtd valueAt(value: IrValue, at: u32)->IrValue
    {
        if .isFixed(value)
        {
            return .same[value]
        }

        // A variable is known by the last value that was made of it.
        let known = .find({op: .Copy, type: .code!.values[value], a: value, b: 0}, {}, at)
        return known == NoValue ? value : known
    }

    // Returns the place that an instruction reads or writes.
    mtd placeAt(inst: *const IrInst, at: u32)->Place
    {
        var place = .placeOf(inst.a, inst.imm, sizeOf(inst.type))
        place.index   = place.kind == .Value ? .valueAt(place.index, at) : place.index
        place.isState = .isInState(ref place)
        return place
    }

    // Returns whether a place can belong to an allocator, or to what its state leads to.
    mtd const isInState(place: *const Place)->bool
    {
        if .states.count == 0
        {
            return false
        }

        if place.kind == .Value and (not .isFixed(place.index) or .inState[place.index])
        {
            return true
        }

        for ref state in .states
        {
            let whole = .placeOf(state.value, state.offset, state.size)
            if whole.kind == place.kind and whole.index == place.index and .meets(place, whole)
            {
                return true
            }
        }

        return false
    }

    mtd reuse(at: u32, inst: IrInst, place: Place)
    {
        let written = ref .code!.code[at]
        let known   = .find(inst, place, at)
        if known == NoValue
        {
            if .isFixed(written.dst)
            {
                .remember(inst, place, at, written.dst)
            }

            return
        }

        if .isFixed(written.dst)
        {
            .same[written.dst] = known
        }

        // A constant and an address say more than a copy.
        if inst.op == .Const or inst.op == .SlotAddress or inst.op == .GlobalAddress
        {
            return
        }

        let type = .code.values[written.dst]
        let number = .definitionOf(known)
        deref written = number and number.op == .Const
                        ? {op: .Const, type: type, dst: written.dst, a: NoValue, b: NoValue, position: written.position, imm: number.imm}
                        : {op: .Copy, type: type, dst: written.dst, a: known, b: NoValue, position: written.position}
    }

    // Gives the place that a copy of memory writes what is known of the place that it reads.
    mtd followCopy(at: u32, inst: *const IrInst)
    {
        let source = .placeOf(inst.b, 0, inst.imm)
        let target = .placeOf(inst.a, 0, inst.imm)
        if not source.isExact or not target.isExact
        {
            return
        }

        var found: Array!{u32}
        var link  = .headOf({op: .Load}, source)
        for _ in MaxLinks
        {
            if link == 0
            {
                break
            }

            let entry = ref .entries[link - 1]
            let first = entry.place.offset - #wrap source.offset
            if entry.place.isExact and first >= 0 and cast(u64, first) + #wrap entry.place.size <= inst.imm
            {
                found.add(link - 1)
            }

            link = entry.next
        }

        for index in reversed(found.count)
        {
            let entry = .entries[found[index]]
            if .isKept(ref entry, at)
            {
                var place = target
                place.offset += #wrap entry.place.offset - #wrap source.offset
                place.size   = entry.place.size
                place.isState = entry.place.isState or .isInState(ref place)
                .remember(entry.inst, place, at, entry.holder)
            }
        }
    }

    // ------------------------------------------------------------------------------------------------
    // Entries

    mtd const keyOf(inst: IrInst, place: Place)->u64
    {
        if inst.op == .Load
        {
            return cast(u64, place.index) << 8 | cast(u64, cast(u8, place.kind)) << 6 | cast(u64, cast(u8, IrOp.Load)) & 0x3F
        }

        var key = cast(u64, cast(u8, inst.op)) | 0x8000_0000_0000_0000
        key = (key ^ inst.a) * #wrap 0x9E37_79B9_7F4A_7C15
        key = (key ^ inst.b) * #wrap 0x9E37_79B9_7F4A_7C15
        key = (key ^ inst.imm) * #wrap 0x9E37_79B9_7F4A_7C15
        return key | 0x8000_0000_0000_0000
    }

    mtd headOf(inst: IrInst, place: Place)->u32
    {
        let known = .heads.tryFind(.keyOf(inst, place))
        return known ? known.value : 0_u32
    }

    mtd remember(inst: IrInst, place: Place, at: u32, holder: IrValue)
    {
        if inst.op == .Load and not place.isExact
        {
            return
        }

        let key = .keyOf(inst, place)
        .entries.add(Entry{inst, place, at, holder, .headOf(inst, place)})
        .heads.add(key, cast(u32, .entries.count))
    }

    // Returns the value that has what an instruction gives, or `NoValue`.
    mtd find(inst: IrInst, place: Place, at: u32)->IrValue
    {
        if inst.op == .Load and not place.isExact
        {
            return NoValue
        }

        var link = .headOf(inst, place)
        for _ in MaxLinks
        {
            if link == 0
            {
                break
            }

            let entry = .entries[link - 1]
            let known = entry.inst
            let isAlike = known.op == inst.op and
                          known.type == inst.type and
                          known.a == inst.a and
                          known.b == inst.b and
                          known.detail == inst.detail and
                          known.imm == inst.imm and
                          (inst.op != .Load or entry.place.kind == place.kind and entry.place.index == place.index and entry.place.offset == place.offset)
            if isAlike and .isKept(ref entry, at)
            {
                return entry.holder
            }

            link = entry.next
        }

        return NoValue
    }

    // ------------------------------------------------------------------------------------------------
    // Changes

    // Returns whether an entry still holds just before an instruction, on each path that leads there.
    mtd isKept(entry: *const Entry, at: u32)->bool
    {
        let first = .blockOf[entry.at]
        let last  = .blockOf[at]
        if first == last ? entry.at >= at : not .graph!.dominates(first, last)
        {
            return false
        }

        if first != last
        {
            .findBetween(first, last)
        }

        if entry.inst.op == .Load
        {
            return .isUnwritten(entry, at) and (entry.place.kind != .Value or .isUnchanged(entry.place.index, entry.at, at))
        }

        let traits = traitsOf(entry.inst.op)
        return not (traits & .ReadsA) or .isUnchanged(entry.inst.a, entry.at, at) and (not (traits & .ReadsB) or .isUnchanged(entry.inst.b, entry.at, at))
    }

    // Finds the blocks on the paths from the end of `first` to the start of `last` that do not come back to `first`.
    mtd findBetween(first, last: u32)
    {
        if .from == first and .goal == last
        {
            return
        }

        for block in .between
        {
            .isMarked[block] = false
        }

        .between.clear()
        .from = first
        .goal = last

        // `last` itself is among them when a loop goes back to it.
        var next = 0_u64
        var at   = last
        while true
        {
            for block in .graph!.predecessorsOf(at) where block != first and not .isMarked[block]
            {
                .isMarked[block] = true
                .between.add(block)
            }

            if next == .between.count
            {
                break
            }

            at   = .between[next]
            next += 1
        }
    }

    // Returns whether an instruction runs between two others, without the first one running again.
    mtd const isBetween(inst, first, last: u32)->bool
    {
        let block = .blockOf[inst]
        let start = .blockOf[first]
        let end   = .blockOf[last]
        if start == end
        {
            return block == start and first < inst and inst < last
        }

        return block == start and inst > first or block == end and inst < last or .isMarked[block]
    }

    // Returns whether a value is the same at two instructions.
    mtd const isUnchanged(value: IrValue, first, last: u32)->bool
    {
        if .isFixed(value)
        {
            return true
        }

        var next = .firsts[value]
        while next != 0
        {
            if .isBetween(next - 1, first, last)
            {
                return false
            }

            next = .nexts[next - 1]
        }

        return true
    }

    mtd isUnwritten(entry: *const Entry, at: u32)->bool
    {
        let start = .blockOf[entry.at]
        let end   = .blockOf[at]
        if start == end
        {
            return .isBlockQuiet(start, entry, entry.at + 1, at)
        }

        if not .isBlockQuiet(start, entry, entry.at + 1, NoValue) or not .isBlockQuiet(end, entry, 0, at)
        {
            return false
        }

        for block in .between where not .isBlockQuiet(block, entry, 0, NoValue)
        {
            return false
        }

        return true
    }

    // Returns whether the instructions of a block from `first` until `last` leave what an entry knows as it is.
    mtd isBlockQuiet(block: u32, entry: *const Entry, first, last: u32)->bool
    {
        for i in .firstOf[block] until .firstOf[block + 1]
        {
            let at = .killers[i]
            if at < first or at >= last
            {
                continue
            }

            if .steps == 0 or .writesTo(at, ref entry.place)
            {
                return false
            }

            .steps -= 1
        }

        return true
    }

    // Returns whether an instruction can write a part of a place.
    mtd const writesTo(at: u32, place: *const Place)->bool
    {
        let code = unwrap .code
        let inst = ref code.code[at]
        switch inst.op
        {
        case .Store:
            return .meets(place, .placeOf(inst.a, inst.imm, sizeOf(inst.type)))

        case .MemCopy, .MemZero:
            return .meets(place, .placeOf(inst.a, 0, inst.imm))

        case .Vector:
            return .meets(place, .placeOf(inst.a, 0, AnySize))

        case .Call, .CallHost, .CallIndirect:
            let call = ref .writes![at]
            if place.isState or call.isAll and (place.kind != .Slot or .shared[place.index])
            {
                return true
            }

            for i in inst.imm where hasBit(call.given, i) and .meets(place, .placeOf(code.arguments[inst.b + i], 0, AnySize))
            {
                return true
            }

            return false

        // An atomic operation waits for what the others wrote.
        default:
            return place.kind != .Slot or .shared[place.index]
        }
    }

    // Returns whether two places can have a byte in common.
    mtd const meets(place: *const Place, other: Place)->bool
    {
        if place.kind == other.kind and place.index == other.index
        {
            return not place.isExact or
                   not other.isExact or
                   place.offset < other.offset + #wrap cast #bit (s64, other.size) and
                   other.offset < place.offset + #wrap cast #bit (s64, place.size)
        }

        // Another variable, or an address from elsewhere, which cannot be the one of a variable that nobody else knows.
        if place.kind == .Slot or other.kind == .Slot
        {
            let isBoth = place.kind == .Slot and other.kind == .Slot
            return not isBoth and .shared[place.kind == .Slot ? place.index : other.index]
        }

        return true
    }
}

private func hasBit(bits, index: u64)->bool => index < 64 and bits & (1 << cast(u32, index)) != 0
