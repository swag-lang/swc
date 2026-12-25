#global internal
#global namespace Semantic

using Core, Swag

// Refuses to write from an old value: one read under a lock that was given back since, or the split update of an atomic.
//
// The checker follows what a value was made from, and what the tests on the way to a write looked at. It says nothing of what it
// cannot follow: a program can have such a fault in many other ways.

// Holds a use of guarded storage under its lock.
struct GuardedUse
{
    place: ThreadPlace
    size:  u64
    at:    u32     // Instruction that names it
    taken: u32     // Instruction that takes the lock, or `NoValue` when the caller has it
    name:  NameId
}

// Holds a wait that gives back a lock and takes it again.
struct GuardedWait
{
    at:    u32
    taken: u32     // Instruction that took the lock
}

// Holds an access to an atomic under a lock that nobody shares.
struct LockedAtomic
{
    at:    u32
    taken: u32     // Instruction that takes the lock, or `NoValue` when the caller has it
}

// Holds something that several tasks can write.
private struct StaleStorage
{
    place:    ThreadPlace
    size:     u64
    name:     NameId
    isAtomic: bool
}

// Holds an instruction that reads or writes such a storage.
private struct StaleAccess
{
    at:      u32
    storage: u32
}

// How a path goes from a read to a block.
#[Swag.EnumFlags]
private enum StalePath: u8
{
    Zero  = 0
    Fresh = 1     // Under the lock of the read
    Old   = 2     // After another task could take this lock
}

// Reuses its memory from one function to the next.
struct StaleChecker
{
    private
    {
        function:  maybe *const StrictFunction
        origins:   ThreadOrigins
        found:     Array!{ThreadOrigin}
        storages:  Array!{StaleStorage}
        atomics:   Array!{LockedAtomic}
        events:    Array!{StaleAccess}     // Where a lock was given back or taken, for each storage
        reads:     Array!{StaleAccess}
        writes:    Array!{StaleAccess}
        first:     u64                   // First of the reads that the walk follows, which are at most 64
        order:     Array!{u32}           // Blocks in the order of their code
        blockOf:   Array!{u32}           // For each instruction
        values:    Array!{u64}           // For each value that one instruction gives, the reads that it comes from
        variable:  Array!{u32}           // For each other value and then each slot, its number among the variables
        tracked:   u32                   // Number of these
        live:      Array!{u64}           // The reads that each variable comes from
        entered:   Array!{u64}           // The same where each block starts
        tests:     Array!{u64}           // For each block, the reads that decide whether it runs
        paths:     Array!{StalePath}     // For each block, how the current read goes there
        after:     Array!{u32}           // For each block, the first one that always runs after it plus one, or zero
        isChanged: bool
    }
}

impl StaleChecker
{
    // Adds to `findings` the mistakes of a function.
    mtd check(function: *const StrictFunction, uses: *const Array!{GuardedUse}, waits: *const Array!{GuardedWait}, atomics: *const Array!{LockedAtomic}, findings: *Array!{StrictFinding})
    {
        .function = function
        .atomics.clear()
        .atomics.add(atomics.toSlice())
        if .hasBoth(uses)
        {
            .origins.read(function.code, function.info, function.effects.testCalls())
            .readStorages(uses, waits)
            .readAccesses()
            if not .reads.isEmpty() and not .writes.isEmpty()
            {
                .findNext()
                .first = 0
                while .first < .reads.count
                {
                    .follow()
                    .report(findings)
                    .first += 64
                }
            }
        }

        .function = null
    }
}

private impl StaleChecker
{
    // Returns whether the function has two scopes of locks, or reads an atomic and writes one.
    mtd const hasBoth(uses: *const Array!{GuardedUse})->bool
    {
        for ref use in uses where use.taken != NoValue
        {
            return true
        }

        let function = unwrap .function
        return function.effects.changesAtomic(function.index)
    }

    // ------------------------------------------------------------------------------------------------
    // Storages

    mtd readStorages(uses: *const Array!{GuardedUse}, waits: *const Array!{GuardedWait})
    {
        .storages.clear()
        .events.clear()
        for ref use in uses where use.place.root != .Unknown
        {
            let storage = .storageAt(use.place, use.size, use.name, false)
            .addEvent(use.taken, storage)
            for ref item in waits where item.taken == use.taken
            {
                .addEvent(item.at, storage)
            }
        }
    }

    mtd addEvent(at, storage: u32)
    {
        for ref item in .events where item.at == at and item.storage == storage
        {
            return
        }

        if at != NoValue
        {
            .events.add({at, storage})
        }
    }

    mtd storageAt(place: ThreadPlace, size: u64, name: NameId, isAtomic: bool)->u32
    {
        for ref item, i in .storages where item.isAtomic == isAtomic and item.place.isSame(place)
        {
            return cast(u32, i)
        }

        .storages.add({place, size, name, isAtomic})
        return cast(u32, .storages.count - 1)
    }

    // Returns the guarded storage that an address is in, or `NoValue`.
    mtd storageOf(address: IrValue, offset = 0_u64)->u32
    {
        let function = unwrap .function
        .found.clear()
        .origins.find(function.program, function.signatures, address, ref .found)
        for origin in .found
        {
            let first = origin.offset + #wrap offset
            for ref item, i in .storages where not item.isAtomic and
                                               item.place.root == origin.root and
                                               item.place.index == origin.index and
                                               first >= item.place.offset and
                                               first - item.place.offset < Math.max(item.size, 1)
            {
                return cast(u32, i)
            }
        }

        return NoValue
    }

    mtd addRead(at, storage: u32)
    {
        if storage != NoValue
        {
            .reads.add({at, storage})
        }
    }

    mtd addWrite(at, storage: u32)
    {
        if storage != NoValue
        {
            .writes.add({at, storage})
        }
    }

    // Finds the instructions that read and write the storages.
    mtd readAccesses()
    {
        let function  = unwrap .function
        let isGuarded = not .storages.isEmpty()
        .reads.clear()
        .writes.clear()
        for ref inst, i in function.code.code
        {
            let at = cast(u32, i)
            switch inst.op
            {
            case .Load where isGuarded:
                .addRead(at, .storageOf(inst.a, inst.imm))

            case .AtomicLoad where isGuarded:
                .addRead(at, .storageOf(inst.a))

            case .Store where isGuarded:
                .addWrite(at, .storageOf(inst.a, inst.imm))

            case .MemZero, .AtomicStore where isGuarded:
                .addWrite(at, .storageOf(inst.a))

            case .AtomicAdd, .AtomicAnd, .AtomicOr, .AtomicXor, .AtomicExchange, .AtomicCompare where isGuarded:
                .addRead(at, .storageOf(inst.a))
                .addWrite(at, .storageOf(inst.a))

            case .MemCopy, .Vector where isGuarded:
                .addWrite(at, .storageOf(inst.a))
                .addRead(at, .storageOf(inst.b))

            case .Call:
                .readCall(at, inst, isGuarded)

            default:
                break
            }
        }
    }

    mtd readCall(at: u32, inst: *const IrInst, isGuarded: bool)
    {
        let function = unwrap .function
        let program  = function.program
        let callee   = program.owners[inst.a]
        let name     = nameOfAtomicCall(program, callee)
        if function.effects.callOf(callee) == .Test
        {
            return
        }

        if name.count != 0
        {
            let isRead  = Utf8.startsWith(name, "load")
            let isWrite = Utf8.startsWith(name, "store")
            .found.clear()
            .origins.find(program, function.signatures, .origins.places.argumentOf(inst, 0), ref .found)
            if (isRead or isWrite) and
               .found.count == 1 and
               .found[0].isExact and
               .found[0].root != .Unknown
            {
                let storage = .storageAt(.found[0].place, 1, 0, true)
                if isRead
                {
                    .addRead(at, storage)
                }
                else
                {
                    .addWrite(at, storage)
                }
            }
        }

        for i in cast(u32, inst.imm) where isGuarded
        {
            let storage = .storageOf(.origins.places.argumentOf(inst, i))
            .addRead(at, storage)
            if changesArgument(program, callee, i)
            {
                .addWrite(at, storage)
            }
        }
    }

    // ------------------------------------------------------------------------------------------------
    // Blocks

    // Finds, for each block, the first one that always runs after it when the function returns.
    //
    // The blocks that only stop the program decide of nothing: what follows a test of an index does not depend on it.
    mtd findNext()
    {
        let code  = .function!.code
        let count = cast(u32, code.blocks.count)
        .blockOf.clear()
        .blockOf.resize(code.code.count)
        .order.clear()
        for i in count where code.blocks[i].count != 0
        {
            .order.add(i)
            for at in code.blocks[i].first until code.blocks[i].first + code.blocks[i].count
            {
                .blockOf[at] = i
            }
        }

        .order.sort(func|code|(a, b) => code.blocks[a].first <=> code.blocks[b].first)

        // The blocks from the end, each one after all or some of those that follow it. The end itself is `count`.
        var rank:   Array!{u32}     // Place of each block from the end plus one, or zero
        var ranked: Array!{u32}
        rank.resize(count + 1)
        rank[count] = 1
        ranked.add(count)
        var isGrowing = true
        while isGrowing
        {
            isGrowing = false
            for i in reversed(.order.count)
            {
                let block   = .order[i]
                var next: [2] u32
                let known   = nextOf(code, block, ref next)
                var isRight = rank[block] == 0 and isReturn(code, block)
                for j in known where rank[block] == 0
                {
                    isRight = isRight or rank[next[j]] != 0
                }

                if isRight
                {
                    ranked.add(block)
                    rank[block] = cast(u32, ranked.count)
                    isGrowing   = true
                }
            }
        }

        .after.clear()
        .after.resize(count + 1)
        .after[count] = count + 1
        isGrowing     = true
        while isGrowing
        {
            isGrowing = false
            for block in ranked where block != count
            {
                var next: [2] u32
                let known  = nextOf(code, block, ref next)
                var common = isReturn(code, block) ? count : NoValue
                for j in known where rank[next[j]] != 0 and .after[next[j]] != 0
                {
                    common = common == NoValue ? next[j] : .meet(common, next[j], ref rank)
                }

                if common != NoValue and .after[block] != common + 1
                {
                    .after[block] = common + 1
                    isGrowing     = true
                }
            }
        }
    }

    // Returns the first block that runs after two others.
    mtd const meet(first, second: u32, rank: *const Array!{u32})->u32
    {
        var left  = first
        var right = second
        while left != right
        {
            if rank[left] > rank[right]
            {
                left = .after[left] - 1
            }
            else
            {
                right = .after[right] - 1
            }
        }

        return left
    }

    // ------------------------------------------------------------------------------------------------
    // Values

    // Finds the reads that each value comes from.
    mtd follow()
    {
        let code  = .function!.code
        let count = code.values.count
        .values.clear()
        .values.resize(count)
        .variable.clear()
        .variable.resize(count + code.slots.count)
        .tracked = 0
        for i in cast(u32, count) where .origins.isAssigned(i)
        {
            .variable[i] = .tracked
            .tracked     += 1
        }

        for i in cast(u32, code.slots.count)
        {
            .variable[count + i] = .tracked
            .tracked += 1
        }

        .live.clear()
        .live.resize(.tracked)
        .entered.clear()
        .entered.resize(code.blocks.count * .tracked)
        .isChanged = true
        while .isChanged
        {
            .isChanged = false
            for block in .order
            {
                for i in .tracked
                {
                    .live[i] = .entered[block * cast(u64, .tracked) + i]
                }

                for at in code.blocks[block].first until code.blocks[block].first + code.blocks[block].count
                {
                    .step(at, code.code.opIndexPtr(at))
                }
            }
        }

        .followTests()
    }

    mtd const readsOf(value: IrValue)->u64
    {
        if value >= .values.count
        {
            return 0
        }

        return .origins.isAssigned(value) ? .live[.variable[value]] : .values[value]
    }

    // Returns the reads that an argument comes from, with those of the variable that it is the address of.
    mtd const readsShown(value: IrValue)->u64
    {
        let place = .origins.places.placeOf(value)
        return .readsOf(value) | (place.root == .Slot ? .live[.variable[.values.count + place.index]] : 0)
    }

    mtd give(value: IrValue, reads: u64)
    {
        if value >= .values.count
        {
            return
        }

        if .origins.isAssigned(value)
        {
            .live[.variable[value]] = reads
        }
        else if .values[value] | reads != .values[value]
        {
            .values[value] |= reads
            .isChanged     = true
        }
    }

    // Writes something in the variable of the stack that a value is the address of.
    mtd fill(address: IrValue, offset, size: u64, reads: u64)
    {
        let place = .origins.places.placeOf(address).at(offset)
        if place.root != .Slot
        {
            return
        }

        // The storages themselves are followed by their reads.
        for ref item in .storages where item.place.root == .Slot and item.place.index == place.index
        {
            return
        }

        let isWhole = place.offset == 0 and size >= .function!.code.slots[place.index].size
        let number  = .variable[.values.count + place.index]
        .live[number] = isWhole ? reads : .live[number] | reads
    }

    // Returns the reads that an instruction makes.
    mtd const readsAt(at: u32)->u64
    {
        var result = 0_u64
        for i in .first until Math.min(.first + 64, .reads.count) where .reads[i].at == at
        {
            result |= 1_u64 << cast(u32, i - .first)
        }

        return result
    }

    mtd leave(block: u32)
    {
        let first = block * cast(u64, .tracked)
        for reads, i in .live where .entered[first + i] | reads != .entered[first + i]
        {
            .entered[first + i] |= reads
            .isChanged = true
        }
    }

    mtd step(at: u32, inst: *const IrInst)
    {
        switch inst.op
        {
        case .Nop, .Const, .SlotAddress, .GlobalAddress, .FuncAddress,
             .HostAddress, .LoadThread, .Prefetch, .Breakpoint, .Return, .Trap:
            if inst.op != .Return
            {
                .give(inst.dst, 0)
            }

        case .Jump:
            .leave(inst.a)

        case .Branch:
            .leave(inst.a)
            .leave(inst.b)

        case .Store:
            .fill(inst.a, inst.imm, widthOf(inst.type), .readsOf(inst.b))

        case .MemZero:
            .fill(inst.a, 0, inst.imm, 0)

        case .MemCopy:
            .fill(inst.a, 0, inst.imm, .readsShown(inst.b) | .readsAt(at))

        case .Load:
            .give(inst.dst, .readsShown(inst.a) | .readsAt(at))

        case .Call, .CallHost, .CallIndirect:
            .stepCall(at, inst)

        default:
            let isLong = inst.op == .Select or
                         inst.op == .MulAddF or
                         inst.op == .AtomicCompare or
                         inst.op == .Vector or
                         inst.op == .Packed
            let extra = isLong ? .readsShown(cast(u32, inst.imm & 0xFFFF_FFFF)) : 0_u64
            let reads = .readsShown(inst.a) | extra | .readsAt(at) | (isAlone(inst.op) ? 0 : .readsShown(inst.b))
            if inst.op == .Vector
            {
                .fill(inst.a, 0, 0, reads)
            }
            else
            {
                .give(inst.dst, reads)
            }
        }
    }

    mtd stepCall(at: u32, inst: *const IrInst)
    {
        let function = unwrap .function
        let program  = function.program
        let callee   = inst.op == .Call ? program.owners[inst.a] : NoValue
        if callee != NoValue and function.effects.callOf(callee) == .Test
        {
            return
        }

        if callee != NoValue and isStaleCall(program, callee)
        {
            // Somebody says that an old value is right there.
            .give(inst.dst, 0)
            return
        }

        var reads = .readsAt(at) | (inst.op == .CallIndirect ? .readsOf(inst.a) : 0)
        for i in cast(u32, inst.imm)
        {
            reads |= .readsShown(function.code.arguments[inst.b + i])
        }

        for i in cast(u32, inst.imm) where callee == NoValue or writesArgument(program, callee, i)
        {
            .fill(function.code.arguments[inst.b + i], 0, 0, reads)
        }

        .give(inst.dst, reads)
    }

    // Finds the reads that decide whether each block runs.
    mtd followTests()
    {
        let code = .function!.code
        var seen:  Array!{bool}
        var steps: Array!{u32}
        .tests.clear()
        .tests.resize(code.blocks.count)
        for block in .order
        {
            let last = code.code.opIndexPtr(code.blocks[block].first + code.blocks[block].count - 1)
            if last.op != .Branch or .after[block] == 0
            {
                continue
            }

            // The variables are those of the end of the block.
            for i in .tracked
            {
                .live[i] = .entered[block * cast(u64, .tracked) + i]
            }

            for at in code.blocks[block].first until code.blocks[block].first + code.blocks[block].count - 1
            {
                .step(at, code.code.opIndexPtr(at))
            }

            let reads = .readsOf(last.dst)
            if reads == 0
            {
                continue
            }

            // Everything until the block where the two sides meet. That a loop goes on decides of nothing: each turn starts again.
            seen.clear()
            seen.resize(code.blocks.count)
            steps.clear()
            steps.add(block)
            while not steps.isEmpty()
            {
                var next: [2] u32
                let from  = steps.popBack()
                let known = nextOf(code, from, ref next)
                for j in known where not seen[next[j]] and
                                     .after[next[j]] != 0 and
                                     next[j] + 1 != .after[block] and
                                     code.blocks[next[j]].first > code.blocks[from].first
                {
                    seen[next[j]]   = true
                    .tests[next[j]] |= reads
                    steps.add(next[j])
                }
            }
        }
    }

    // ------------------------------------------------------------------------------------------------
    // Writes

    mtd report(findings: *Array!{StrictFinding})
    {
        let function = unwrap .function
        let code     = function.code
        let program  = function.program
        for ref write, i in .writes
        {
            if i != 0 and .writes[i - 1].at == write.at
            {
                continue
            }

            // The variables are those of this instruction.
            let block = .blockOf[write.at]
            for j in .tracked
            {
                .live[j] = .entered[block * cast(u64, .tracked) + j]
            }

            for at in code.blocks[block].first until write.at
            {
                .step(at, code.code.opIndexPtr(at))
            }

            let given = .givenTo(code.code.opIndexPtr(write.at))
            let old   = .oldOf(write, given | .tests[block])

            // A test that the code makes again under the lock is the one that counts.
            let isTested = .tests[block] & .readsIn(write.storage) & ~old != 0
            if (old & given) != 0 or old != 0 and not isTested
            {
                let storage  = ref .storages[write.storage]
                let position = positionShown(function, write.at, code.code[write.at].position)
                if storage.isAtomic
                {
                    addFinding(findings, function, .StrictErrStaleValue, position)
                }
                else
                {
                    addFinding(findings, function, .StrictErrStaleValue, position, {"sym", String.from(program.names.get(storage.name))})
                }
            }
        }
    }

    // Returns the reads of a storage among those that the walk follows.
    mtd const readsIn(storage: u32)->u64
    {
        var result = 0_u64
        for i in .first until Math.min(.first + 64, .reads.count) where .reads[i].storage == storage
        {
            result |= 1_u64 << cast(u32, i - .first)
        }

        return result
    }

    // Returns the reads that a write is made from.
    mtd const givenTo(inst: *const IrInst)->u64
    {
        var result = 0_u64
        if inst.op == .Call
        {
            for i in cast(u32, inst.imm)
            {
                result |= .readsShown(.function!.code.arguments[inst.b + i])
            }

            return result
        }

        let isMade = inst.op != .MemZero
        return .readsOf(inst.a) | (isMade ? .readsShown(inst.b) : 0)
    }

    // Returns, among some reads, those of the storage of a write that another task can have written since.
    mtd oldOf(write: *const StaleAccess, reads: u64)->u64
    {
        var result = 0_u64
        for i in .first until Math.min(.first + 64, .reads.count)
        {
            let bit  = 1_u64 << cast(u32, i - .first)
            let read = ref .reads[i]
            if reads & bit == 0 or read.storage != write.storage or read.at == write.at
            {
                continue
            }

            let isOld = .storages[write.storage].isAtomic ? not .isDoneOnce(read, write) : .isOld(read, write.at)
            if isOld
            {
                result |= bit
            }
        }

        return result
    }

    // Returns whether an atomic takes a constant under the lock where it was read, as a flag that tells that something is ready.
    //
    // Whoever tests it again under this lock sees what another task did first. The value itself is not made from the old one.
    mtd const isDoneOnce(read, write: *const StaleAccess)->bool
    {
        let code  = .function!.code
        let first = .lockAt(read.at)
        let last  = .lockAt(write.at)
        let inst  = ref code.code[write.at]
        if first == null or
           last == null or
           first.taken != last.taken or
           inst.op != .Call or
           inst.imm != 2
        {
            return false
        }

        let given = .origins.definitionOf(.origins.places.argumentOf(inst, 1))
        return given != NoValue and code.code[given].op == .Const
    }

    mtd const lockAt(at: u32)->maybe *const LockedAtomic
    {
        for ref item in .atomics where item.at == at
        {
            return item
        }

        return null
    }

    // Returns whether a path goes from a read to an instruction through the lock, without reading again.
    mtd isOld(read: *const StaleAccess, target: u32)->bool
    {
        let code = .function!.code
        var steps: Array!{u32}
        .paths.clear()
        .paths.resize(code.blocks.count)
        steps.add(.blockOf[read.at])

        // The first block starts after the read.
        var isStart = true
        while not steps.isEmpty()
        {
            let block = steps.popBack()
            let range = code.blocks[block]
            let from  = isStart ? read.at + 1 : range.first
            let entry = isStart ? StalePath.Fresh : .paths[block]
            var isOut = false
            var isOld = entry & StalePath.Old != StalePath.Zero
            for at in from until range.first + range.count where not isOut
            {
                for ref event in .events where event.at == at and event.storage == read.storage
                {
                    isOld = true
                }

                if at == target and isOld
                {
                    return true
                }

                isOut = at == read.at
            }

            isStart = false
            var next: [2] u32
            let known = isOut ? 0_u32 : nextOf(code, block, ref next)
            let state = isOld ? StalePath.Old | .Fresh : .Fresh
            for j in known where .paths[next[j]] | state != .paths[next[j]]
            {
                .paths[next[j]] |= state
                steps.add(next[j])
            }
        }

        return false
    }
}

// Returns whether an operation reads only one value.
private func isAlone(op: IrOp)->bool
{
    switch op
    {
    case .Copy, .Neg, .Not, .NegF, .SqrtF, .FloorF, .CeilF, .TruncF, .RoundF, .ExtendS, .ExtendU,
         .Truncate, .IntToFloatS, .IntToFloatU, .FloatToIntS, .FloatToIntU, .FloatToFloat,
         .BitCast, .CountOnes, .LeadingZeros, .TrailingZeros, .SwapBytes, .AtomicLoad:
        return true

    default: return false
    }
}

// Gives to `next` the blocks that follow a block, and returns their number.
private func nextOf(code: *const IrFunction, block: u32, next: *[2] u32)->u32
{
    let range = code.blocks[block]
    if range.count == 0
    {
        return 0
    }

    let last = ref code.code[range.first + range.count - 1]
    switch last.op
    {
    case .Jump:
        (deref next)[0] = last.a
        return 1

    case .Branch:
        (deref next)[0] = last.a
        (deref next)[1] = last.b
        return 2

    default:
        return 0
    }
}

private func isReturn(code: *const IrFunction, block: u32)->bool
{
    let range = code.blocks[block]
    return range.count != 0 and code.code[range.first + range.count - 1].op == .Return
}

// Returns the name of a method of `Swag.AtomicValue`, or an empty text for any other function.
func nameOfAtomicCall(program: *const Program, function: u32)->string
{
    let info = ref program.functions[function]
    if info.symbol == 0 or
       program.types.kindOf(info.receiver) != .Struct or
       moduleOf(program, info.unit) != RuntimeModule
    {
        return ""
    }

    let holder = ref program.symbols[program.types.structOf(info.receiver).symbol]
    return program.names.get(holder.name) == "AtomicValue" ? program.names.get(program.symbols[info.symbol].name) : ""
}

// Returns whether a function is `Swag.stale`.
private func isStaleCall(program: *const Program, function: u32)->bool
{
    let info = ref program.functions[function]
    return info.symbol != 0 and
           info.receiver == Native.Invalid and
           moduleOf(program, info.unit) == RuntimeModule and
           program.names.get(program.symbols[info.symbol].name) == "stale"
}
