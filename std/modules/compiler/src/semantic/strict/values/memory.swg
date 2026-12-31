#global #[Swag.StrictSafety]
#global internal
#global namespace Semantic

using Core

// Finds the reads of memory that give the same value, and the computations made again on the same values.
//
// [[Compiler.GuardProver]] knows what a value is, and nothing of memory. In a copy of the code that nobody runs, each value that
// an earlier instruction already has becomes a copy of this one. What memory holds is forgotten at each write that can
// reach it, and at each call that does not promise to write nothing.
//
// The walk goes from each block to those that it dominates, so that what it knows always ran before. A variable has another
// number after each of its definitions and where two of them meet, and so has the memory that one group of writes changes:
// two moments with the same number see the same value. Only a write to another part of the same group asks for a longer look.
struct MemoryReader
{
    private
    {
        #[Swag.View]
        code:     maybe *IrFunction
        #[Swag.View]
        graph:    maybe *FlowGraph
        #[Swag.View]
        writes:   maybe *const Array!{CallWrite}     // What each call can write
        states:   [..] const AllocatorMark = []      // Where the allocators are
        inState:  Array!{bool}                       // Values that come from what an allocator holds
        firsts:   Array!{u32}                        // For each value, the first instruction that gives it plus one, or zero
        nexts:    Array!{u32}                        // For each instruction, the next one that gives the same value plus one, or zero
        same:     Array!{IrValue}                    // For each value given once, the one that it is a copy of
        shared:   Array!{bool}                       // Slots whose address is known elsewhere than in the reads and the writes
        slotOf:   Array!{u32}                        // For each value, the slot plus one that its address starts from, or zero
        blockOf:  Array!{u32}                        // Block of each instruction
        killers:  Array!{u32}                        // Instructions that write memory, in the order of the code
        firstOf:  Array!{u32}                        // First of them in each block, with one block more
        placer:   MergePlacer                        // The groups of memory come after the values, one for each slot, then the two others
        walk:     TreeWalk
        current:  Array!{u32}       // Number of each value and of each group at this moment
        numbers:  u32               // How many of them were given
        saved:    Array!{Merge}     // Numbers to restore when the walk leaves a block
        firstNew: Array!{u32}       // For each block, the count of entries when the walk entered it
        entries:  Array!{Entry}
        heads:    HashTable!{u64, u32}     // Last entry of each key plus one
        bases:    HashTable!{u64, u32}     // Last read of each address plus one, whatever its offset
        between:  Array!{u32}              // Blocks between two instructions
        isMarked: Array!{bool}             // The same, by block
        from:     u32 = NoValue            // Block that `between` starts from
        goal:     u32                      // Block that it goes to, or `NoValue` when it is not known
        steps:    u32                      // What can still be looked at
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
    inst:   IrInst     // The computation, on the values that `same` tells
    place:  Place      // What a read is about
    at:     u32
    holder: IrValue     // Value that has the result, which never changes
    key:    u64
    next:   u32     // Entry before it with the same key plus one, or zero
    base:   u32     // Read before it from the same address plus one, or zero
    first:  u32     // Number of the first operand, or of the address
    second: u32     // Number of the second operand
    group:  u32     // Number of the memory that holds the place
    calls:  u32     // Number of the calls, for what each of them can change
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
    group:   u32      // Memory that holds it
    isState: bool     // It belongs to an allocator, and each call can change it
}

private const AnySize  = 0x4000_0000_u64
private const MaxLinks = 32

impl MemoryReader
{
    // Writes copies in `code` for what is known already. `writes` has one entry for each instruction.
    mtd run(code: *IrFunction, graph: *FlowGraph, writes: *const Array!{CallWrite}, states: [..] const AllocatorMark)
        where ends .entries
        where ends .current
        where .writes keeps writes
        where .graph keeps graph
        where .code keeps code
        where ends .walk
        where ends .placer
        where .states keeps states
        where ends graph
        where ends any FlowGraph.frontier
        where ends any FlowGraph.frontierHead
    {
        // What a long look costs stays proportional to the size of the function.
        const StepsOfAll = 10_000_u32
        const StepsOfOne = 200_u32
        .states = states
        .inState.clear()
        .inState.resize(code.values.count)
        .code   = code
        .graph  = graph
        .writes = writes
        .steps  = StepsOfAll + StepsOfOne * cast(u32, code.code.count)
        .from   = NoValue
        .goal   = NoValue
        .readValues()
        .findShared()
        .findKillers()
        .placeNumbers()
        .entries.clear()
        .heads.clear()
        .bases.clear()
        .between.clear()
        .isMarked.clear()
        .isMarked.resize(code.blocks.count)
        .visitBlocks()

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
        .slotOf.clear()
        .slotOf.resize(code.values.count)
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

    // Finds where the numbers of two paths can differ.
    mtd placeNumbers()
    {
        let code   = unwrap .code
        let graph  = unwrap .graph
        let values = code.values.count
        let blocks = code.blocks.count
        .placer.start(blocks, values + code.slots.count + 2)

        // `current` holds the last block that changes each number for now.
        reset(ref .current, values + code.slots.count + 2, NoValue)
        for block in graph.order
        {
            let range = code.blocks[block]
            for at in range.first until range.first + range.count
            {
                let inst = ref code.code[at]
                visitReads(code, inst)
                {
                    .needNumber(deref operand, block)
                }

                if inst.op == .Load or inst.op == .MemCopy
                {
                    .needNumber(.groupOf(inst.op == .Load ? inst.a : inst.b), block)
                    .needNumber(.callGroup(), block)
                }

                .visitChanges(at, inst)
                {
                    if .current[changed] != block
                    {
                        .current[changed] = block
                        .placer.addDefinition(changed, block)
                    }
                }
            }
        }

        graph.findFrontiers()
        .placer.place(graph, onlyLive: true)
        reset(ref .current, .current.count, NoValue)
        .numbers = 0
        .saved.clear()
        .firstNew.clear()
        .firstNew.resize(blocks)
    }

    mtd needNumber(number, block: u32)
    {
        if .current[number] != block and (number >= .code!.values.count or not .isFixed(number))
        {
            .placer.addRead(number, block)
        }
    }

    // Returns the group of what all the functions can reach.
    mtd const outerGroup()->u32 => cast(u32, .code!.values.count + .code.slots.count)

    // Returns the group that each call changes.
    mtd const callGroup()->u32 => .outerGroup() + 1

    // Returns the group of the memory at an address: a variable that only its function knows has its own.
    mtd const groupOf(address: IrValue)->u32
    {
        let slot = .slotOf[address]
        return slot != 0 and not .shared[slot - 1] ? cast(u32, .code!.values.count) + slot - 1 : .outerGroup()
    }

    // Visits as `changed` the variable and the groups that an instruction gives another number.
    #[Swag.Macro]
    mtd const visitChanges(at: u32, inst: *const IrInst, stmt: #code(changed: u32))
    {
        if writesValue(inst) and not .isFixed(inst.dst)
        {
            #inject(stmt, changed = inst.dst)
        }

        switch inst.op
        {
        case .Store, .MemCopy, .MemZero, .Vector:
            #inject(stmt, changed = .groupOf(inst.a))

        case .Call, .CallHost, .CallIndirect:
            #inject(stmt, changed = .callGroup())
            let call = ref .writes![at]
            if call.isAll
            {
                #inject(stmt, changed = .outerGroup())
            }

            for i in inst.imm where hasBit(call.given, i)
            {
                #inject(stmt, changed = .groupOf(.code!.arguments[inst.b + i]))
            }

        case .AtomicLoad, .AtomicStore, .AtomicAdd, .AtomicAnd,
             .AtomicOr, .AtomicXor, .AtomicExchange, .AtomicCompare:
            #inject(stmt, changed = .outerGroup())

        default:
            break
        }
    }

    mtd visitBlocks()
    {
        let code  = unwrap .code
        let graph = unwrap .graph
        .walk.start()
        while .walk.next(graph)
        {
            let block = .walk.block
            if .walk.leaves
            {
                while .saved.count > .walk.mark
                {
                    let it = .saved.popBack()
                    .current[it.value] = it.next
                }

                while .entries.count > .firstNew[block]
                {
                    let entry = .entries.popBack()
                    .heads.add(entry.key, entry.next)
                    if entry.inst.op == .Load
                    {
                        .bases.add(baseOf(entry.place), entry.base)
                    }
                }

                continue
            }

            .walk.mark       = cast(u32, .saved.count)
            .firstNew[block] = cast(u32, .entries.count)
            for merge in chainOf(ref .placer.merges, .placer.head[block])
            {
                .change(.placer.merges[merge].value)
            }

            let range = code.blocks[block]
            for at in range.first until range.first + range.count
            {
                .visit(at)
            }
        }
    }

    // Gives another number to a variable or to a group.
    mtd change(number: u32)
    {
        .saved.add(Merge{number, .current[number]})
        .numbers         += 1
        .current[number] = .numbers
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
        var result = Place{index: address, isExact: true, offset: cast #bit (s64, offset), size: size, group: .groupOf(address)}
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
            case .Copy, .Add, .Sub: at = inst.a
            default: return false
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

        // What a value is computed from comes before it in the order of the blocks.
        for block in (unwrap .graph).order
        {
            let range = code.blocks[block]
            for at in range.first until range.first + range.count
            {
                let inst = ref code.code[at]
                if inst.op == .SlotAddress and .isFixed(inst.dst)
                {
                    .slotOf[inst.dst] = inst.a + 1
                }
                else if (inst.op == .Copy or inst.op == .Add or inst.op == .Sub) and .isFixed(inst.dst)
                {
                    .slotOf[inst.dst] = .slotOf[inst.a]
                }
            }
        }

        for block in .graph.order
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
        if value != NoValue and .slotOf[value] != 0
        {
            .shared[.slotOf[value] - 1] = true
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
                case .Store, .MemCopy, .MemZero, .Vector, .Call, .CallHost,
                     .CallIndirect, .AtomicLoad, .AtomicStore, .AtomicAdd, .AtomicAnd,
                     .AtomicOr, .AtomicXor, .AtomicExchange, .AtomicCompare:
                    .killers.add(at)

                default: break
                }
            }
        }

        .firstOf.add(cast(u32, .killers.count))
    }

    mtd visit(at: u32)
    {
        let code  = unwrap .code
        let inst  = ref code.code[at]
        let given = writesValue(inst) and not .isFixed(inst.dst) ? inst.dst : NoValue
        switch inst.op
        {
        case .Store:
            inst.a = .valueAt(inst.a, at)
            .change(.groupOf(inst.a))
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
            .change(.groupOf(inst.a))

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
                .visitChanges(at, inst)
                {
                    .change(changed)
                }

                return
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
                    .change(inst.dst)
                    .remember({op: .Copy, type: .code.values[inst.dst], a: inst.dst, b: 0}, {}, at, .same[inst.a])
                    return
                }

                break
            }

            var known = IrInst{op: inst.op, type: inst.type, a: inst.a, b: inst.b, detail: inst.detail, imm: inst.imm}
            known.a = traitsOf(inst.op) & .ReadsA ? .valueAt(inst.a, at) : inst.a
            known.b = traitsOf(inst.op) & .ReadsB ? .valueAt(inst.b, at) : inst.b
            .reuse(at, known, {})
        }

        if given != NoValue
        {
            .change(given)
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

        let type   = .code.values[written.dst]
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
            .change(target.group)
            return
        }

        var found: Array!{u32}
        let last = .bases.tryFind(baseOf(source))
        var link = last ? last.value : 0_u32
        for _ in MaxLinks
        {
            if link == 0
            {
                break
            }

            let entry = ref .entries[link - 1]
            let first = entry.place.offset - #wrap source.offset
            if first >= 0 and
               cast(u64, first) + #wrap entry.place.size <= inst.imm and
               .isKept(entry, at)
            {
                found.add(link - 1)
            }

            link = entry.base
        }

        .change(target.group)
        for index in reversed(found.count)
        {
            let entry = .entries[found[index]]
            var place = target
            place.offset  += #wrap entry.place.offset - #wrap source.offset
            place.size    = entry.place.size
            place.isState = entry.place.isState or .isInState(ref place)
            .remember(entry.inst, place, at, entry.holder)
        }
    }

    // ------------------------------------------------------------------------------------------------
    // Entries

    mtd const keyOf(inst: IrInst, place: Place)->u64
    {
        var key = cast(u64, cast(u8, inst.op)) | 0x8000_0000_0000_0000
        key = (key ^ (inst.op == .Load ? place.index : inst.a)) * #wrap 0x9E37_79B9_7F4A_7C15
        key = (key ^ (inst.op == .Load ? cast(u32, cast(u8, place.kind)) : inst.b)) * #wrap 0x9E37_79B9_7F4A_7C15
        key = (key ^ (inst.op == .Load ? cast #bit (u64, place.offset) : inst.imm)) * #wrap 0x9E37_79B9_7F4A_7C15
        return key ^ key >> 29
    }

    mtd remember(inst: IrInst, place: Place, at: u32, holder: IrValue)
    {
        let isRead = inst.op == .Load
        if isRead and not place.isExact
        {
            return
        }

        let key    = .keyOf(inst, place)
        let known  = .heads.tryFind(key)
        let before = isRead ? .bases.tryFind(baseOf(place)) : null
        var entry  = Entry{inst: inst, place: place, at: at, holder: holder, key: key}
        entry.next = known ? known.value : 0_u32
        entry.base = before ? before.value : 0_u32
        .readNumbers(ref entry)
        .entries.add(entry)
        .heads.add(key, cast(u32, .entries.count))
        if isRead
        {
            .bases.add(baseOf(place), cast(u32, .entries.count))
        }
    }

    // Gives an entry the numbers that what it knows has at this moment.
    mtd const readNumbers(entry: *Entry)
    {
        if entry.inst.op == .Load
        {
            entry.first = entry.place.kind == .Value ? .current[entry.place.index] : NoValue
            entry.group = .current[entry.place.group]
            entry.calls = entry.place.isState ? .current[.callGroup()] : NoValue
            return
        }

        let traits = traitsOf(entry.inst.op)
        entry.first  = traits & .ReadsA ? .current[entry.inst.a] : NoValue
        entry.second = traits & .ReadsB ? .current[entry.inst.b] : NoValue
    }

    // Returns the value that has what an instruction gives, or `NoValue`.
    mtd find(inst: IrInst, place: Place, at: u32)->IrValue
    {
        if inst.op == .Load and not place.isExact
        {
            return NoValue
        }

        let head = .heads.tryFind(.keyOf(inst, place))
        var link = head ? head.value : 0_u32
        for _ in MaxLinks
        {
            if link == 0
            {
                break
            }

            let entry   = ref .entries[link - 1]
            let known   = entry.inst
            let isAlike = known.op == inst.op and
                          known.type == inst.type and
                          known.a == inst.a and
                          known.b == inst.b and
                          known.detail == inst.detail and
                          known.imm == inst.imm and
                          (inst.op != .Load or entry.place.kind == place.kind and entry.place.index == place.index and entry.place.offset == place.offset)
            if isAlike
            {
                // What changed since this one also changed since those before it.
                return .isKept(entry, at) ? entry.holder : NoValue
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
        var now = Entry{inst: entry.inst, place: entry.place}
        .readNumbers(ref now)
        if entry.first != now.first or entry.second != now.second or entry.calls != now.calls
        {
            return false
        }

        return entry.group == now.group or .isUnwritten(entry, at)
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
        for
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

        .steps -= Math.min(.steps, cast(u32, .between.count))
    }

    // Returns whether the writes between an entry and an instruction are all to other places.
    mtd isUnwritten(entry: *const Entry, at: u32)->bool
    {
        let start = .blockOf[entry.at]
        let end   = .blockOf[at]
        if start == end
        {
            return .isBlockQuiet(start, entry, entry.at + 1, at)
        }

        .findBetween(start, end)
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
        // They are in the order of the code.
        var from = .firstOf[block]
        var next = .firstOf[block + 1]
        while from < next
        {
            let middle = (from + next) / 2
            if .killers[middle] < first
            {
                from = middle + 1
            }
            else
            {
                next = middle
            }
        }

        for i in from until .firstOf[block + 1]
        {
            let at = .killers[i]
            if at >= last
            {
                break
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
        return place.group == other.group and (place.kind != .Slot or other.kind != .Slot)
    }
}

// Returns the key of the reads from the same address, whatever their offset.
private func baseOf(place: Place)->u64 => cast(u64, place.index) << 8 | cast(u64, cast(u8, place.kind))

private func hasBit(bits, index: u64)->bool => index < 64 and bits & (1 << cast(u32, index)) != 0
