#global internal
#global namespace Semantic

using Core

// Follows the promises and the ends of channels that a function has.
//
// The end of a channel that sends owes a value, and the one that receives owes a free place. Both follow the rules of a promise, and
// each one can also wait for the other: a channel has at least one place, so that it is not full and empty at once.
//
// Who has the end of a promise that gives owes a value: another task waits for it. So the function waits for nothing while it has
// one, and one only goes where a task still owes it: to a variable, to a result, to a parameter, or to the task that captured it.

// Holds the end of a promise that gives, or an end of a channel, that the function has.
private struct OwedValue
{
    place: ThreadPlace
    name:  NameId     // Name in the source of what has it, or zero
}

private struct OwedState
{
    first, count: u32
    isKnown:      bool
    isEntered:    bool     // The walk passed there
}

// Reuses its memory from one function to the next.
struct PromiseChecker
{
    private
    {
        function: maybe *const StrictFunction
        findings: maybe *Array!{StrictFinding}
        places:   ThreadPlaces
        owed:     Array!{OwedValue}       // Those of the current instruction
        kept:     Array!{OwedValue}       // Those at the start of the blocks that something jumps to
        states:   Array!{OwedState}       // Where they are in `kept`, by block
        order:    Array!{u32}             // Blocks in the order of their code
        ends:     Array!{ThreadPlace}     // Places of the variables where a promise ends or is given
        names:    Array!{NameId}          // For each instruction, what is still owed there, or `None`
        offsets:  Array!{u64}
        at:       u32
        field:    u64         // Next one of the marks
        apart:    IrValue     // Last test of whether two variables are the same one: they never are
    }
}

private const None = Swag.U32.Max

impl PromiseChecker
{
    // Adds to `findings` the promises that a function lets go where nobody owes them, and notes where it owes one.
    mtd check(function: *const StrictFunction, findings: *Array!{StrictFinding})
    {
        .names.clear()
        if not function.effects.hasPromises()
        {
            return
        }

        .function = function
        .findings = findings
        .places.readClosure(function.program, function.code, function.info, function.effects.testCalls())
        .readEnds()
        .start()
        if not .owed.isEmpty() or not .ends.isEmpty() or .namesOne()
        {
            .names.resize(function.code.code.count)
            for ref name in .names
            {
                deref name = None
            }

            .walk()
        }

        .function = null
        .findings = null
        .places.forget()
    }

    // Returns whether the function that was checked last still owes a promise after an instruction, and its name in `name`.
    mtd const isOwedAt(at: u32, name: *NameId)->bool
    {
        if at >= .names.count or .names[at] == None
        {
            return false
        }

        deref name = .names[at]
        return true
    }

    // Returns whether the function that was checked last owes a promise somewhere.
    mtd const owesSomething()->bool => not .names.isEmpty()
}

private impl PromiseChecker
{
    // ------------------------------------------------------------------------------------------------
    // Types

    // Returns whether a function is the method `name` of the end that gives.
    mtd const isMethod(info: *const FunctionInfo, name: string)->bool
    {
        let program = .function!.program
        return info.symbol != 0 and
               info.receiver != Native.Invalid and
               isGiver(program, info.receiver) and
               program.names.get(program.symbols[info.symbol].name) == name
    }

    // Adds to `owed` the ends that a value of a type has.
    mtd add(type: TypeId, place: ThreadPlace, name: NameId)
    {
        .offsets.clear()
        findGivers(.function!.program, type, 0, ref .offsets)
        for offset in .offsets
        {
            .addOne(place.at(offset), name)
        }
    }

    mtd addOne(place: ThreadPlace, name: NameId)
    {
        for ref item in .owed where item.place.isSame(place)
        {
            return
        }

        .owed.add({place, name})
    }

    // Returns the type of the object that an address of a type shows, or the type itself.
    mtd const targetOf(type: TypeId)->TypeId
    {
        let types  = ref .function!.program.types
        let record = types.get(types.plainOf(type))
        return record.kind == .Pointer ? record.element : type
    }

    // ------------------------------------------------------------------------------------------------
    // Before the walk

    // Finds the variables where a promise is given or ends: the code generator knows their types, and the code does not.
    mtd readEnds()
    {
        let function = unwrap .function
        let program  = function.program
        .ends.clear()
        for ref inst in function.code.code where inst.op == .Call and inst.imm != 0
        {
            let info  = ref program.functions[program.owners[inst.a]]
            let first = .places.placeOf(function.code.arguments[inst.b])
            if first.root == .Slot and info.receiver != Native.Invalid
            {
                .offsets.clear()
                findGivers(program, info.receiver, 0, ref .offsets)
                for offset in .offsets
                {
                    .ends.add(first.at(offset))
                }
            }
        }
    }

    // Reads what the function owes when it starts: what its parameters and its captures have.
    mtd start()
    {
        let function = unwrap .function
        let program  = function.program
        let info     = function.info
        .owed.clear()
        for i in info.paramCount where program.params[info.firstParam + i].isMove
        {
            let param = ref program.params[info.firstParam + i]
            .add(.targetOf(param.type), {.Value, argumentOf(program, info, i), 0}, param.name)
        }

        for i in info.firstCapture until info.firstCapture + info.captureCount where info.isClosure and not program.closureCaptures[i].isAddress
        {
            let capture = ref program.closureCaptures[i]
            .add(capture.type, {.Value, function.code.paramCount - 1, capture.offset}, capture.name)
        }
    }

    // Returns whether the code can make or move one that it did not have.
    mtd const namesOne()->bool
    {
        let function = unwrap .function
        let program  = function.program
        for ref inst in function.code.code where inst.op == .Call
        {
            if hasGiver(program, program.functions[program.owners[inst.a]].returnType)
            {
                return true
            }
        }

        for ref mark in function.marks.fields where hasGiver(program, mark.type) or hasGiver(program, .targetOf(mark.type))
        {
            return true
        }

        for i in function.info.paramCount where hasGiver(program, .targetOf(program.params[function.info.firstParam + i].type))
        {
            return true
        }

        return false
    }

    // ------------------------------------------------------------------------------------------------
    // Walk

    mtd walk()
    {
        let code = .function!.code
        .kept.clear()
        .states.clear()
        .states.resize(code.blocks.count)
        .order.clear()
        .field = 0
        .apart = NoValue
        for i in cast(u32, code.blocks.count) where code.blocks[i].count != 0
        {
            .order.add(i)
        }

        .order.sort(func|code|(a, b) => code.blocks[a].first <=> code.blocks[b].first)
        for block, i in .order
        {
            if i != 0
            {
                let state = .states.opIndexPtr(block)
                state.isEntered = true
                .owed.clear()
                .owed.add(rangeOf(ref .kept, state.first, state.count))
            }

            let range = code.blocks[block]
            for at in range.first until range.first + range.count
            {
                .at = at
                .visitFields()
                .visit(code.code.opIndexPtr(at))
                .names[at] = .nameOwed(code.code.opIndexPtr(at))
            }
        }
    }

    // Returns the name of what is still owed after an instruction, or `None`. An end of a channel can wait for the other one.
    mtd const nameOwed(inst: *const IrInst)->NameId
    {
        let function = unwrap .function
        let program  = function.program
        var used: ThreadPlace
        if inst.op == .Call and
           inst.imm != 0 and
           function.effects.callOf(program.owners[inst.a]) == .Meet and
           isChannelEnd(program, program.functions[program.owners[inst.a]].receiver)
        {
            used = .places.placeOf(function.code.arguments[inst.b])
        }

        for ref item in .owed where not item.place.isSame(used)
        {
            return item.name
        }

        return None
    }

    // Notes what is owed where a block starts. A loop cannot come back with more than it started with.
    mtd leave(block: u32)
    {
        let state = .states.opIndexPtr(block)
        if state.isEntered
        {
            for ref item in .owed
            {
                var isKnown = false
                for i in state.first until state.first + state.count
                {
                    isKnown = isKnown or .kept[i].place.isSame(item.place)
                }

                if not isKnown
                {
                    .report(.StrictErrLockOrder, {"param", .textOf(item.name)})
                    return
                }
            }

            return
        }

        // What only some of the paths owe is owed.
        let first = cast(u32, .kept.count)
        for i in state.first until state.first + state.count
        {
            .kept.add(.kept[i])
        }

        for ref item in .owed
        {
            var isKnown = false
            for i in first until cast(u32, .kept.count)
            {
                isKnown = isKnown or .kept[i].place.isSame(item.place)
            }

            if not isKnown
            {
                .kept.add(item)
            }
        }

        deref state = {first, cast(u32, .kept.count) - first, true, false}
    }

    mtd visit(inst: *const IrInst)
    {
        let function = unwrap .function
        switch inst.op
        {
        case .Call:
            .visitCall(inst)

        case .CallIndirect, .CallHost:
            for i in cast(u32, inst.imm)
            {
                .lose(function.code.arguments[inst.b + i], Swag.U64.Max)
            }

        case .MemCopy:
            .copy(inst.a, inst.b, inst.imm)

        case .MemZero:
            .clear(.places.placeOf(inst.a), inst.imm)

        case .Store:
            .visitStore(inst)

        case .Load:

            // Nothing reads the state of a promise by itself.
            if .isOwedIn(.places.placeOf(inst.a).at(inst.imm), 1)
            {
                .lose(inst.a, inst.imm + 1)
            }

        case .Jump:
            .leave(inst.a)

        case .Eq:

            // An assignment that moves does nothing when both places are the same one.
            let first  = .places.placeOf(inst.a)
            let second = .places.placeOf(inst.b)
            if (.isVariable(first) and .isOwn(second) or .isVariable(second) and .isOwn(first)) and not first.isSame(second)
            {
                .apart = inst.dst
            }

        case .Branch:
            if inst.dst != .apart
            {
                .leave(inst.a)
            }

            .leave(inst.b)

        case .Return:
            .leaveFunction()

        default:
            break
        }
    }

    // Checks that a function gives what came to it: its caller does not know that it still has it.
    mtd leaveFunction()
    {
        let function   = unwrap .function
        let isInMemory = returnsInMemory(function.program, function.info.returnType)
        if isInMemory
        {
            .requireTold(function.info.returnType, {.Value, 0, 0})
        }

        for ref item in .owed where item.place.root == .Value and not (isInMemory and item.place.index == 0)
        {
            let isCapture = function.info.isClosure and item.place.index == function.code.paramCount - 1
            if not isCapture
            {
                .report(.StrictErrLockOrder, {"name", .textOf(item.name)})
                return
            }
        }
    }

    // Checks the fields that the code names, when they are not in a variable of the function.
    mtd visitFields()
    {
        let function = unwrap .function
        let program  = function.program
        let marks    = function.marks.fields
        while .field < marks.count and marks[.field].at <= .at
        {
            let mark = ref marks[.field]
            .field += 1
            let target = .targetOf(mark.type)
            if target != mark.type and hasGiver(program, target)
            {
                // Nothing would tell which one the pointer shows.
                .report(.StrictErrNotSendable, {"param", .textOf(mark.name)})
                continue
            }

            if hasGiver(program, mark.type) and
               not .isOwn(.places.placeOf(mark.address)) and
               not .isOnlyGiven(mark)
            {
                .report(.StrictErrNotSendable, {"param", .textOf(mark.name)})
            }
        }
    }

    // Returns whether a place is in a variable of this function, or of one that called it.
    mtd const isOwn(place: ThreadPlace)->bool
    {
        return place.root == .Slot or
               place.root == .Capture or
               place.root == .Value and
               place.index < .function!.code.paramCount
    }

    // Returns whether a place is in something that no address outside of the function shows, or in a variable of the program.
    mtd const isVariable(place: ThreadPlace)->bool => place.root == .Slot or place.root == .Global or .isTaken(place)

    // Returns whether the code does nothing with a field but give its value.
    mtd const isOnlyGiven(mark: *const FieldMark)->bool
    {
        let function = unwrap .function
        let place    = .places.placeOf(mark.address).at(mark.offset)
        for i in .at until cast(u32, function.code.code.count)
        {
            let inst = function.code.code.opIndexPtr(i)
            if inst.op == .Call and
               inst.imm != 0 and
               .places.placeOf(function.code.arguments[inst.b]).isSame(place)
            {
                let info = ref function.program.functions[function.program.owners[inst.a]]
                return .isMethod(info, "give") or isChannelEnd(function.program, info.receiver) and not isEnd(function.program, info)
            }

            if inst.op == .MemCopy or
               inst.op == .Store or
               inst.op == .MemZero or
               inst.op == .Jump or
               inst.op == .Branch
            {
                return false
            }
        }

        return false
    }

    // ------------------------------------------------------------------------------------------------
    // Calls

    mtd visitCall(inst: *const IrInst)
    {
        let function = unwrap .function
        let program  = function.program
        let callee   = program.owners[inst.a]
        let info     = ref program.functions[callee]
        let call     = function.effects.callOf(callee)
        if call == .Test or call == .Stop
        {
            return
        }

        // Its value or its end is what the other task waits for.
        let first = inst.imm != 0 ? function.code.arguments[inst.b] : NoValue
        if .isMethod(info, "give")
        {
            .clear(.places.placeOf(first), #sizeof(u64))
            .requireSendable(program.params[info.firstParam + info.paramCount - 1].type)
            return
        }

        if isChannelEnd(program, info.receiver) and not isEnd(program, info)
        {
            if .isMethod(info, "send")
            {
                let type = program.params[info.firstParam + info.paramCount - 1].type
                .requireSendable(type)
                .clear(.places.placeOf(.places.argumentOf(inst, 1)), program.types.sizeOf(program.types.plainOf(type)))
            }

            return
        }

        if isEnd(program, info)
        {
            .clear(.places.placeOf(first), program.types.sizeOf(info.receiver))
            return
        }

        for i in info.paramCount
        {
            let param = ref program.params[info.firstParam + i]
            let value = .places.argumentOf(inst, argumentOf(program, info, i))
            if isClosureParam(program, param.type)
            {
                if call == .Start
                {
                    .clear(.places.placeOf(value), Swag.U64.Max)
                }
                else if not function.effects.runsDuringCall(callee, i)
                {
                    .lose(value, Swag.U64.Max)
                }

                continue
            }

            let kind = program.types.kindOf(param.type)
            if kind == .Bool or kind == .Enum or TypeTable.isNumeric(kind)
            {
                continue
            }

            let target   = .targetOf(param.type)
            let isObject = target != param.type or
                           program.types.kindOf(param.type) == .Struct or
                           program.types.kindOf(param.type) == .Record
            let size = isObject and target != Native.Void ? Math.max(program.types.sizeOf(target), 1) : Swag.U64.Max
            if not program.units[info.unit].isStrict
            {
                .lose(value, size)
                continue
            }

            if param.isMove
            {
                .requireTold(target, .places.placeOf(value))
                .clear(.places.placeOf(value), size)
            }
        }

        if returnsInMemory(program, info.returnType)
        {
            .offsets.clear()
            findGivers(program, info.returnType, 0, ref .offsets)
            .put(first, 0)
        }

        let target = .targetOf(info.returnType)
        if target != info.returnType and hasGiver(program, target)
        {
            .report(.StrictErrNotSendable, {"param", nameOfCallee(program, callee)})
        }
    }

    // Checks that another task can have a value that is given or sent.
    mtd requireSendable(type: TypeId)
    {
        let function = unwrap .function
        let program  = function.program
        if function.signatures.isView(program, type) or
           function.effects.hasOwner(program, type) or
           hasGiver(program, type)
        {
            .report(.StrictErrNotSendable, {"sym", program.typeName(type)})
        }
    }

    // ------------------------------------------------------------------------------------------------
    // Places

    // Returns whether a place in some bytes has something owed.
    mtd const isOwedIn(place: ThreadPlace, size: u64)->bool
    {
        for ref item in .owed where item.place.root == place.root and item.place.index == place.index
        {
            if item.place.offset - #wrap place.offset < size
            {
                return true
            }
        }

        return false
    }

    // Forgets what some bytes have: it was given, or something else owes it.
    mtd clear(place: ThreadPlace, size: u64)
    {
        var i = 0_u64
        while i < .owed.count
        {
            let item = ref .owed[i].place
            if place.root != .Unknown and
               item.root == place.root and
               item.index == place.index and
               item.offset - #wrap place.offset < size
            {
                .owed.removeAtOrdered(i)
                continue
            }

            i += 1
        }
    }

    // Reports what an address leaves to something that does not say what it does with it.
    mtd lose(address: IrValue, size: u64)
    {
        if .owed.isEmpty()
        {
            return
        }

        var isExact = true
        let place   = .places.originOf(address, ref isExact)
        for ref item in .owed where item.place.root == place.root and item.place.index == place.index
        {
            if not isExact or item.place.offset - #wrap place.offset < size
            {
                .report(.StrictErrNotSendable, {"param", .textOf(item.name)})
                .clear(item.place, 1)
                return
            }
        }
    }

    // Checks that a type tells every promise that a value of it hands over: a closure that captured one says nothing of it.
    mtd requireTold(type: TypeId, place: ThreadPlace)
    {
        let program = .function!.program
        let size    = program.types.sizeOf(type)
        .offsets.clear()
        findGivers(program, type, 0, ref .offsets)
        for ref item in .owed where item.place.root == place.root and item.place.index == place.index
        {
            let offset = item.place.offset - #wrap place.offset
            if offset < size and not Slice.contains(.offsets.toSlice(), offset)
            {
                .report(.StrictErrNotSendable, {"param", .textOf(item.name)})
                return
            }
        }
    }

    // Moves what some bytes have to other ones.
    mtd copy(goal, from: IrValue, size: u64)
    {
        let target = .places.placeOf(goal)
        let source = .places.placeOf(from)
        .offsets.clear()
        var name    = 0_u32
        var isExact = true
        let origin  = .places.originOf(from, ref isExact)
        for ref item in .owed where item.place.root == origin.root and item.place.index == origin.index
        {
            if not isExact
            {
                // It is one element of several, and which one is not known.
                .report(.StrictErrNotSendable, {"param", .textOf(item.name)})
                return
            }

            if item.place.offset - #wrap source.offset < size
            {
                .offsets.add(item.place.offset - #wrap source.offset)
                name = item.name
            }
        }

        .clear(source, size)
        if .offsets.isEmpty()
        {
            .readShown(source, size)
        }

        // The walk knows what a variable, a constant and what was handed over have.
        if .offsets.isEmpty() and
           source.root != .Global and
           source.root != .Slot and
           not .isTaken(source)
        {
            .readKnownEnds(target, size)
        }

        // What was there is no more.
        .clear(target, size)
        .put(goal, name)
    }

    // Finds the ends that a parameter or a captured address shows, which the code takes from there.
    mtd readShown(source: ThreadPlace, size: u64)
    {
        let function = unwrap .function
        let program  = function.program
        var type     = Native.Invalid
        if source.root == .Value and source.index < function.code.paramCount
        {
            let param = paramAt(program, function.info, source.index)
            if param != NoValue and not program.params[function.info.firstParam + param].isMove
            {
                type = .targetOf(program.params[function.info.firstParam + param].type)
            }
        }
        else if source.root == .Capture
        {
            for i in function.info.firstCapture until function.info.firstCapture + function.info.captureCount where program.closureCaptures[i].offset == source.index
            {
                type = .targetOf(program.closureCaptures[i].type)
            }
        }

        if type == Native.Invalid
        {
            return
        }

        var found: Array!{u64}
        findGivers(program, type, 0, ref found)
        for offset in found where offset - #wrap source.offset < size
        {
            .offsets.add(offset - #wrap source.offset)
        }
    }

    // Finds the ends that a variable has after a write whose source tells nothing.
    mtd readKnownEnds(target: ThreadPlace, size: u64)
    {
        for ref place in .ends where place.root == target.root and
                                     place.index == target.index and
                                     place.offset - #wrap target.offset < size
        {
            .offsets.add(place.offset - #wrap target.offset)
        }
    }

    mtd visitStore(inst: *const IrInst)
    {
        let function = unwrap .function
        let place    = .places.placeOf(inst.a).at(inst.imm)
        let size     = cast(u64, widthOf(function.code.values[inst.b]))
        var value    = 0_u64
        .clear(place, size)
        if not .places.isConstant(inst.b, ref value) or value != 0
        {
            .offsets.clear()
            .readKnownEnds(place, size)
            for offset in .offsets
            {
                .addOne(place.at(offset), nameAt(function.marks, inst.a, 0))
            }
        }
    }

    // Adds what goes to an address, at each of `offsets`. Somebody has to owe it there: the function, its caller, or the task that
    // receives a closure.
    mtd put(address: IrValue, name: NameId)
    {
        let function = unwrap .function
        let place    = .places.placeOf(address)
        let isResult = place.root == .Value and
                       place.index == 0 and
                       returnsInMemory(function.program, function.info.returnType)
        if .offsets.isEmpty() or place.root != .Slot and not isResult and not .isTaken(place)
        {
            if not .offsets.isEmpty()
            {
                .report(.StrictErrNotSendable, {"param", .textOf(name)})
            }

            return
        }

        for offset in .offsets
        {
            .addOne(place.at(offset), nameAt(function.marks, address, name))
        }
    }

    // Returns whether a place is in a parameter that was handed over, or in what the closure captured.
    mtd const isTaken(place: ThreadPlace)->bool
    {
        let function = unwrap .function
        if place.root != .Value or place.index >= function.code.paramCount
        {
            return false
        }

        let param = paramAt(function.program, function.info, place.index)
        return param == NoValue ? function.info.isClosure and place.index == function.code.paramCount - 1 : function.program.params[function.info.firstParam + param].isMove
    }

    // ------------------------------------------------------------------------------------------------
    // Reports

    mtd const textOf(name: NameId)->String => String.from(name == 0 ? "promise" : .function!.program.names.get(name))

    mtd report(id: DiagnosticId, args: StrictArgument...)
    {
        let function = unwrap .function
        addFinding(unwrap .findings, function, id, positionShown(function, .at, function.code.code[.at].position), args)
    }
}

// Returns the name of the variable at an address, or `other`.
private func nameAt(marks: *const KeptMarks, address: IrValue, other: NameId)->NameId
{
    for ref mark in marks.places where mark.value == address and mark.name != 0
    {
        return mark.name
    }

    return other
}

// Returns whether a function ends the value that it receives.
private func isEnd(program: *const Program, info: *const FunctionInfo)->bool
{
    return info.receiver != Native.Invalid and
           (info.kind == .Hook or info.symbol != 0 and program.names.get(program.symbols[info.symbol].name) == "opDrop")
}

// Returns the name of a struct of the runtime, or an empty text for any other type.
private func nameInRuntime(program: *const Program, type: TypeId)->string
{
    let plain = program.types.plainOf(type)
    if program.types.kindOf(plain) != .Struct
    {
        return ""
    }

    let symbol = program.types.structOf(plain).symbol
    return symbol != 0 and moduleOf(program, program.symbols[symbol].unit) == RuntimeModule ? program.names.get(program.symbols[symbol].name) : ""
}

// Returns whether a type is an end that owes something to another task: the one of a promise that gives, or one of a channel.
func isGiver(program: *const Program, type: TypeId)->bool
{
    let name = nameInRuntime(program, type)
    return name == "Promise" or name == "Sender" or name == "Receiver"
}

// Returns whether a type is an end of a channel.
private func isChannelEnd(program: *const Program, type: TypeId)->bool
{
    let name = nameInRuntime(program, type)
    return name == "Sender" or name == "Receiver"
}

// Returns whether a value of a type has an end that owes something to another task.
func hasGiver(program: *const Program, type: TypeId)->bool
{
    var offsets: Array!{u64}
    findGivers(program, type, 0, ref offsets)
    return not offsets.isEmpty()
}

// Adds to `result` the places in a value of a type that are an end that owes something to another task.
private func findGivers(program: *const Program, type: TypeId, offset: u64, result: *Array!{u64}, depth = 0_u32)
    where ends result
{
    const MaxDepth    = 8
    const MaxElements = 64_u64
    if type == Native.Invalid or type == Native.Void or depth > MaxDepth
    {
        return
    }

    let types = ref program.types
    let plain = types.plainOf(type)
    switch types.kindOf(plain)
    {
    case .Struct, .Record:
        if isGiver(program, plain)
        {
            result.add(offset)
            return
        }

        let layout = types.structOf(plain)
        for i in layout.firstField until layout.firstField + layout.fieldCount
        {
            findGivers(program, types.fields[i].type, offset + types.fields[i].offset, result, depth + 1)
        }

    case .Array:
        let element = types.get(plain).element
        let size    = types.sizeOf(element)
        if size != 0 and hasGiver(program, element)
        {
            for i in Math.min(types.sizeOf(plain) / size, MaxElements)
            {
                findGivers(program, element, offset + i * size, result, depth + 1)
            }
        }

    default:
        break
    }
}
