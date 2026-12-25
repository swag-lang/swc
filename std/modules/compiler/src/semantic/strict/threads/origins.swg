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
}

// Holds an instruction that writes in a variable of the stack.
private struct SlotWrite
{
    at:     u32
    offset: u64
    size:   u64
    next:   u32     // Next one of the same variable plus one, or zero
}

// Finds what the values of a function lead to, whatever the order of the code.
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
        first:    Array!{u32}     // For each value, the last instruction that gives it plus one, or zero
        next:     Array!{u32}     // For each instruction, another one that gives the same value plus one, or zero
        writes:   Array!{SlotWrite}
        written:  Array!{u32}     // For each variable of the stack, its first write plus one, or zero
        seen:     Array!{u32}     // For each value, the last question that reached it
        question: u32
        captures: u32     // Parameter that shows what a closure captured, or `NoValue`
    }
}

impl ThreadOrigins
{
    // Reads a function, forgetting the previous one.
    mtd read(code: *const IrFunction, info: *const FunctionInfo, tests: [..] const u32)
    {
        .places.read(code, tests)
        .captures = info.isClosure and code.paramCount != 0 ? code.paramCount - 1 : NoValue
        .function = code
        .first.clear()
        .first.resize(code.values.count)
        .next.clear()
        .next.resize(code.code.count)
        .seen.clear()
        .seen.resize(code.values.count)
        .question = 0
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
    mtd readWays(info: *const FunctionInfo, fields: [..] const FieldMark)
        where .info keeps info
        where .fields keeps fields
    {
        .info   = info
        .fields = fields
    }

    // Leaves the function, which belongs to who calls.
    mtd forgetWays()
    {
        .info   = null
        .fields = []
    }

    // Adds to `result` what a value leads to, each thing once.
    mtd find(program: *const Program, signatures: *const StrictSignatures, value: IrValue, result: *Array!{ThreadOrigin})
        where ends result
    {
        .question += 1
        .follow(program, signatures, value, result)
    }

    // Adds to `result` what the values at a place in the memory lead to.
    mtd findContent(program: *const Program, signatures: *const StrictSignatures, address: IrValue, offset, size: u64, result: *Array!{ThreadOrigin})
        where ends result
    {
        .question += 1
        .followContent(program, signatures, address, offset, size, result)
    }

    // Adds to `result` what the variables of the stack in it show, and what this shows in turn.
    mtd findShown(program: *const Program, signatures: *const StrictSignatures, result: *Array!{ThreadOrigin})
        where ends result
    {
        // A variable is never larger than that.
        const Whole = cast(u64, Swag.U32.Max)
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
                discard .followSlot(program, signatures, place, Whole, result)
            }
        }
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

    // Returns the last instruction before `at` that writes a place of the stack, or `NoValue`.
    mtd const writeBefore(at, slot: u32, offset: u64)->u32
    {
        var result = NoValue
        var item   = .written[slot]
        while item != 0
        {
            let write = .writes.opIndexPtr(item - 1)
            if write.at < at and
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
    mtd noteWrite(at: u32, address: IrValue, offset, size: u64)
    {
        let place = .places.placeOf(address).at(offset)
        if place.root == .Slot
        {
            .writes.add({at, place.offset, size, .written[place.index]})
            .written[place.index] = cast(u32, .writes.count)
        }
    }

    mtd follow(program: *const Program, signatures: *const StrictSignatures, value: IrValue, result: *Array!{ThreadOrigin})
    {
        if value >= .seen.count or .seen[value] == .question
        {
            return
        }

        .seen[value] = .question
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
            .followInst(program, signatures, item - 1, code.code.opIndexPtr(item - 1), result)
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
                    result[i].isBelow = isOwned and (result[i].isConst or result[i].isBelow)
                    result[i].isConst = isConstView(program, field.type)
                }
            }

        case .LoadThread:
            add(result, {isThread: true})

        case .Call:
            .followResult(program, signatures, inst, result)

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

            if holder.root != .Slot or not holder.isExact
            {
                add(result, {place: holder.place, isThread: holder.isThread, isHandle: holder.isHandle, isMade: holder.isMade, isConst: holder.isConst, isBelow: holder.isBelow})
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
                isWritten = .followKept(program, signatures, inst, place, result) or isWritten
            }
        }

        return isWritten
    }

    // Adds what a call puts in a variable of the stack: its result there, or what a clause says that a parameter keeps. Returns
    // whether it is its result.
    mtd followKept(program: *const Program, signatures: *const StrictSignatures, inst: *const IrInst, place: ThreadPlace, result: *Array!{ThreadOrigin})->bool
    {
        var isResult = false
        let callee   = program.owners[inst.a]
        let info     = ref program.functions[callee]
        if returnsInMemory(program, info.returnType)
        {
            let target = .places.placeOf(.places.argumentOf(inst, 0))
            if target.root == .Slot and target.index == place.index
            {
                isResult = true
                .followResult(program, signatures, inst, result)
            }
        }

        for ref clause in signatures.of(callee).clauses where clause.kind == .Keeps and clause.subject.root == .Param
        {
            let holder = .places.placeOf(.places.argumentOf(inst, argumentOf(program, info, clause.subject.index)))
            if holder.root != .Slot or holder.index != place.index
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
        const Whole = cast(u64, Swag.U32.Max)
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

            var place = .places.placeOf(value)
            if place.root == .Slot
            {
                place.offset = 0
                discard .followSlot(program, signatures, place, Whole, result)
            }
        }
    }

    // Adds what the result of a call shows, as its signature says.
    mtd followResult(program: *const Program, signatures: *const StrictSignatures, inst: *const IrInst, result: *Array!{ThreadOrigin})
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
            let type = program.params[info.firstParam + i].type
            if isConstView(program, type) and
               not isConstView(program, info.returnType) and
               not leadsToWrites(program, signatures, type)
            {
                for j in first until result.count
                {
                    result[j].isBelow = result[j].isBelow or result[j].isConst
                }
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
        for MaxSteps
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

private func add(result: *Array!{ThreadOrigin}, origin: ThreadOrigin)
{
    for ref item in result where item.root == origin.root and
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
        return
    }

    result.add(origin)
}
