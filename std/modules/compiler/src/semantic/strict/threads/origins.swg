#global internal
#global namespace Semantic

using Core

// Holds something that a value can lead to.
struct ThreadOrigin
{
    using place: ThreadPlace     // Where it starts: a variable, a parameter, or `Unknown`
    isExact:     bool            // It is this place itself, and not something that is reached from there
    isThread:    bool            // It belongs to the variables `tls`
    isHandle:    bool            // A table of handles gave it
    isMade:      bool            // A `Swag.Once` made it: nothing changes it after
    isConst:     bool            // Its storage can only be read through this way
    isBelow:     bool            // Something that can only be read owns it
    isGiven:     bool            // A call that only received ways to read gave the value, and a field of it can show what is below them
    lanes:       u32             // Variable of the `Swag.Lanes` that gave it with `take`, when `lane` is not zero
    lane:        u32             // This call plus one, or zero
    cut:         u32             // Side of a `Swag.splitAt` that it is in plus one, or zero
}

// Limits the cuts of a cut that are followed.
private const MaxCuts = 3

// Limits the values between a cut and the task that receives one of its sides.
private const MaxFreshSteps = 16

// Size of a slice, which is the first side of what `Swag.splitAt` gives.
private const SliceSize = 16

// Holds the side of a `Swag.splitAt` that a value comes from. The slice that was cut can come from another one.
private struct CutSide
{
    at:      u32      // The call
    outer:   u32      // Side that the slice is in plus one, or zero
    isAfter: bool     // The part that starts at the position
}

// Holds an instruction that writes in a variable of the stack.
private struct SlotWrite
{
    at:     u32
    offset: u64
    size:   u64
    next:   u32      // Next one of the same variable plus one, or zero
    isFar:  bool     // It is at an unknown distance from the start, so that it can be anywhere in the variable
}

// Holds a part of the code that runs again: a jump at its end goes back to its start.
private struct LoopRange
{
    first, last: u32
}

// Finds what the values of a function lead to. What a variable shows is all that the code writes there, whatever the order, unless the
// question says where it is asked: what the code only writes after does not count then.
//
// A pointer that comes out of the storage of a variable leads to this variable, which owns what it shows or shows it too.
struct ThreadOrigins
{
    places: ThreadPlaces

    private
    {
        function: maybe *const IrFunction
        info:     maybe *const FunctionInfo
        fields:   [..] const FieldMark = []
        isNumber: Array!{bool}     // For each value, whether it is a number that the code reads in the memory, which leads nowhere
        first:    Array!{u32}     // For each value, the last instruction that gives it plus one, or zero
        next:     Array!{u32}     // For each instruction, another one that gives the same value plus one, or zero
        writes:   Array!{SlotWrite}
        written:  Array!{u32}     // For each variable of the stack, its first write plus one, or zero
        seen:     Array!{u32}     // For each value, the last question that reached it
        opened:   Array!{u32}     // For each variable of the stack, the last question that read all that it shows
        question: u32
        captures: u32     // Parameter that shows what a closure captured, or `NoValue`
        lately:   u32     // Questions about a call of `take`
        depth:    u32     // Calls of `take` that are followed now, which have their own part of `seen` and `opened`
        end:      u32     // Last instruction whose writes the question counts
        sides:    Array!{CutSide}
        loops:    Array!{LoopRange}     // Apart from each other, in the order of the code, once `hasLoops`
        hasLoops: bool
        tests:    Array!{u32}     // Functions that a configuration calls to test the code
        insides:  TypeInsides     // Used by `canHave` alone
    }
}

impl ThreadOrigins
{
    // Reads a function, forgetting the previous one.
    mtd read(code: *const IrFunction, info: *const FunctionInfo, tests: [..] const u32)
    {
        .places.read(code, tests)
        .tests.clear()
        .tests.add(tests)
        .captures = info.isClosure and code.paramCount != 0 ? code.paramCount - 1 : NoValue
        .function = code
        .first.clear()
        .first.resize(code.values.count)
        .next.clear()
        .next.resize(code.code.count)
        .seen.clear()
        .seen.resize(code.values.count)
        .isNumber.clear()
        .question = 0
        .depth    = 0
        .lately   = 0
        .sides.clear()
        .hasLoops = false
        .opened.clear()
        .opened.resize(code.slots.count)
        .writes.clear()
        .written.clear()
        .written.resize(code.slots.count)
        for ref inst, i in code.code
        {
            if inst.dst != NoValue and inst.op != .Branch
            {
                .next[i]         = .first[inst.dst]
                .first[inst.dst] = cast(u32, i) + 1
            }

            switch inst.op
            {
            case .Store:
                .noteWrite(cast(u32, i), inst.a, inst.imm, 8)

            case .MemCopy:
                .noteWrite(cast(u32, i), inst.a, 0, inst.imm)

            case .Call where not Slice.contains(tests, inst.a):
                for j in cast(u32, inst.imm)
                {
                    .noteWrite(cast(u32, i), code.arguments[inst.b + j], 0, Swag.U64.Max)
                }

            case .CallIndirect where inst.type == .Void and inst.imm != 0:

                // The first argument can be the place of the result.
                .noteWrite(cast(u32, i), code.arguments[inst.b], 0, Swag.U64.Max)

            default:
                break
            }
        }
    }

    // Reads the types of what the function has too, so that each origin says whether it can be written.
    mtd readWays(program: *const Program, facts: *const StructFacts, info: *const FunctionInfo, fields: [..] const FieldMark)
        where .insides keeps program
        where .insides keeps facts
        where .info keeps info
        where .fields keeps fields
    {
        .insides.start(program, facts)
        .info   = info
        .fields = fields
    }

    // Reads which values are numbers for the program, so that a number that comes from a value leads nowhere, even beside an address.
    mtd readNumbers(numbers: [..] const IrValue)
    {
        let code = unwrap .function
        .isNumber.resize(code.values.count)
        for value in numbers where value < code.values.count and .first[value] != 0
        {
            let at = .first[value] - 1
            .isNumber[value] = code.code[at].op == .Load and .next[at] == 0
        }
    }

    // Leaves the function, which belongs to who calls.
    mtd forgetWays()
    {
        .info   = null
        .fields = []
    }

    // Adds to `result` what a value leads to, each thing once. The writes after the instruction `end` do not count: see `endAt`.
    mtd find(program: *const Program, signatures: *const StrictSignatures, value: IrValue, result: *Array!{ThreadOrigin}, end = NoValue)
        where ends result
    {
        .end      = end
        .question += 1
        .follow(program, signatures, value, result)
    }

    // Adds to `result` what the values at a place in the memory lead to.
    mtd findContent(program: *const Program, signatures: *const StrictSignatures, address: IrValue, offset, size: u64, result: *Array!{ThreadOrigin}, end = NoValue)
        where ends result
    {
        .end      = end
        .question += 1
        .followContent(program, signatures, address, offset, size, result)
    }

    // Adds to `result` what the variables of the stack in it show, and what this shows in turn.
    mtd findShown(program: *const Program, signatures: *const StrictSignatures, result: *Array!{ThreadOrigin}, end = NoValue)
        where ends result
    {
        // A variable is never larger than that.
        const Whole = cast(u64, Swag.U32.Max)
        .end      = end
        .question += 1
        var next = 0_u64
        while next < result.count
        {
            let holder = result[next]
            next += 1
            if holder.root == .Slot
            {
                // Something at an unknown distance is anywhere in the variable.
                var place = holder.place
                place.offset = holder.isExact ? place.offset : 0
                let first = result.count
                discard .followSlot(program, signatures, place, Whole, result)

                // What the splitter shows belongs to the lane that it gave, as what a variable between them shows, unless the elements show
                // something: it can be the same for two lanes.
                let isOfLane = holder.lane != 0 and .givesValues(program, signatures, holder.lane - 1)
                for ref item in result.toSlice()[first until result.count] where isOfLane
                {
                    item.lanes = holder.lanes
                    item.lane  = holder.lane
                }
            }
        }
    }

    // Returns whether a value of type `owner` can be behind the parameter that something comes from. A variable that shows a parameter can
    // also have values of its own, which are not behind it.
    mtd canHave(program: *const Program, origin: *const ThreadOrigin, owner: TypeId)->bool
    {
        let info  = .info
        let param = info and origin.root == .Value ? paramAt(program, info, origin.index) : NoValue
        if not info or param == NoValue
        {
            return true
        }

        let type = program.params[info.firstParam + param].type
        return .insides.has(type, owner)
    }

    // Returns the last instruction that can run before `at`: the end of the loops around it, or `at` itself.
    mtd endAt(at: u32)->u32
        where ends .loops
    {
        if not .hasLoops
        {
            .readLoops()
        }

        for ref item in .loops where at >= item.first and at <= item.last
        {
            return item.last
        }

        return at
    }

    // Returns the last instruction that can run after `at` before the task that it starts ends. An instruction of `ends` waits for the task.
    mtd const endBefore(at: u32, ends: [..] const u32)->u32
    {
        let code = unwrap .function
        var isSeen: Array!{bool}
        var next:   Array!{u32}
        isSeen.resize(code.blocks.count)
        var result = at
        var from   = at + 1
        var block  = .blockAt(at)
        for
        {
            // The walk stops at the first instruction that waits.
            let range = code.blocks[block]
            var last  = range.first + range.count - 1
            var isEnd = false
            for item in ends where item >= from and item <= last
            {
                last  = item
                isEnd = true
            }

            result = Math.max(result, last)
            let inst = code.code.opIndexPtr(last)
            for target in [inst.op == .Jump or inst.op == .Branch ? inst.a : NoValue, inst.op == .Branch ? inst.b : NoValue]
            {
                if not isEnd and
                   target != NoValue and
                   code.blocks[target].count != 0 and
                   not isSeen[target]
                {
                    isSeen[target] = true
                    next.add(target)
                }
            }

            if next.count == 0
            {
                return result
            }

            block = next.popBack()
            from  = code.blocks[block].first
        }

        return result
    }

    // Returns the only instruction that gives a value, or `NoValue`.
    mtd const definitionOf(value: IrValue)->u32
    {
        let isOne = value < .first.count and
                    value >= .function!.paramCount and
                    .first[value] != 0 and
                    .next[.first[value] - 1] == 0
        return isOne ? .first[value] - 1 : NoValue
    }

    // Returns the instruction that gives a value after `at`, or the first one for `NoValue`; `NoValue` when there is none left.
    mtd const nextDefinition(value: IrValue, at: u32)->u32
    {
        let item = at == NoValue ? .first[value] : .next[at]
        return item == 0 ? NoValue : item - 1
    }

    // Returns whether several instructions give a value, or one and the caller.
    mtd const isAssigned(value: IrValue)->bool
    {
        return value < .first.count and
               .first[value] != 0 and
               (value < .function!.paramCount or .next[.first[value] - 1] != 0)
    }

    // Returns the only instruction that writes a word of the stack, which has to be a `Store`, or `NoValue`.
    mtd const onlyWriteOf(program: *const Program, place: ThreadPlace)->u32
    {
        var result = NoValue
        var item   = place.root == .Slot and not .isOpen(program, place) ? .written[place.index] : 0_u32
        while item != 0
        {
            let write = .writes.opIndexPtr(item - 1)
            item = write.next
            if write.offset >= place.offset + #sizeof(u64) or write.offset < place.offset and place.offset - write.offset >= write.size
            {
                continue
            }

            if result != NoValue or
               .function!.code[write.at].op != .Store or
               write.offset != place.offset
            {
                return NoValue
            }

            result = write.at
        }

        return result
    }

    // Returns the last instruction before `at` that writes a place of the stack, or `NoValue`.
    mtd const writeBefore(at, slot: u32, offset: u64)->u32
    {
        var result = NoValue
        var item   = .written[slot]
        while item != 0
        {
            let write = .writes.opIndexPtr(item - 1)
            if write.at < at and
               not write.isFar and
               write.offset <= offset and
               offset - write.offset < write.size and
               .function!.code[write.at].op != .Call and
               .function!.code[write.at].op != .CallIndirect and
               (result == NoValue or write.at > result)
            {
                result = write.at
            }

            item = write.next
        }

        return result
    }
}

private impl ThreadOrigins
{
    // Returns whether an address of type `type` lets write a value that can be behind the parameter that something comes from.
    mtd canShow(program: *const Program, origin: *const ThreadOrigin, type: TypeId)->bool
    {
        let record = program.types.get(program.types.plainOf(type))
        switch record.kind
        {
        case .Pointer, .BlockPointer, .Slice: return not isConstView(program, type) and .canHave(program, origin, record.element)
        case .Interface, .Any: return not isConstView(program, type)
        default: return false
        }
    }

    // Finds the parts of the code that run again. Those that touch each other are one.
    mtd readLoops()
        where ends .loops
    {
        let code = unwrap .function
        .hasLoops = true
        .loops.clear()
        for ref range in code.blocks where range.count != 0
        {
            let last = range.first + range.count - 1
            let inst = code.code.opIndexPtr(last)
            for target in [inst.op == .Jump or inst.op == .Branch ? inst.a : NoValue, inst.op == .Branch ? inst.b : NoValue]
            {
                if target != NoValue and code.blocks[target].first <= last
                {
                    .loops.add({code.blocks[target].first, last})
                }
            }
        }

        if .loops.count < 2
        {
            return
        }

        .loops.sort(func(a, b) => a.first <=> b.first)
        var count = 1_u64
        for i in 1 until .loops.count
        {
            let item = .loops[i]
            if item.first <= .loops[count - 1].last
            {
                .loops[count - 1].last = Math.max(.loops[count - 1].last, item.last)
                continue
            }

            .loops[count] = item
            count         += 1
        }

        .loops.resize(count)
    }

    mtd noteWrite(at: u32, address: IrValue, offset, size: u64)
    {
        let place = .places.placeOf(address).at(offset)
        if place.root == .Slot
        {
            .writes.add({at, place.offset, size, .written[place.index], false})
            .written[place.index] = cast(u32, .writes.count)
        }
        else if place.root == .Unknown or place.root == .Value
        {
            let slot = .slotAround(address)
            if slot != NoValue
            {
                .writes.add({at, 0, Swag.U64.Max, .written[slot], true})
                .written[slot] = cast(u32, .writes.count)
            }
        }
    }

    // Returns the variable of the stack that an address is in, at an unknown distance, or `NoValue`.
    mtd const slotAround(address: IrValue)->u32
    {
        const MaxSteps = 32
        var value = address
        for _ in MaxSteps
        {
            let place = .places.placeOf(value)
            if place.root == .Slot
            {
                return place.index
            }

            // The address is on the left of what the index gives.
            let from = place.root == .Value ? .definitionOf(place.index) : .definitionOf(value)
            if from == NoValue
            {
                return NoValue
            }

            let inst = .function!.code.opIndexPtr(from)
            if inst.op != .Add and inst.op != .Sub and inst.op != .Copy
            {
                return NoValue
            }

            value = inst.a
        }

        return NoValue
    }

    mtd follow(program: *const Program, signatures: *const StrictSignatures, value: IrValue, result: *Array!{ThreadOrigin})
    {
        if value >= .first.count or .seen[.depth * .first.count + value] == .question or value < .isNumber.count and .isNumber[value]
        {
            return
        }

        .seen[.depth * .first.count + value] = .question
        let place = .places.placeOf(value)
        if place.root == .Slot or place.root == .Global
        {
            add(result, {place: place, isExact: true})
            return
        }

        // A parameter, and what is at a known distance of it.
        let code = unwrap .function
        if place.root == .Value and .first[place.index] == 0
        {
            add(result, {place: place, isExact: true, isConst: .isConstParam(program, place.index)})
            return
        }

        // The same distance from something else.
        if place.root == .Value and place.index != value
        {
            let from = result.count
            .follow(program, signatures, place.index, result)
            for i in from until result.count
            {
                result[i].offset = result[i].offset + #wrap place.offset
            }

            return
        }

        var item = .first[value]
        while item != 0
        {
            if item - 1 <= .end
            {
                .followInst(program, signatures, item - 1, code.code.opIndexPtr(item - 1), result)
            }

            item = .next[item - 1]
        }
    }

    mtd followInst(program: *const Program, signatures: *const StrictSignatures, at: u32, inst: *const IrInst, result: *Array!{ThreadOrigin})
    {
        switch inst.op
        {
        case .Copy:
            .follow(program, signatures, inst.a, result)

        case .Select, .Add, .Sub, .And, .Or, .AtomicLoad,
             .AtomicExchange, .AtomicAdd, .AtomicCompare:

            // What is reached at an unknown distance is somewhere in the same storage.
            let from = result.count
            .follow(program, signatures, inst.a, result)
            if inst.op == .Select or inst.op == .Add
            {
                .follow(program, signatures, inst.b, result)
            }

            for i in from until result.count where inst.op != .Select
            {
                result[i].isExact = false
            }

        case .Load:
            let from = result.count
            .followContent(program, signatures, inst.a, inst.imm, 8, result)
            if let field = .fieldRead(at, inst)
            {
                let isOwned = signatures.structs.useAt(program, field) == .Owned and not (field.uses != 0 and isOfLock(program, field.uses))
                for i in from until result.count
                {
                    result[i].isBelow = isOwned and
                                        (result[i].isConst or result[i].isBelow) and
                                        .canHave(program, result[i], field.owner) or
                                        not isOwned and
                                        result[i].isGiven and
                                        .canShow(program, result[i], field.type)
                    result[i].isConst = isConstView(program, field.type)
                }
            }

        case .LoadThread:
            add(result, {isThread: true})

        case .Call:
            .followResult(program, signatures, at, inst, result)

        case .CallIndirect:
            let from = result.count
            .followUnknownResult(program, signatures, inst, 0, result)
            if result.count == from
            {
                add(result, {})
            }

        case .CallHost:
            add(result, {})

        default:
            break
        }
    }

    // Adds what a value read in the memory leads to.
    mtd followContent(program: *const Program, signatures: *const StrictSignatures, address: IrValue, offset, size: u64, result: *Array!{ThreadOrigin})
    {
        var holders: Array!{ThreadOrigin}
        .follow(program, signatures, address, ref holders)
        for ref holder in holders
        {
            if holder.root == .Value and holder.isExact and holder.index == .captures
            {
                add(result, {place: {.Capture, cast(u32, holder.offset + offset), 0}, isExact: true, isConst: .isConstCapture(program, holder.offset + offset)})
                continue
            }

            if holder.root == .Slot and not holder.isExact
            {
                // Any value of the variable can be there.
                discard .followSlot(program, signatures, {.Slot, holder.index, 0}, cast(u64, Swag.U32.Max), result)
            }

            if holder.root != .Slot or not holder.isExact
            {
                add(result, {place: holder.place, isThread: holder.isThread, isHandle: holder.isHandle, isMade: holder.isMade, isConst: holder.isConst, isBelow: holder.isBelow, isGiven: holder.isGiven})
                continue
            }

            let from = result.count
            if not .followSlot(program, signatures, holder.place.at(offset), size, result) and result.count == from
            {
                add(result, {place: holder.place})
            }
        }
    }

    // Adds what each value that the code writes at a place of the stack leads to, since each one can be there. Returns whether an
    // instruction of the function writes one.
    mtd followSlot(program: *const Program, signatures: *const StrictSignatures, place: ThreadPlace, size: u64, result: *Array!{ThreadOrigin})->bool
    {
        var isWritten = false
        var item      = .written[place.index]
        while item != 0
        {
            let write = .writes[item - 1]
            item = write.next
            if write.at > .end
            {
                // Nothing is there yet.
                isWritten = true
                continue
            }

            if write.offset >= place.offset + size or write.offset < place.offset and place.offset - write.offset >= write.size
            {
                continue
            }

            let inst = .function!.code.opIndexPtr(write.at)
            switch inst.op
            {
            case .Store:
                isWritten = true
                .follow(program, signatures, inst.b, result)

            case .MemCopy:
                isWritten = true
                .followContent(program, signatures, inst.b, place.offset > write.offset ? place.offset - write.offset : 0, size, result)

            case .CallIndirect:
                .followUnknownResult(program, signatures, inst, 1, result)

            default:
                isWritten = .followKept(program, signatures, write.at, place, size, result) or isWritten
            }
        }

        // What has the address of a variable can put there a lane that another call gave.
        if .lately != 0 and .isOpen(program, {.Slot, place.index, 0}, signatures: signatures)
        {
            for ref item in result
            {
                item.lane = 0
            }
        }

        return isWritten
    }

    // Adds what a call puts in a variable of the stack: its result there, or what a clause says that a parameter keeps. Returns
    // whether it is its result.
    mtd followKept(program: *const Program, signatures: *const StrictSignatures, at: u32, place: ThreadPlace, size: u64, result: *Array!{ThreadOrigin})->bool
    {
        var isResult = false
        let inst     = .function!.code.opIndexPtr(at)
        let callee   = program.owners[inst.a]
        let info     = ref program.functions[callee]
        if returnsInMemory(program, info.returnType)
        {
            let target = .places.placeOf(.places.argumentOf(inst, 0))
            if (target.root == .Slot ? target.index : .slotAround(.places.argumentOf(inst, 0))) == place.index
            {
                isResult = true
                let offset = place.offset - #wrap target.offset
                if target.root == .Slot and
                   place.offset >= target.offset and
                   .depth < MaxCuts and
                   isSplitAt(program, info) and
                   (offset >= SliceSize or offset + size <= SliceSize)
                {
                    .followSide(program, signatures, at, inst, offset >= SliceSize, result)
                }
                else
                {
                    .followResult(program, signatures, at, inst, result)
                }
            }
        }

        for ref clause in signatures.of(callee).clauses where clause.kind == .Keeps and clause.subject.root == .Param
        {
            let holder = .places.placeOf(.places.argumentOf(inst, argumentOf(program, info, clause.subject.index)))
            if holder.root != .Slot or holder.index != place.index
            {
                continue
            }

            // A container of numbers keeps a copy.
            if .info != null and not .canKeep(info.firstParam + clause.subject.index)
            {
                continue
            }

            for ref kept in rangeOf(ref program.clausePlaces, clause.firstPlace, clause.placeCount) where kept.root == .Param
            {
                .follow(program, signatures, .places.argumentOf(inst, argumentOf(program, info, kept.index)), result)
            }
        }

        return isResult
    }

    // Adds what the result of a call through a value can show, from the argument `first`: everything that the function receives, with
    // what a closure captured.
    mtd followUnknownResult(program: *const Program, signatures: *const StrictSignatures, inst: *const IrInst, first: u32, result: *Array!{ThreadOrigin})
    {
        let code = unwrap .function
        for i in first until cast(u32, inst.imm)
        {
            let value = code.arguments[inst.b + i]
            let from  = result.count
            .follow(program, signatures, value, result)
            for j in from until result.count
            {
                result[j].isExact = false
            }

            .followShown(program, signatures, value, result)
        }
    }

    // Adds what a variable of the stack shows when a value is its address, once for each question.
    mtd followShown(program: *const Program, signatures: *const StrictSignatures, value: IrValue, result: *Array!{ThreadOrigin})
    {
        // A variable is never larger than that.
        const Whole = cast(u64, Swag.U32.Max)
        var place = .places.placeOf(value)
        let at    = .depth * .written.count + place.index
        if place.root == .Slot and .opened[at] != .question
        {
            .opened[at]  = .question
            place.offset = 0
            discard .followSlot(program, signatures, place, Whole, result)
        }
    }

    // Adds what the result of a call shows, as its signature says.
    mtd followResult(program: *const Program, signatures: *const StrictSignatures, at: u32, inst: *const IrInst, result: *Array!{ThreadOrigin})
    {
        let lanes = .lanesOf(program, inst)
        if lanes == NoValue
        {
            .followShownBy(program, signatures, inst, result)
            return
        }

        var found: Array!{ThreadOrigin}
        .followApart(program, signatures, inst, ref found)
        for ref item in found
        {
            // The parts of an outer splitter are not known any more.
            item.lanes = lanes
            item.lane  = at + 1
            add(result, item)
        }
    }

    // Adds what one side of a `Swag.splitAt` shows.
    mtd followSide(program: *const Program, signatures: *const StrictSignatures, at: u32, inst: *const IrInst, isAfter: bool, result: *Array!{ThreadOrigin})
    {
        var found: Array!{ThreadOrigin}
        .followApart(program, signatures, inst, ref found)
        for ref item in found
        {
            // Nothing tells where the second side starts.
            item.isExact = item.isExact and not isAfter
            item.cut     = .sideOf(at, item.cut, isAfter)
            add(result, item)
        }
    }

    // Returns the number of a side, or zero when the slice comes from the same call.
    mtd sideOf(at, outer: u32, isAfter: bool)->u32
    {
        var item = outer
        while item != 0
        {
            if .sides[item - 1].at == at
            {
                return 0
            }

            item = .sides[item - 1].outer
        }

        for ref side, i in .sides where side.at == at and side.outer == outer and side.isAfter == isAfter
        {
            return cast(u32, i) + 1
        }

        .sides.add({at, outer, isAfter})
        return cast(u32, .sides.count)
    }

    // Adds what a call shows as a question of its own: it is apart from what the rest of the question finds, even in the same storage.
    mtd followApart(program: *const Program, signatures: *const StrictSignatures, inst: *const IrInst, result: *Array!{ThreadOrigin})
    {
        .depth += 1
        if .seen.count == .depth * .first.count
        {
            .seen.resize((.depth + 1) * .first.count)
            .opened.resize((.depth + 1) * .written.count)
        }

        const LaneQuestions = 0x80000000_u32
        let question = .question
        .lately   += 1
        .question = .lately | LaneQuestions
        .followShownBy(program, signatures, inst, result)
        .question = question
        .depth    -= 1
    }

    // Returns the only instruction that can write a part of a variable, or `NoValue`. A call that only reads the variable does not count, nor
    // what `without` does with its address.
    mtd const lastWriteOf(program: *const Program, place: ThreadPlace, size: u64, without: u32)->u32
    {
        let code   = unwrap .function
        var result = NoValue
        var item   = place.root == .Slot and not .isOpen(program, place, without) ? .written[place.index] : 0_u32
        while item != 0
        {
            let write = .writes.opIndexPtr(item - 1)
            item = write.next
            if write.offset >= place.offset + size or write.offset < place.offset and place.offset - write.offset >= write.size
            {
                continue
            }

            // `isOpen` refused every call that can change its argument, so what is left gives its result there.
            let inst = code.code.opIndexPtr(write.at)
            if inst.op == .Call and
               not (returnsInMemory(program, program.functions[program.owners[inst.a]].returnType) and isInSlot(.places.placeOf(code.arguments[inst.b]), place))
            {
                continue
            }

            if result != NoValue or write.isFar
            {
                return NoValue
            }

            result = write.at
        }

        return result
    }

    // Returns whether a value at `at` comes from the last run of the call `from`.
    internal mtd const isFresh(program: *const Program, signatures: *const StrictSignatures, at: u32, value: IrValue, from: u32, depth = 0_u32)->bool
    {
        let item = .definitionOf(value)
        if item == NoValue or
           depth > MaxFreshSteps or
           .places.placeOf(value).root == .Slot or
           .reaches(from, at, item)
        {
            return false
        }

        let inst = .function!.code.opIndexPtr(item)
        switch inst.op
        {
        case .Copy:      return .isFresh(program, signatures, item, inst.a, from, depth + 1)
        case .Add, .Sub: return .isDistance(inst.b) and .isFresh(program, signatures, item, inst.a, from, depth + 1)
        case .Load:      return .isPlaceFresh(program, signatures, item, .places.placeOf(inst.a).at(inst.imm), 8, from, depth + 1)
        case .Call:      return .isCallFresh(program, signatures, item, inst, from, depth + 1)
        default:         return false
        }
    }

    // Returns whether a value is a number, and never an address.
    mtd const isDistance(value: IrValue)->bool
    {
        let item = .definitionOf(value)
        if item == NoValue
        {
            return false
        }

        switch .function!.code[item].op
        {
        case .Const, .Mul, .Shl, .ExtendS, .ExtendU: return true
        default: return false
        }
    }

    // Returns whether `size` bytes that a variable has at `at` come from the last run of the call `from`.
    internal mtd const isPlaceFresh(program: *const Program, signatures: *const StrictSignatures, at: u32, place: ThreadPlace, size: u64, from: u32, depth = 0_u32, without = NoValue)->bool
    {
        let write = .lastWriteOf(program, place, size, without)
        if write == from
        {
            return true
        }

        if write == NoValue or .reaches(from, at, write)
        {
            return false
        }

        let inst = .function!.code.opIndexPtr(write)
        switch inst.op
        {
        case .Store:
            return .isFresh(program, signatures, write, inst.b, from, depth + 1)

        case .MemCopy:
            let source = .places.placeOf(inst.b)
            let target = .places.placeOf(inst.a)
            return source.root == .Slot and
                   place.offset >= target.offset and
                   depth < MaxFreshSteps and
                   .isPlaceFresh(program, signatures, write, source.at(place.offset - target.offset), size, from, depth + 1)

        case .Call:
            return .isCallFresh(program, signatures, write, inst, from, depth + 1)

        default:
            return false
        }
    }

    // Returns whether each view that a call receives comes from the last run of the call `from`.
    mtd const isCallFresh(program: *const Program, signatures: *const StrictSignatures, at: u32, inst: *const IrInst, from, depth: u32)->bool
    {
        if at == from
        {
            return true
        }

        let info = ref program.functions[program.owners[inst.a]]
        for i in info.paramCount
        {
            let type  = program.params[info.firstParam + i].type
            let value = .places.argumentOf(inst, argumentOf(program, info, i))
            if not signatures.isView(program, type) and not TypeTable.isAggregate(program.types.storageKind(type))
            {
                continue
            }

            if not .isFresh(program, signatures, at, value, from, depth + 1)
            {
                return false
            }
        }

        return true
    }

    // Returns whether the elements of the lane that a `take` gives show nothing.
    mtd const givesValues(program: *const Program, signatures: *const StrictSignatures, at: u32)->bool
    {
        // It is a slice, or it starts with one.
        const MaxDepth = 4
        var type = program.functions[program.owners[.function!.code[at].a]].returnType
        for _ in MaxDepth
        {
            let record = program.types.get(program.types.plainOf(type))
            if record.kind != .Struct
            {
                return record.kind == .Slice and not signatures.isView(program, record.element)
            }

            let layout = ref program.types.structs[record.index]
            if layout.fieldCount == 0
            {
                return false
            }

            type = program.types.fields[layout.firstField].type
        }

        return false
    }

    // Returns the variable that a `take` of a splitter changes, or `NoValue` when nothing tells that its lanes are apart.
    mtd const lanesOf(program: *const Program, inst: *const IrInst)->u32
    {
        const MaxDepth = 2
        if .depth >= MaxDepth or not isTakeOf(program, program.functions.opIndexPtr(program.owners[inst.a]))
        {
            return NoValue
        }

        let place = .places.placeOf(.places.argumentOf(inst, 1))
        return place.root == .Slot and place.offset == 0 and .isSplitter(program, place) ? place.index : NoValue
    }

    // Returns whether a splitter is made once in a variable, and only its own methods can change it after.
    mtd const isSplitter(program: *const Program, place: ThreadPlace)->bool
    {
        let code = unwrap .function
        var made = NoValue
        for ref inst, i in code.code
        {
            switch inst.op
            {
            case .Call where inst.imm != 0 and .places.placeOf(code.arguments[inst.b]).isSame(place):
                let info = program.functions.opIndexPtr(program.owners[inst.a])
                if returnsInMemory(program, info.returnType)
                {
                    if made != NoValue or not isLanesOf(program, info)
                    {
                        return false
                    }

                    made = cast(u32, i)
                }

            case .Store, .MemCopy, .MemZero where isInSlot(.places.placeOf(inst.a), place):
                return false

            default:
                break
            }
        }

        // Another one at the same place would give the same lanes again.
        return made != NoValue and not .reaches(made, made, NoValue) and not .isOpen(program, place)
    }

    // Returns whether something that is not followed can change a variable of the stack, because it has its address. The instruction
    // `without` gives it to code that only reads the variable. With `signatures`, a call that finds there a type without any view does not
    // count, since it can put no view there.
    mtd const isOpen(program: *const Program, place: ThreadPlace, without = NoValue, signatures: maybe *const StrictSignatures = null)->bool
    {
        let code = unwrap .function
        for ref inst, i in code.code
        {
            switch inst.op
            {
            case .Call where not Slice.contains(.tests.toSlice(), inst.a):
                let info  = program.functions.opIndexPtr(program.owners[inst.a])
                let first = returnsInMemory(program, info.returnType) ? 1_u32 : 0
                for j in first until cast(u32, inst.imm) where isInSlot(.places.placeOf(code.arguments[inst.b + j]), place)
                {
                    let isOwn = j == first and
                                (isLaneMethod(program, info) or
                                 isMethodOf(program, info, "Rects") or
                                 isDropOfRects(program, info))
                    if not isOwn and not readsArgument(program, inst, j) and (signatures == null or canPutView(program, signatures, info, j))
                    {
                        return true
                    }
                }

            case .CallIndirect, .CallHost:
                for j in cast(u32, inst.imm) where isInSlot(.places.placeOf(code.arguments[inst.b + j]), place)
                {
                    return true
                }

            case .Store where i != without and isInSlot(.places.placeOf(inst.b), place):
                return true

            case .Vector, .AtomicStore, .AtomicAdd, .AtomicAnd,
                 .AtomicOr, .AtomicXor, .AtomicExchange, .AtomicCompare where isInSlot(.places.placeOf(inst.a), place):
                return true

            case .Copy, .BitCast, .Add, .Sub, .And, .Or, .Xor, .Select:

                // An address that is not followed any more.
                let isFrom = isInSlot(.places.placeOf(inst.a), place) or
                             inst.op != .Copy and
                             inst.op != .BitCast and
                             isInSlot(.places.placeOf(inst.b), place)
                if isFrom and not isInSlot(.places.placeOf(inst.dst), place)
                {
                    return true
                }

            default:
                break
            }
        }

        return false
    }

    // Returns the call of `Swag.splitAt` that puts two origins on its two sides, or `NoValue`. Its runs can have other sides.
    internal mtd const cutBetween(left, right: *const ThreadOrigin)->u32
    {
        var first = left.cut
        while first != 0
        {
            let side   = .sides.opIndexPtr(first - 1)
            var second = right.cut
            while second != 0
            {
                let other = .sides.opIndexPtr(second - 1)
                if other.at == side.at
                {
                    if other.isAfter != side.isAfter
                    {
                        return side.at
                    }

                    break
                }

                second = other.outer
            }

            first = side.outer
        }

        return NoValue
    }

    // Returns whether the code can go from the end of an instruction to another one without the instruction `without`.
    internal mtd const reaches(from, goal, without: u32)->bool
    {
        let code  = unwrap .function
        let start = .blockAt(from)
        let stop  = without == NoValue ? NoValue : .blockAt(without)
        let range = code.blocks[start]
        if goal > from and goal < range.first + range.count and (without <= from or without >= goal)
        {
            return true
        }

        if stop == start and without > from
        {
            return false
        }

        // From the start of each block that follows.
        var isSeen: Array!{bool}
        var next:   Array!{u32}
        isSeen.resize(code.blocks.count)
        next.add(start)
        while next.count != 0
        {
            let block = next.popBack()
            let last  = code.code.opIndexPtr(code.blocks[block].first + code.blocks[block].count - 1)
            for target in [last.op == .Jump or last.op == .Branch ? last.a : NoValue, last.op == .Branch ? last.b : NoValue]
            {
                if target == NoValue or isSeen[target]
                {
                    continue
                }

                isSeen[target] = true
                let first = code.blocks[target].first
                let end   = first + code.blocks[target].count
                if goal >= first and goal < end and (stop != target or without >= goal)
                {
                    return true
                }

                if stop != target
                {
                    next.add(target)
                }
            }
        }

        return false
    }

    internal mtd const blockAt(at: u32)->u32
    {
        for ref range, block in .function!.blocks where at >= range.first and at < range.first + range.count
        {
            return cast(u32, block)
        }

        return 0
    }

    // Returns whether the ways are asked, and what a parameter is the address of can keep a view.
    mtd canKeep(param: u32)->bool => .info != null and .insides.canKeep(param)

    mtd followShownBy(program: *const Program, signatures: *const StrictSignatures, inst: *const IrInst, result: *Array!{ThreadOrigin})
    {
        let callee = program.owners[inst.a]
        let info   = ref program.functions[callee]
        let from   = result.count
        let name   = info.symbol == 0 ? "" : program.names.get(program.symbols[info.symbol].name)
        if name == "__tlsVarPtr"
        {
            add(result, {isThread: true})
            return
        }

        let shown  = signatures.of(callee).result
        let holder = program.types.kindOf(info.receiver) != .Struct ? "" : program.names.get(program.symbols[program.types.structOf(info.receiver).symbol].name)
        for i in info.paramCount where shown & (1_u64 << Math.min(i, 63)) != 0
        {
            let first = result.count
            .follow(program, signatures, .places.argumentOf(inst, argumentOf(program, info, i)), result)
            let type    = program.params[info.firstParam + i].type
            let held    = TypeTable.isAddress(program.types.kindOf(type)) ? program.types.get(type).element : type
            let isBelow = isConstView(program, type) and
                          not isConstView(program, info.returnType) and
                          not leadsToWrites(program, signatures, type)

            // The result can also be what the value shows, as the part that a splitter gives. The ways need what a variable shows too, as the
            // elements of a container, and not what it owns: a copy has its own.
            let isHolder = .canKeep(info.firstParam + i)
            if isHolder or (.info == null or isBelow) and signatures.isView(program, held)
            {
                .followShown(program, signatures, .places.argumentOf(inst, argumentOf(program, info, i)), result)
            }

            for j in first until result.count where isBelow
            {
                result[j].isBelow = result[j].isBelow or result[j].isConst
                result[j].isGiven = result[j].isGiven or result[j].isBelow
            }
        }

        let isConst = isConstView(program, info.returnType)
        for i in from until result.count
        {
            result[i].isExact  = false
            result[i].isConst  = isConst
            result[i].isHandle = result[i].isHandle or holder == "HandleTable"
            result[i].isMade   = result[i].isMade or holder == "Once"
        }
    }
}

private impl ThreadOrigins
{
    // Returns the field that an instruction reads, or null.
    internal mtd const fieldRead(at: u32, inst: *const IrInst)->maybe *const FieldMark
    {
        // The marks are in the order of the instructions, and the read follows the one of its field.
        var low  = 0_u64
        var high = .fields.count
        while low < high
        {
            let middle = (low + high) / 2
            if .fields[middle].at <= at
            {
                low = middle + 1
            }
            else
            {
                high = middle
            }
        }

        const MaxSteps = 8
        for _ in MaxSteps
        {
            if low == 0
            {
                return null
            }

            low -= 1
            if .fields[low].address == inst.a and .fields[low].offset == inst.imm
            {
                return ref .fields[low]
            }
        }

        return null
    }

    mtd const isConstParam(program: *const Program, index: u32)->bool
    {
        let info = .info
        if not info
        {
            return false
        }

        let param = paramAt(program, info, index)
        return param != NoValue and isConstView(program, program.params[info.firstParam + param].type)
    }

    mtd const isConstCapture(program: *const Program, offset: u64)->bool
    {
        let info = .info
        if not info
        {
            return false
        }

        let capture = captureIn(program, info, offset)
        return capture != null and (capture.isAddress ? not (capture.flags & .Mutable) : isConstView(program, capture.type))
    }
}

// Returns whether a type shows a storage that it does not let write.
func isConstView(program: *const Program, type: TypeId)->bool
{
    // What a strict source says of a type changes neither its kind nor its flags.
    let record = program.types.get(type)
    return (record.kind == .Pointer or record.kind == .BlockPointer or record.kind == .Slice) and record.flags & .Const != .Zero
}

// Returns whether a function belongs to a splitter that has a `take`: `Swag.Lanes`, `Swag.TileRuns` or `Swag.RectRuns`.
func isLaneMethod(program: *const Program, info: *const FunctionInfo)->bool
{
    return isMethodOf(program, info, "Lanes") or
           isMethodOf(program, info, "TileRuns") or
           isMethodOf(program, info, "RectRuns")
}

// Returns whether a function ends a `Swag.Rects`, or the table that it owns. No lane can come from there.
private func isDropOfRects(program: *const Program, info: *const FunctionInfo)->bool
{
    if info.kind != .Hook or info.hook & .Drop == .Zero
    {
        return isMethodOf(program, info, "RectTable")
    }

    let holder = program.types.kindOf(info.receiver) == .Struct ? program.types.structOf(info.receiver).symbol : 0_u32
    return holder != 0 and
           moduleOf(program, program.symbols[holder].unit) == RuntimeModule and
           program.names.get(program.symbols[holder].name) == "Rects"
}

// Returns whether a function is the `take` of a splitter.
func isTakeOf(program: *const Program, info: *const FunctionInfo)->bool
{
    return isLaneMethod(program, info) and program.names.get(program.symbols[info.symbol].name) == "take"
}

// Returns whether a function gives a new splitter that has a `take`: `Swag.lanesOf`, or `runs` of `Swag.Tiles` or `Swag.Rects`.
private func isLanesOf(program: *const Program, info: *const FunctionInfo)->bool
{
    let name = info.symbol == 0 ? "" : program.names.get(program.symbols[info.symbol].name)
    return name == "runs" and
           (isMethodOf(program, info, "Tiles") or isMethodOf(program, info, "Rects")) or
           name == "lanesOf" and
           info.receiver == Native.Invalid and
           moduleOf(program, info.unit) == RuntimeModule
}

// Returns whether a function is `Swag.splitAt`.
private func isSplitAt(program: *const Program, info: *const FunctionInfo)->bool
{
    return info.symbol != 0 and
           info.receiver == Native.Invalid and
           moduleOf(program, info.unit) == RuntimeModule and
           program.names.get(program.symbols[info.symbol].name) == "splitAt"
}

private func add(result: *Array!{ThreadOrigin}, origin: ThreadOrigin)
{
    for ref item in result where item.root == origin.root and
                                 item.lane == origin.lane and
                                 item.cut == origin.cut and
                                 item.index == origin.index and
                                 item.isThread == origin.isThread and
                                 (item.offset == origin.offset or not item.isExact)
    {
        // The rest of the storage covers the place.
        item.isExact  = item.isExact and origin.isExact
        item.isHandle = item.isHandle or origin.isHandle
        item.isMade   = item.isMade and origin.isMade
        item.isConst  = item.isConst or origin.isConst
        item.isBelow  = item.isBelow or origin.isBelow
        item.isGiven  = item.isGiven or origin.isGiven
        return
    }

    result.add(origin)
}
