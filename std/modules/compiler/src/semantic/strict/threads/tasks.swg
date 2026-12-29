#global internal
#global namespace Semantic

using Core

// What a function leaves to the tasks that it starts, and what it does with it before their end.
//
// Storage that a task writes is for this task alone until a `join`, and storage that a task reads is written by nobody. The
// signatures tell what the callee starts.

// Holds a parameter that a function leaves to a task.
struct TaskLend
{
    param:    u32      // Number of the parameter
    group:    u32      // Parameter that holds the group, or `NoValue` when the task ends before the call
    isWrite:  bool     // The task can write it
    isShared: bool     // Every task can use it at the same time
    isMany:   bool     // It is a closure that several tasks can run at the same time
}

// Holds the first write of a closure through a value that it captured.
struct TaskWrite
{
    capture:  u64     // Place of this value
    position: u32
}

// Holds something that a call leaves to a task.
struct Loan
{
    using origin: ThreadOrigin
    size:         u64             // Bytes from its place, when it is exact
    at:           u32             // The call
    item:         u32             // Which value of this call it is
    group:        ThreadPlace     // Where the group is, or `Unknown` when nothing ends the loan
    isJoined:     bool            // The task ends before the call
    isDeep:       bool            // The group is somewhere in the object that was named: no wait ends the loan
    isWrite:      bool
    isPlain:      bool     // The task can write it in another way than its atomics do
    isShared:     bool
    isRefused:    bool        // The task cannot have it
    isMany:       bool        // It is a closure that nothing names, and several tasks can run it at the same time
    isObject:     bool        // The task uses it where it is, and has no copy
    isRenewed:    bool        // `Swag.Lanes.take` gives another lane each time the code comes here
    hasOwner:     bool        // The object leads to the one that owns it
    name:         NameId      // Name in the source
    value:        IrValue     // What the task receives, or `NoValue`
    position:     u32         // Where the task writes it first, or `NoValue`
    write:        u32         // The instruction that puts it in the closure, or `NoValue` for an argument
    shown:        u64         // Bytes of the variable that shows it, when the closure has the address of this variable
    isRead:       bool        // The closure only reads this variable
}

// Holds a value that goes to a task, before it is known what it leads to.
private struct SentValue
{
    type:     TypeId
    name:     NameId
    isWrite:  bool
    isShared: bool
    hasOwner: bool     // The object leads to the one that owns it
    size:     u64
    value:    IrValue = NoValue
    position: u32     = NoValue
    write:    u32     = NoValue     // The instruction that puts it in the closure
    shown:    u64      // Bytes of the variable that shows it, when the closure has the address of this variable
    isRead:   bool     // The closure only reads this variable
    isMany:   bool     // It is a closure that nothing names, and several tasks can run it at the same time
    item:     u32      // The parameter that receives the closure, plus one, or zero for the one of a new task
    isObject: bool     // The task uses it where it is, and has no copy
    isWhole:  bool     // `name` is only the one of the parameter that receives the closure
    isKnown:  bool     // `position` is the only one, or there is no write
    isShown:  bool     // The captured value shows it, among other things
    isBehind: bool     // It is only read, and what it shows is written
}

// Walks a function until the turns of its loops leave nothing new, and once more to report.
struct TaskChecker
{
    private
    {
        function:  maybe *const StrictFunction
        findings:  maybe *Array!{StrictFinding}
        origins:   ThreadOrigins
        turns:     TurnChecker
        behind:    BehindReader
        loans:     Array!{Loan}     // In the order of the calls
        order:     Array!{u32}      // Blocks in the order of their code
        entered:   Array!{bool}     // For each block, the loans that are open where it starts
        live:      Array!{bool}     // Those that are open now, by number
        found:     Array!{ThreadOrigin}
        others:    Array!{ThreadOrigin}
        reported:  Array!{u64}
        isLast:    bool     // This walk reports
        isChanged: bool     // It found something new where a block starts
        isStarted: bool     // Something is lent now
    }
}

impl TaskChecker
{
    // Adds to `findings` the mistakes of a function.
    mtd check(function: *const StrictFunction, findings: *Array!{StrictFinding})
        where ends .found
        where ends .loans
        where ends .turns
        where ends findings
    {
        .loans.clear()
        if not lendsSomething(function)
        {
            if function.effects.isTurn(function.index) or function.effects.isRunByMany(function.index)
            {
                .turns.check(function, ref .loans, findings)
            }

            return
        }

        .function = function
        .findings = findings
        .origins.read(function.code, function.info, function.effects.testCalls())
        .origins.readNumbers(function.marks.counts)
        .readLoans(function.effects, function.signatures)
        .walk()
        if function.effects.isTurn(function.index) or function.effects.isRunByMany(function.index)
        {
            .turns.check(function, ref .loans, findings)
        }

        .function = null
        .findings = null
    }

    // Returns whether the function that was checked last gives a variable of the stack to a task.
    mtd const isEverLent(slot: u32)->bool
    {
        for ref loan in .loans where loan.root == .Slot and loan.index == slot
        {
            return true
        }

        return false
    }

    // Returns whether a task can use a variable of the stack at an instruction of the function that was checked last.
    mtd const isLentAt(function: *const StrictFunction, at, slot: u32)->bool
    {
        for ref loan, i in .loans where loan.root == .Slot and loan.index == slot and not loan.isJoined
        {
            // From the start of the block of this instruction.
            for ref range, block in function.code.blocks where range.first <= at and at < range.first + range.count
            {
                var isLive = .entered[block * .loans.count + i]
                for j in range.first until at where function.code.code[j].op == .Call
                {
                    let inst  = function.code.code.opIndexPtr(j)
                    let isEnd = function.effects.callOf(function.program.owners[inst.a]) == .Join and
                                loan.group.isSame(.origins.places.placeOf(receiverOf(function.program, ref .origins.places, inst)))
                    isLive = loan.at == j or isLive and (not isEnd or loan.isDeep)
                }

                if isLive
                {
                    return true
                }
            }
        }

        return false
    }

    // Adds to `result` the parameters that a function leaves to tasks, which its callers must know.
    mtd readLends(function: *const StrictFunction, result: *Array!{TaskLend})
        where ends .found
        where ends .loans
        where ends result
    {
        .loans.clear()
        if not lendsSomething(function)
        {
            return
        }

        .function = function
        .origins.read(function.code, function.info, function.effects.testCalls())
        .origins.readNumbers(function.marks.counts)
        .readLoans(function.effects, function.signatures)
        let program = function.program
        for ref loan in .loans where loan.root == .Value
        {
            let param = paramAt(program, function.info, loan.index)
            let group = loan.group.root == .Value ? paramAt(program, function.info, loan.group.index) : NoValue
            if param == NoValue
            {
                continue
            }

            // Whatever ends the task before the call returns, nothing of it is left. Otherwise, the caller has it still.
            let isEnded = loan.isJoined or loan.group.root == .Slot
            var isKnown = false
            for ref item in deref result where item.param == param and item.group == (isEnded ? NoValue : group)
            {
                item.isWrite  = item.isWrite or loan.isWrite
                item.isShared = item.isShared and loan.isShared
                isKnown       = true
            }

            if not isKnown
            {
                result.add({param: param, group: isEnded ? NoValue : group, isWrite: loan.isWrite, isShared: loan.isShared})
            }
        }

        .function = null
    }
}

impl TaskChecker
{
    // Adds to `result` what a closure writes through what it captured.
    mtd readWrites(function: *const StrictFunction, result: *Array!{TaskWrite})
        where ends .found
        where ends .loans
        where ends .turns
        where ends result
    {
        .function = function
        .origins.read(function.code, function.info, function.effects.testCalls())
        .origins.readNumbers(function.marks.counts)
        .loans.clear()
        .readLoans(function.effects, function.signatures)
        .turns.readWrites(function, ref .loans, result)
        .function = null
    }
}

private impl TaskChecker
{
    mtd report(id: DiagnosticId, at: u32, args: StrictArgument...)
    {
        let function = unwrap .function
        addFinding(unwrap .findings, function, id, positionShown(function, at, function.code.code[at].position), args)
    }

    // ------------------------------------------------------------------------------------------------
    // Loans

    // Finds everything that the calls leave to tasks.
    mtd readLoans(effects: *const ThreadEffects, signatures: *const StrictSignatures)
    {
        let function = unwrap .function
        let program  = function.program
        for ref inst, i in function.code.code where inst.op == .Call
        {
            let callee = program.owners[inst.a]
            let at     = cast(u32, i)
            if effects.callOf(callee) == .Start
            {
                .readStart(at, inst)
                continue
            }

            let info = ref program.functions[callee]
            for ref lend in effects.lendsOf(callee)
            {
                let isOne = lend.group != NoValue and isClosureParam(program, program.params[info.firstParam + lend.param].type)
                if lend.isMany or isOne
                {
                    let closure = .origins.places.argumentOf(inst, argumentOf(program, info, lend.param))
                    let body    = effects.closureAt(program, ref .origins.places, .origins.places.placeOf(closure))
                    let group   = isOne ? .origins.places.placeOf(.origins.places.argumentOf(inst, argumentOf(program, info, lend.group))) : ThreadPlace{}
                    let first = .loans.count
                    .readClosure(at, closure, body, group, lend.isMany, {isMany: lend.isMany, item: lend.param + 1, name: program.params[info.firstParam + lend.param].name})
                    if isOne
                    {
                        .markDeep(first, info, lend.group)
                    }

                    continue
                }

                let type  = program.params[info.firstParam + lend.param].type
                let name  = program.params[info.firstParam + lend.param].name
                let place = lend.group == NoValue ? ThreadPlace{} : .origins.places.placeOf(.origins.places.argumentOf(inst, argumentOf(program, info, lend.group)))
                .found.clear()
                .origins.find(program, signatures, .origins.places.argumentOf(inst, argumentOf(program, info, lend.param)), ref .found, .endOf(at, place, lend.group == NoValue))
                let sent = SentValue{
                    type: type,
                    name: name,
                    isWrite: lend.isWrite,
                    isShared: lend.isShared,
                    isObject: true,
                    isBehind: .behind.writes(function, callee, lend.param),
                    size: .reachOfArgument(inst, info, lend.param),
                    value: .origins.places.argumentOf(inst, argumentOf(program, info, lend.param))}
                let first = .loans.count
                .addLoans(at, lend.param, place, lend.group == NoValue, ref sent)
                if lend.group != NoValue
                {
                    .markDeep(first, info, lend.group)
                }
            }
        }
    }

    // A lend names a parameter. When it is not the group itself, the group is anywhere in the object, and a wait on one that is there can
    // be a wait on another one.
    mtd markDeep(first: u64, info: *const FunctionInfo, param: u32)
    {
        let program = .function!.program
        let type    = ref program.types.records[program.types.plainOf(program.params[info.firstParam + param].type)]
        if TypeTable.isAddress(type.kind) and isGroupType(program, type.element)
        {
            return
        }

        for i in first until .loans.count
        {
            .loans[i].isDeep = true
        }
    }

    // A task group or a task that is moved takes its tasks away from what the loans were judged with.
    mtd requireStays(at: u32, source: ThreadPlace, size: u64)
    {
        let function = unwrap .function
        if source.root != .Slot
        {
            return
        }

        for ref loan, i in .loans where .live[i] and
                                       loan.group.root == .Slot and
                                       loan.group.index == source.index and
                                       loan.group.offset >= source.offset and
                                       loan.group.offset < source.offset + size
        {
            .report(.StrictErrEscapingView, at, {"loan", String.from(function.program.names.get(loan.name))})
            break
        }
    }

    // Reports a lock or an atomic that the code moves while a task has it: the task uses it by its operations, which a move goes around.
    mtd requireKept(at: u32)
    {
        let function = unwrap .function
        for ref mark in function.marks.syncMoves where mark.at == at
        {
            var place = .origins.places.placeOf(mark.address)
            if place.root != .Slot
            {
                continue
            }

            place.offset += mark.offset
            let origin = ThreadOrigin{place: place, isExact: true}
            for ref loan, i in .loans where .live[i] and meets(loan, ref origin, 0, mark.size)
            {
                .reportOnce(.StrictErrLentStorage, at, loan)
                return
            }
        }
    }

    // Finds what the closure of a new task captured.
    mtd readStart(at: u32, inst: *const IrInst)
    {
        let function = unwrap .function
        let program  = function.program
        let info     = ref program.functions[program.owners[inst.a]]
        let isLoop   = info.receiver == Native.Invalid
        let group    = isLoop ? ThreadPlace{} : .origins.places.placeOf(.origins.places.argumentOf(inst, 0))
        let body     = function.effects.bodyOf(program, function.index, ref .origins.places, inst)
        .readClosure(at, .closureOf(inst, info), body, group, isLoop, {name: nameOfBody(program, info)})
    }

    // Finds what a closure that goes to a task, or to each turn of a loop, captured. `whole` tells what it is when nothing names its body.
    mtd readClosure(at: u32, closure: IrValue, body: u32, group: ThreadPlace, isLoop: bool, whole: SentValue)
    {
        let function = unwrap .function
        let program  = function.program
        let effects  = function.effects
        let end      = .endOf(at, group, isLoop)
        if body == NoValue
        {
            // Nothing tells what the closure holds: it is lent as a whole.
            .found.clear()
            .origins.find(program, function.signatures, closure, ref .found, end)
            var sent = whole
            sent.isWhole = true
            sent.isWrite = true
            sent.size    = Swag.U64.Max
            .addLoans(at, 0, group, isLoop, ref sent)
            return
        }

        let place = .origins.places.placeOf(closure)
        let code  = ref program.functions[body]
        for i in code.captureCount
        {
            let capture = ref program.closureCaptures[code.firstCapture + i]
            let isShown = function.signatures.isView(program, capture.type)
            let held    = isShown ? HeldViews{} : viewsHeld(program, function.signatures, capture.type)
            let isView  = isShown or held.isAny
            if not capture.isAddress and not isView
            {
                continue
            }

            // The captured values follow the address of the code.
            var sent = SentValue{type: capture.type, name: capture.name, size: Swag.U64.Max, item: whole.item}
            sent.isObject = capture.isAddress or program.types.kindOf(capture.type) != .Closure
            describe(program, effects, ref sent, capture)
            sent.isWrite = sent.isWrite and (isShown or capture.isAddress or held.canWrite)

            // The type of what a loop captures says too much: its body tells the truth.
            sent.position = effects.writeOf(body, capture.offset, capture.isAddress ? #sizeof(u64) : program.types.sizeOf(capture.type))

            // The body writes behind a view that is `const` too.
            let isBehind = not capture.isAddress and
                           isConstView(program, capture.type) and
                           sent.position != NoValue
            sent.isWrite = isBehind or sent.isWrite and (not isLoop or sent.position != NoValue)
            sent.isKnown = true
            sent.isShown = not capture.isAddress and TypeTable.isAggregate(program.types.storageKind(capture.type))
            let offset = place.offset + #sizeof(u64) + capture.offset
            let write  = place.root != .Slot ? NoValue : .origins.writeBefore(at, place.index, offset)
            .found.clear()
            if write == NoValue
            {
                .found.add({})
            }
            else
            {
                let from = function.code.code.opIndexPtr(write)
                sent.value = from.b
                sent.write = write
                if from.op == .Store
                {
                    .readSize(at, place.index, offset, capture.type, ref sent)
                    .origins.find(program, function.signatures, from.b, ref .found, end)
                }
                else
                {
                    .origins.findContent(program, function.signatures, from.b, 0, from.imm, ref .found, end)
                }
            }

            let first = .loans.count
            .addLoans(at, i, group, isLoop, ref sent)
            if capture.isAddress and isView and not sent.isShared
            {
                // What the variable shows goes with it, and can be written when the variable is only read.
                .found.clear()
                if sent.value == NoValue
                {
                    .found.add({})
                }
                else
                {
                    .origins.findContent(program, function.signatures, sent.value, 0, program.types.sizeOf(capture.type), ref .found, end)
                }

                sent.isWrite = canWrite(program, capture.type) and
                               (isShown or held.canWrite) and
                               (not isLoop or sent.position != NoValue)
                sent.isShown  = TypeTable.isAggregate(program.types.storageKind(capture.type))
                sent.isShared = false
                sent.size     = Swag.U64.Max
                sent.shown    = program.types.sizeOf(capture.type)
                sent.isRead   = capture.flags & .Mutable == .Zero
                sent.value    = NoValue
                .addLoans(at, i, group, isLoop, ref sent)
            }

            if showsViews(program, function.signatures, capture.type, capture.isAddress)
            {
                let known = .found.count
                .origins.findShown(program, function.signatures, ref .found, end)
                .found.removeAtOrdered(0, known)
                sent.isWrite  = writesBelow(program, capture.type, capture.isAddress ? 1 : 0) and (not isLoop or sent.position != NoValue)
                sent.isShown  = true
                sent.isShared = false
                sent.size     = Swag.U64.Max
                sent.value    = NoValue
                sent.write    = NoValue
                .addLoans(at, i, group, isLoop, ref sent)
            }

            // What the captured value shows comes from the same call.
            for ref loan in .loans.toSlice()[first until .loans.count] where loan.lane != 0
            {
                loan.isRenewed = .isRenewed(at, write, offset, loan.lane - 1)
            }
        }
    }

    // Returns the last instruction whose writes a task can see, when a call at `at` starts it: those before the call, and those before the
    // code waits for the task.
    mtd endOf(at: u32, group: *const ThreadPlace, isJoined: bool)->u32
    {
        let last = .origins.endAt(at)
        if isJoined
        {
            return last
        }

        let function = unwrap .function
        var ends: Array!{u32}
        for ref inst, i in function.code.code where inst.op == .Call and
                                                    function.effects.callOf(function.program.owners[inst.a]) == .Join and
                                                    .origins.places.placeOf(receiverOf(function.program, ref .origins.places, inst)).isSame(group)
        {
            ends.add(cast(u32, i))
        }

        return Math.max(last, .origins.endBefore(at, ends.toSlice()))
    }

    // Returns whether a start of a task never sends twice what a call of `take` gave, when it is captured by the instruction `write`.
    mtd const isRenewed(at, write: u32, offset: u64, take: u32)->bool
    {
        // The task has what `write` stores, which comes from a read of the variable that the call gives. Each step uses the last run of the
        // one before, so the steps do not run again without it.
        let function = unwrap .function
        let code     = function.code
        let result   = .origins.places.placeOf(.origins.places.argumentOf(code.code.opIndexPtr(take), 0))
        let from     = code.code.opIndexPtr(write)
        var read     = from.op == .Store ? .origins.definitionOf(from.b) : write
        var step     = write
        if .origins.reaches(at, at, write)
        {
            return false
        }

        for
        {
            if read != step and (read == NoValue or .origins.reaches(step, step, read))
            {
                return false
            }

            let inst  = code.code.opIndexPtr(read)
            let place = inst.op == .Load ? .origins.places.placeOf(inst.a).at(inst.imm) : result
            if inst.op == .Copy
            {
                step = read
                read = .origins.definitionOf(inst.a)
            }
            else if place.isSame(result)
            {
                break
            }
            else
            {
                // A variable that is written once, from what the call gave.
                step = .origins.onlyWriteOf(function.program, place)
                if step == NoValue or step >= read or .origins.reaches(read, read, step)
                {
                    return false
                }

                read = .origins.definitionOf(code.code[step].b)
            }

            if read != NoValue and read >= step
            {
                return false
            }
        }

        if code.code[read].op != .Load and code.code[read].op != .MemCopy
        {
            return false
        }

        let inst  = code.code.opIndexPtr(read)
        let place = inst.op == .Load
                    ? .origins.places.placeOf(inst.a).at(inst.imm)
                    : .origins.places.placeOf(inst.b).at(offset - .origins.places.placeOf(inst.a).offset)
        return result.isSame(place) and not .origins.reaches(read, read, take)
    }

    // Finds the size of what a captured slice shows, when the code tells it.
    mtd const readSize(at, slot: u32, offset: u64, type: TypeId, sent: *SentValue)
    {
        let function = unwrap .function
        let program  = function.program
        let next     = .origins.writeBefore(at, slot, offset + #sizeof(u64))
        var count    = 0_u64
        if program.types.kindOf(type) == .Slice and
           next != NoValue and
           function.code.code[next].op == .Store and
           .origins.places.isConstant(function.code.code[next].b, ref count) and
           count <= cast(u64, Swag.U32.Max)
        {
            sent.size = count * program.types.sizeOf(program.types.get(type).element)
        }
    }

    // Returns the first closure that a call receives.
    mtd const closureOf(inst: *const IrInst, info: *const FunctionInfo)->IrValue
    {
        let program = .function!.program
        for i in info.paramCount where isClosureParam(program, program.params[info.firstParam + i].type)
        {
            return .origins.places.argumentOf(inst, argumentOf(program, info, i))
        }

        return NoValue
    }

    mtd addLoans(at, item: u32, group: ThreadPlace, isJoined: bool, sent: *const SentValue)
    {
        let function   = unwrap .function
        let program    = function.program
        let signatures = function.signatures
        for ref origin in .found where origin.root != .Value or not isNumberArgument(function, origin.index)
        {
            // A value that lets write one thing can have a `const` view of another one.
            let isWrite = sent.isWrite and not (sent.isShown and isConstArgument(function, origin))
            .loans.add({
                origin: origin,
                size: sent.size,
                at: at,
                item: sent.item != 0 ? sent.item - 1 : item,
                group: group,
                isJoined: isJoined,
                isWrite: isWrite,
                isPlain: isWrite and not (sent.isKnown and sent.position == NoValue),
                isShared: sent.isShared or .isManyParam(origin),
                isMany: sent.isMany,
                isObject: sent.isObject,
                hasOwner: sent.hasOwner,
                name: sent.isWhole ? nameOfOrigin(function, origin, sent.name) : sent.name,
                value: sent.value,
                position: sent.position,
                write: sent.write,
                shown: sent.shown,
                isRead: sent.isRead})
        }

        // Nothing tells what an object of a caller shows: two parts of a parameter can show the same storage.
        for ref origin in .found where not sent.isShared and
                                       (origin.root == .Value or origin.root == .Capture) and
                                       not isNumberArgument(function, origin.index) and
                                       not .isManyParam(origin)
        {
            let param  = origin.root == .Value ? paramAt(program, function.info, origin.index) : NoValue
            let type   = program.types.plainOf(param == NoValue ? sent.type : program.params[function.info.firstParam + param].type)
            let kind   = program.types.kindOf(type)
            let object = kind == .Pointer or kind == .BlockPointer or kind == .Slice ? program.types.get(type).element : 0_u32
            if object == 0 or not signatures.isView(program, object)
            {
                continue
            }

            .loans.add({
                origin: {place: {origin.root, origin.index, 0}},
                size: Swag.U64.Max,
                at: at,
                item: sent.item != 0 ? sent.item - 1 : item,
                group: group,
                isJoined: isJoined,
                isWrite: (sent.isWrite or sent.isBehind) and leadsToWrites(program, signatures, object) and not (sent.isKnown and sent.position == NoValue),
                isObject: sent.isObject,
                name: sent.isWhole ? nameOfOrigin(function, origin, sent.name) : sent.name,
                value: sent.value,
                position: sent.position,
                write: sent.write})
        }
    }

    // Returns whether something is a closure that the function received, and that its signature lets several tasks run.
    mtd const isManyParam(origin: *const ThreadOrigin)->bool
    {
        let function = unwrap .function
        let param    = origin.root == .Value ? paramAt(function.program, function.info, origin.index) : NoValue
        return param != NoValue and function.effects.saysMany(function.index, param)
    }

    // Returns whether what a task received is a constant of the program, which nothing can write.
    mtd const isConstant(loan: *const Loan)->bool => loan.root == .Global and .function!.effects.globalAt(loan.offset) == null

    // Checks that a task can have something, whatever the code does after. One that it cannot is reported once, and not followed.
    mtd requireLoan(loan: *Loan)
    {
        let function = unwrap .function
        let program  = function.program
        let name     = program.names.get(loan.name)
        if loan.isMany and not .isManyParam(loan)
        {
            // What the closure writes is not known.
            loan.isRefused = true
            let param = loan.root == .Value ? paramAt(program, function.info, loan.index) : NoValue
            if param != NoValue and isClosureParam(program, program.params[function.info.firstParam + param].type)
            {
                .report(.StrictErrMissingClause, loan.at, {"closure", String.from(program.names.get(program.params[function.info.firstParam + param].name))})
                return
            }

            .report(.StrictErrUntrustedOperation, loan.at, {"func", nameOfCallee(program, program.owners[function.code.code[loan.at].a])})
            return
        }

        if loan.isThread or loan.isHandle or loan.root == .Unknown or loan.hasOwner or .isGuarded(loan)
        {
            loan.isRefused = true
            .report(.StrictErrNotSendable, loan.at, {"sym", String.from(name)})
            return
        }

        switch loan.root
        {
        case .Global:

            // What is not a variable is a constant. A turn that writes behind what a `Once` made is refused where it writes.
            let known = function.effects.globalAt(loan.offset)
            if known != null and
               not loan.isShared and
               (not loan.isMade or loan.isWrite and not loan.isJoined)
            {
                loan.isRefused = true
                .report(.StrictErrNotSendable, loan.at, {"sym", String.from(name)})
            }

        case .Slot where not loan.isJoined:

            // The variables have their places in the order of their declarations, and end in the other order.
            // What is in the variable of the group ends with it, before or after the group waits: fields and elements drop in different orders.
            if loan.group.root != .Slot or loan.group.index <= loan.index
            {
                loan.isRefused = true
                .report(.StrictErrEscapingView, loan.at, {"tok", String.from(name)})
            }

        case .Value:
            let param = paramAt(program, function.info, loan.index)
            if param == NoValue
            {
                // Nobody else has the result before the function returns, and the task has ended then.
                let isResult = loan.index == 0 and returnsInMemory(program, function.info.returnType)
                if not isResult or not loan.isJoined and loan.group.root != .Slot
                {
                    loan.isRefused = true
                    .report(.StrictErrNotSendable, loan.at, {"sym", String.from(name)})
                }
            }
            else if loan.isObject and
                    not loan.isJoined and
                    loan.group.root != .Slot and
                    isClosureParam(program, program.params[function.info.firstParam + param].type)
            {
                // The caller can end its closure as soon as the call returns: the task needs a copy.
                loan.isRefused = true
                .report(.StrictErrNotSendable, loan.at, {"sym", String.from(name)})
            }
            else if (function.effects.mustLend(program, function.index) or .isStated(param)) and
                    (loan.isWrite or not loan.isJoined) and
                    not .isSaid(param, loan)
            {
                loan.isRefused = true
                .report(.StrictErrMissingClause, loan.at, {"what", String.from(program.names.get(program.params[function.info.firstParam + param].name))})
            }

        case .Capture where function.info.isClosure and not loan.isJoined and loan.group.root != .Slot:

            // Who calls the closure does not see that a task has it.
            loan.isRefused = true
            .report(.StrictErrNotSendable, loan.at, {"name", String.from(name)})

        default:
            break
        }
    }

    // Returns whether the signature says something of the tasks that a parameter goes to.
    mtd const isStated(param: u32)->bool
    {
        let function = unwrap .function
        for ref item in function.effects.statedLendsOf(function.index) where item.param == param
        {
            return true
        }

        return false
    }

    // Returns whether the signature says that a parameter is lent to the group of a loan.
    mtd const isSaid(param: u32, loan: *const Loan)->bool
    {
        let function = unwrap .function
        let program  = function.program
        for ref item in function.effects.statedLendsOf(function.index) where item.param == param
        {
            // Without a group, the signature says that the task ends before the call returns.
            if loan.isJoined or loan.group.root == .Slot
            {
                return true
            }

            if item.group != NoValue and
               loan.group.root == .Value and
               paramAt(program, function.info, loan.group.index) == item.group
            {
                return true
            }
        }

        return false
    }

    // Returns whether a lock guards what a loan leads to: the task does not have the lock.
    mtd const isGuarded(loan: *const Loan)->bool
    {
        let function = unwrap .function
        let program  = function.program
        for ref mark in function.marks.fields where not loan.isShared and
                                                    loan.root != .Slot and
                                                    (function.effects.levels.guardOf(program, mark.uses) != 0 or function.effects.executors.boundOf(program, mark.uses) != 0)
        {
            let place = .origins.places.placeOf(mark.address).at(mark.offset)
            if place.root == loan.root and
               place.index == loan.index and
               (not loan.isExact or loan.size == Swag.U64.Max or place.offset < loan.offset + loan.size and loan.offset < place.offset + program.types.sizeOf(mark.type))
            {
                return true
            }
        }

        return false
    }

    // ------------------------------------------------------------------------------------------------
    // Walk

    mtd walk()
    {
        let function = unwrap .function
        let code     = function.code
        let count    = .loans.count
        .reported.clear()
        .order.clear()
        for i in cast(u32, code.blocks.count) where code.blocks[i].count != 0
        {
            .order.add(i)
        }

        .order.sort(func|code|(a, b) => code.blocks[a].first <=> code.blocks[b].first)
        .entered.clear()
        .entered.resize(code.blocks.count * count)
        .live.resize(count)
        for ref loan in .loans
        {
            .requireLoan(loan)
        }

        // What a loop leaves to its next turn comes with one more walk, for each loop around another one.
        .isLast    = false
        .isChanged = true
        while .isChanged or not .isLast
        {
            .isLast    = not .isChanged
            .isChanged = false
            for block in .order
            {
                let range = code.blocks[block]
                .isStarted = false
                for i in count
                {
                    .live[i]   = .entered[block * count + i]
                    .isStarted = .isStarted or .live[i]
                }

                for at in range.first until range.first + range.count
                {
                    .visit(at, code.code.opIndexPtr(at))
                }
            }
        }
    }

    mtd leave(block: u32)
    {
        for i in .loans.count where .live[i] and not .entered[block * .loans.count + i]
        {
            .isChanged = true
            .entered[block * .loans.count + i] = true
        }
    }

    mtd visit(at: u32, inst: *const IrInst)
    {
        if .isStarted
        {
            .requireKept(at)
        }

        switch inst.op
        {
        case .Jump:
            .leave(inst.a)

        case .Branch:
            .leave(inst.a)
            .leave(inst.b)

        case .Call:
            .visitCall(at, inst)

        case .Load where .isStarted:
            .access(at, inst.a, inst.imm, widthOf(inst.type), false)

        case .AtomicLoad where .isStarted:
            .access(at, inst.a, 0, widthOf(inst.type), false)

        case .Store where .isStarted:
            .access(at, inst.a, inst.imm, widthOf(inst.type), true)

        case .AtomicStore, .AtomicAdd, .AtomicAnd, .AtomicOr,
             .AtomicXor, .AtomicExchange, .AtomicCompare:
            .access(at, inst.a, 0, widthOf(inst.type), true)

        case .MemCopy where .isStarted:
            .requireStays(at, .origins.places.placeOf(inst.b), inst.imm)
            .access(at, inst.a, 0, inst.imm, true)
            .access(at, inst.b, 0, inst.imm, false)

        case .MemZero where .isStarted:
            .access(at, inst.a, 0, inst.imm, true)

        case .MemEqual where .isStarted:
            .access(at, inst.a, 0, Swag.U64.Max, false)
            .access(at, inst.b, 0, Swag.U64.Max, false)

        case .Vector where .isStarted:
            .access(at, inst.a, 0, Swag.U64.Max, true)
            .access(at, inst.b, 0, Swag.U64.Max, false)

        case .CallHost, .CallIndirect where .isStarted:
            for i in cast(u32, inst.imm)
            {
                let value = .function!.code.arguments[inst.b + i]
                .access(at, value, 0, Swag.U64.Max, true)
                .accessShown(at, value, .canWriteCaptures(value))
            }

        default:
            break
        }
    }

    // Returns the bytes that a task or a call can reach from an argument: anywhere, when the elements show something in turn.
    mtd const reachOfArgument(inst: *const IrInst, info: *const FunctionInfo, param: u32)->u64
    {
        let function = unwrap .function
        let program  = function.program
        let isDeep   = showsViews(program, function.signatures, program.params[info.firstParam + param].type, false)
        return isDeep ? Swag.U64.Max : .sizeOfArgument(inst, info, param)
    }

    // Returns the bytes that an argument shows, when the code tells it, or the largest number.
    mtd const sizeOfArgument(inst: *const IrInst, info: *const FunctionInfo, param: u32)->u64
    {
        let function = unwrap .function
        let program  = function.program
        let type     = program.params[info.firstParam + param].type
        let kind     = program.types.kindOf(type)
        var count    = 1_u64
        if kind != .Pointer and kind != .Slice
        {
            return Swag.U64.Max
        }

        let number = argumentOf(program, info, param) + 1
        if kind == .Slice and not .origins.places.isConstant(.origins.places.argumentOf(inst, number), ref count) or count > Swag.U32.Max
        {
            return Swag.U64.Max
        }

        return count * program.types.sizeOf(program.types.get(type).element)
    }

    // Returns whether a loan and something else are the two sides of one cut, which does not run again.
    mtd const areCut(loan: *const Loan, origin: *const ThreadOrigin)->bool
    {
        let cut = loan.cut == 0 or origin.cut == 0 ? NoValue : .origins.cutBetween(loan.origin, origin)
        return cut != NoValue and not .origins.reaches(cut, cut, NoValue)
    }

    // Returns whether two values that a call receives are the two sides of one cut. When it runs again, both have to come from its last run.
    mtd const areCutFor(at: u32, left, right: *const Loan)->bool
    {
        let cut = left.cut == 0 or right.cut == 0 ? NoValue : .origins.cutBetween(left.origin, right.origin)
        return cut != NoValue and
               (not .origins.reaches(cut, cut, NoValue) or .isLastOf(at, left, cut) and .isLastOf(at, right, cut))
    }

    // Returns whether what a call receives comes from the last run of `cut`.
    mtd const isLastOf(at: u32, loan: *const Loan, cut: u32)->bool
    {
        let function = unwrap .function
        let program  = function.program
        if loan.write == NoValue
        {
            return loan.value != NoValue and .origins.isFresh(program, function.signatures, at, loan.value, cut)
        }

        let inst = function.code.code.opIndexPtr(loan.write)
        if .origins.reaches(cut, at, loan.write)
        {
            return false
        }

        // The closure has the address of a variable, or a copy of a value.
        if loan.shown != 0
        {
            let place = .origins.places.placeOf(inst.b)
            return inst.op == .Store and
                   .origins.isPlaceFresh(program, function.signatures, loan.write, place, loan.shown, cut, 0, loan.isRead ? loan.write : NoValue)
        }

        return inst.op == .Store
               ? .origins.isFresh(program, function.signatures, loan.write, inst.b, cut)
               : inst.op == .MemCopy and .origins.isPlaceFresh(program, function.signatures, loan.write, .origins.places.placeOf(inst.b), inst.imm, cut)
    }

    // Checks that the code does not touch what a task has.
    mtd access(at: u32, address: IrValue, offset, size: u64, isWrite: bool)
    {
        if not .isStarted
        {
            return
        }

        let function = unwrap .function
        .others.clear()
        .origins.find(function.program, function.signatures, address, ref .others, .origins.endAt(at))
        .requireFree(at, 0, offset, size, isWrite)
        .requireNew(at, address, offset)
    }

    // Checks that an address in guarded storage of a variable was not taken before a task had the variable: the lock was not
    // needed there.
    mtd requireNew(at: u32, address: IrValue, offset: u64)
    {
        for ref loan, i in .loans where .live[i] and loan.isShared and loan.root == .Slot
        {
            for ref origin in .others where origin.root == .Slot and origin.index == loan.index
            {
                let taken = .guardedAt(at, address, origin, offset)
                if taken != NoValue and taken < loan.at and loan.at < at
                {
                    .reportOnce(.StrictErrLentStorage, at, loan)
                    return
                }
            }
        }
    }

    // Returns the instruction that takes an address in guarded storage of a variable, or `NoValue`.
    mtd const guardedAt(at: u32, address: IrValue, origin: *const ThreadOrigin, offset: u64)->u32
    {
        let function = unwrap .function
        let program  = function.program
        let place    = .origins.places.placeOf(address)
        var result   = NoValue
        for ref mark in function.marks.fields where mark.at <= at and function.effects.levels.guardOf(program, mark.uses) != 0
        {
            let field = .origins.places.placeOf(mark.address).at(mark.offset)
            let from  = origin.offset + #wrap (origin.isExact ? offset : 0)
            if field.root == .Slot and
               field.index == origin.index and
               from >= field.offset and
               from - field.offset < Math.max(program.types.sizeOf(mark.type), 1)
            {
                result = mark.at
            }
        }

        // What a call or a load gave stays what it was, whatever names the field again.
        let given = place.root == .Value and result != NoValue ? .origins.definitionOf(place.index) : NoValue
        return given != NoValue ? given : result
    }

    // Checks that the code does not use an atomic that a task writes without its operations.
    mtd accessAtomic(at: u32, address: IrValue, size: u64)
    {
        let function = unwrap .function
        .others.clear()
        .origins.find(function.program, function.signatures, address, ref .others, .origins.endAt(at))
        for ref loan, i in .loans where .live[i] and not loan.isShared and loan.isPlain
        {
            for ref origin in .others where meets(loan, origin, 0, size)
            {
                .reportOnce(.StrictErrLentStorage, at, loan)
                return
            }
        }
    }

    // Checks that what an argument shows is not something that a task has.
    mtd accessShown(at: u32, address: IrValue, isWrite: bool)
    {
        let function = unwrap .function
        .others.clear()
        .origins.find(function.program, function.signatures, address, ref .others, .origins.endAt(at))
        let known = .others.count
        .origins.findShown(function.program, function.signatures, ref .others, .origins.endAt(at))
        .requireFree(at, known, 0, Swag.U64.Max, isWrite)
    }

    // Checks that no task has the splitter that gives lanes, but for its lanes.
    mtd accessLanes(at: u32, address: IrValue)
    {
        let function = unwrap .function
        let place    = .origins.places.placeOf(address)
        .others.clear()
        .origins.find(function.program, function.signatures, address, ref .others, .origins.endAt(at))
        .origins.findShown(function.program, function.signatures, ref .others, .origins.endAt(at))
        for ref origin in .others where place.root == .Slot
        {
            origin.lanes = place.index
            origin.lane  = NoValue
        }

        .requireFree(at, 0, 0, Swag.U64.Max, true)
    }

    // Checks that no task has the storages in `others`, from one of them.
    mtd requireFree(at: u32, first, offset, size: u64, isWrite: bool)
    {
        for ref loan, i in .loans where .live[i] and not loan.isShared and (isWrite or loan.isWrite)
        {
            for ref origin in .others.toSlice()[first until .others.count] where meets(loan, origin, offset, size) and not .areCut(loan, origin)
            {
                // Two values of the same type take their first bytes from one constant.
                if .isConstant(loan)
                {
                    break
                }

                .reportOnce(.StrictErrLentStorage, at, loan)
                return
            }
        }
    }

    // Returns whether a closure of the function, which is called with an address of what it captured, can write what this shows.
    mtd const canWriteCaptures(value: IrValue)->bool
    {
        let function = unwrap .function
        let program  = function.program
        var place    = .origins.places.placeOf(value)
        if place.root != .Slot or place.offset < #sizeof(u64)
        {
            return true
        }

        place.offset -= #sizeof(u64)
        let target = .origins.places.functionIn(place)
        if target == NoValue
        {
            return true
        }

        let info = ref program.functions[program.owners[target]]
        for i in info.firstCapture until info.firstCapture + info.captureCount
        {
            let capture = ref program.closureCaptures[i]
            if capture.isAddress and capture.flags & .Mutable != .Zero or writesBelow(program, capture.type, 0)
            {
                return true
            }
        }

        return not info.isClosure
    }

    mtd reportOnce(id: DiagnosticId, at: u32, loan: *const Loan)
    {
        let function = unwrap .function
        let key      = cast(u64, positionShown(function, at, function.code.code[at].position)) << 32 | cast(u32, id)
        if .isLast and not Slice.contains(.reported.toSlice(), key)
        {
            .reported.add(key)
            .report(id, at, {"sym", String.from(function.program.names.get(loan.name))})
        }
    }

    mtd visitCall(at: u32, inst: *const IrInst)
    {
        let function = unwrap .function
        let program  = function.program
        let effects  = function.effects
        let callee   = program.owners[inst.a]
        let info     = ref program.functions[callee]
        let call     = effects.callOf(callee)
        if call == .Join
        {
            let group = .origins.places.placeOf(receiverOf(program, ref .origins.places, inst))
            for ref loan, i in .loans where loan.group.isSame(group) and not loan.isDeep
            {
                .live[i] = false
            }

            return
        }

        if call == .Test
        {
            return
        }

        if .isStarted
        {
            // What a parameter takes with '#move' leaves its variable.
            for i in info.paramCount where program.params[info.firstParam + i].isMove
            {
                let value = .origins.places.argumentOf(inst, argumentOf(program, info, i))
                .requireStays(at, .origins.places.placeOf(value), program.types.sizeOf(program.params[info.firstParam + i].type))
            }
        }

        if .isStarted and call != .Start
        {
            .visitArguments(at, inst, info)
        }

        // Two tasks do not get the same storage, unless both only read it.
        for ref loan in .loans where loan.at == at
        {
            for ref other, j in .loans where not (loan.isShared and other.isShared) and (loan.isWrite or other.isWrite) and .live[j]
            {
                // The task that started here before has another lane.
                let isBefore = loan.isRenewed and
                               other.at == at and
                               other.item == loan.item and
                               other.lane == loan.lane
                if not isBefore and
                   not .isConstant(other) and
                   not .isConstant(loan) and
                   meets(other, loan, 0, loan.isExact ? loan.size : Swag.U64.Max) and
                   not .areCut(other, loan.origin)
                {
                    .reportOnce(.StrictErrSharedWrite, at, loan)
                    break
                }
            }

            if call != .Start
            {
                .requireApart(at, inst, info, loan)
                continue
            }

            // The turns of a loop share all that it captures.
            for ref other in .loans where loan.isJoined and loan.isWrite and other.at == at and other.item != loan.item
            {
                if not (loan.isShared and other.isShared) and
                   not .isConstant(other) and
                   meets(other, loan, 0, loan.size) and
                   .isLast and
                   not .areCutFor(at, loan, other)
                {
                    addFinding(unwrap .findings, function, .StrictErrSharedWrite, loan.position, {"sym", String.from(program.names.get(loan.name))})
                    break
                }
            }
        }

        for ref loan, i in .loans where loan.at == at and not loan.isJoined and not loan.isRefused
        {
            .live[i]   = true
            .isStarted = true
        }
    }

    // Checks what a call does with its arguments, but for those that it leaves to a task.
    mtd visitArguments(at: u32, inst: *const IrInst, info: *const FunctionInfo)
    {
        let function = unwrap .function
        let program  = function.program
        let lends    = function.effects.lendsOf(program.owners[inst.a])
        let first    = returnsInMemory(program, info.returnType) ? 1_u32 : 0
        if first != 0
        {
            .access(at, .origins.places.argumentOf(inst, 0), 0, program.types.sizeOf(info.returnType), true)
        }

        for i in info.paramCount
        {
            var isLent = false
            for ref lend in lends where lend.param == i
            {
                isLent = true
            }

            // The lanes that tasks have are apart from what the next call gives.
            if i == 0 and isLaneMethod(program, info)
            {
                .accessLanes(at, .origins.places.argumentOf(inst, first))
                continue
            }

            let type = program.params[info.firstParam + i].type
            if isLent or not TypeTable.isAggregate(program.types.storageKind(type)) and not function.signatures.isView(program, type)
            {
                continue
            }

            let value    = .origins.places.argumentOf(inst, argumentOf(program, info, i))
            let isAtomic = TypeTable.isAddress(program.types.kindOf(type)) and function.effects.isShareable(program, program.types.get(type).element)
            if isAtomic
            {
                // It only meets a task that writes the storage around it as a whole.
                .accessAtomic(at, value, program.types.sizeOf(program.types.get(type).element))
                continue
            }

            .access(at, value, 0, .sizeOfArgument(inst, info, i), canWrite(program, type) or .behind.writes(function, program.owners[inst.a], i))
            if showsViews(program, function.signatures, type, false)
            {
                .accessShown(at, value, writesBelow(program, type, 1))
            }
        }
    }

    // Checks that nothing else of a call reaches what it leaves to a task.
    mtd requireApart(at: u32, inst: *const IrInst, info: *const FunctionInfo, loan: *const Loan)
    {
        let function = unwrap .function
        let program  = function.program
        for i in info.paramCount where i != loan.item and not loan.isShared
        {
            let type = program.params[info.firstParam + i].type
            if not function.signatures.isView(program, type) or not loan.isWrite and not canWrite(program, type) and not .behind.writes(function, program.owners[inst.a], i)
            {
                continue
            }

            let value = .origins.places.argumentOf(inst, argumentOf(program, info, i))
            let size  = .reachOfArgument(inst, info, i)
            .others.clear()
            .origins.find(program, function.signatures, value, ref .others, .origins.endAt(at))
            for ref origin in .others where meets(loan, origin, 0, size)
            {
                let other = Loan{origin: origin, value: value, write: NoValue}
                if .areCutFor(at, loan, ref other)
                {
                    continue
                }

                .reportOnce(.StrictErrSharedArgument, at, loan)
                return
            }
        }
    }
}

// Returns whether a type is the one of the runtime whose value waits for the tasks that it started.
private func isGroupType(program: *const Program, type: TypeId)->bool
{
    let plain = program.types.plainOf(type)
    if program.types.kindOf(plain) != .Struct
    {
        return false
    }

    let layout = program.types.structOf(plain)
    if layout.symbol == 0 or moduleOf(program, program.symbols[layout.symbol].unit) != RuntimeModule
    {
        return false
    }

    let name = program.names.get(program.symbols[layout.symbol].name)
    return name == "TaskGroup" or name == "Task" or name == "Work"
}

// Returns the name of the parameter that receives the body of a task.
private func nameOfBody(program: *const Program, info: *const FunctionInfo)->NameId
{
    for i in info.paramCount where isClosureParam(program, program.params[info.firstParam + i].type)
    {
        return program.params[info.firstParam + i].name
    }

    return 0
}

// Returns the name of the parameter of a function that something comes from, or `other`.
private func nameOfOrigin(function: *const StrictFunction, origin: *const ThreadOrigin, other: NameId)->NameId
{
    let param = origin.root == .Value ? paramAt(function.program, function.info, origin.index) : NoValue
    return param == NoValue ? other : function.program.params[function.info.firstParam + param].name
}

// Returns whether an access reaches what a loan has.
private func meets(loan: *const Loan, origin: *const ThreadOrigin, offset, size: u64)->bool
{
    if loan.root == .Unknown or loan.root != origin.root or loan.index != origin.index
    {
        return false
    }

    // Each `take` of a splitter gives another lane.
    if loan.lane != 0 and
       origin.lane != 0 and
       loan.lanes == origin.lanes and
       loan.lane != origin.lane
    {
        return false
    }

    if not loan.isExact or not origin.isExact or loan.size == Swag.U64.Max
    {
        return true
    }

    let first = origin.offset + offset
    return first < loan.offset + loan.size and (size == Swag.U64.Max or loan.offset < first + size)
}

// Reads what a task can do with a captured value.
private func describe(program: *const Program, effects: *const ThreadEffects, sent: *SentValue, capture: *const ClosureCapture)
{
    if capture.isAddress
    {
        sent.isWrite  = capture.flags & .Mutable != .Zero
        sent.isShared = capture.reduction != .Invalid or effects.isShareable(program, capture.type)
        sent.size     = program.types.sizeOf(capture.type)
        return
    }

    sent.isWrite = canWrite(program, capture.type)
    if program.types.kindOf(capture.type) == .Slice
    {
        // What its elements have is used by their operations, and nothing assigns over it.
        let element = program.types.get(capture.type).element
        sent.isShared = effects.isShareable(program, element)
        sent.hasOwner = effects.hasOwner(program, element)
    }
    else if TypeTable.isAddress(program.types.kindOf(capture.type))
    {
        let element = program.types.get(capture.type).element
        sent.isShared = effects.isShareable(program, element)
        sent.hasOwner = effects.hasOwner(program, element)
        sent.size     = program.types.kindOf(capture.type) == .Pointer ? program.types.sizeOf(element) : Swag.U64.Max
    }
}

// Returns whether a call can put a view behind one of its arguments: it finds there a type that shows something, or owns something that does.
func canPutView(program: *const Program, signatures: *const StrictSignatures, info: *const FunctionInfo, index: u32)->bool
{
    let param  = paramAt(program, info, index)
    let record = param == NoValue ? null : program.types.get(program.types.plainOf(program.params[info.firstParam + param].type))
    if record == null or record.kind != .Pointer and record.kind != .BlockPointer and record.kind != .Slice
    {
        return true
    }

    return signatures.isView(program, record.element) or viewsHeld(program, signatures, record.element).isAny
}

// Tells what the things that a value owns show, as the elements of a list.
private struct HeldViews
{
    isAny:    bool     // Something that the value does not own
    canWrite: bool     // It can be written from there
}

// Returns what the things that a value of a type owns show.
private func viewsHeld(program: *const Program, signatures: *const StrictSignatures, type: TypeId)->HeldViews
{
    var result:  HeldViews
    var seen:    HashSet!{u32}
    var waiting: Array!{TypeId}
    waiting.add(type)
    while not waiting.isEmpty()
    {
        let item   = program.types.plainOf(waiting.popBack())
        let record = ref program.types.records[item]
        if record.kind == .Array
        {
            waiting.add(record.element)
            continue
        }

        if record.kind != .Struct and record.kind != .Record or seen.contains(program.types.structIndex(item))
        {
            continue
        }

        discard seen.add(program.types.structIndex(item))

        // What the fields borrow is known: an address without a mark is the one of something that the struct owns.
        let layout = ref program.types.structs[program.types.structIndex(item)]
        for i in layout.firstField until layout.firstField + layout.fieldCount
        {
            let field = ref program.types.records[program.types.plainOf(program.types.fields[i].type)]
            let use   = signatures.structs.useOf(i)
            if field.kind == .Struct or field.kind == .Record or field.kind == .Array
            {
                waiting.add(program.types.fields[i].type)
            }
            else if (field.kind == .Pointer or field.kind == .BlockPointer) and (use == .None or use == .Owned)
            {
                let isView = signatures.isView(program, field.element)
                result.isAny    = result.isAny or isView
                result.canWrite = result.canWrite or isView and writesBelow(program, field.element, 0)
                waiting.add(field.element)
            }
        }
    }

    return result
}

// Returns whether what a value shows can show something else in turn. A closure and an interface can hold anything.
private func showsViews(program: *const Program, signatures: *const StrictSignatures, type: TypeId, isAddress: bool)->bool
{
    let record = program.types.get(program.types.plainOf(type))
    if isAddress or
       record.kind == .Closure or
       record.kind == .Any or
       record.kind == .Interface or
       TypeTable.isAggregate(program.types.storageKind(type))
    {
        return signatures.isView(program, type)
    }

    let isShown = TypeTable.isAddress(record.kind) or record.kind == .Slice
    return isShown and signatures.isView(program, record.element)
}

// Returns whether something can be written through a value, after `skip` pointers.
func writesBelow(program: *const Program, type: TypeId, skip: u32, depth = 0_u32)->bool
{
    const MaxDepth = 8
    if depth > MaxDepth
    {
        return true
    }

    let record = program.types.get(program.types.plainOf(type))
    switch record.kind
    {
    case .Pointer, .BlockPointer, .Slice:
        return skip == 0 and not (record.flags & .Const) or writesBelow(program, record.element, skip == 0 ? 0 : skip - 1, depth + 1)

    case .Any, .Interface, .Closure:
        return true

    case .Array:
        return writesBelow(program, record.element, skip, depth + 1)

    case .Struct, .Record:
        let layout = ref program.types.structs[program.types.structIndex(program.types.plainOf(type))]
        for i in layout.fieldCount
        {
            if writesBelow(program, program.types.fields[layout.firstField + i].type, 0, depth + 1)
            {
                return true
            }
        }

        return false

    default:
        return false
    }
}

// Returns whether what a value shows can be written through it.
func canWrite(program: *const Program, type: TypeId, depth = 0_u32)->bool
{
    const MaxDepth = 8
    let record = program.types.get(program.types.plainOf(type))
    switch record.kind
    {
    case .Pointer, .BlockPointer, .Slice:
        return not (record.flags & .Const)

    case .String, .CString:
        return false

    case .Any, .Interface, .Closure:
        return true

    case .Array:
        return canWrite(program, record.element, depth)

    case .Struct, .Record:
        let layout = ref program.types.structs[program.types.structIndex(program.types.plainOf(type))]
        for i in layout.fieldCount
        {
            if depth >= MaxDepth or canWrite(program, program.types.fields[layout.firstField + i].type, depth + 1)
            {
                return true
            }
        }

        return false

    default:
        return false
    }
}

// Returns whether something is what the value of a parameter shows, which nothing lets write.
private func isConstArgument(function: *const StrictFunction, origin: *const ThreadOrigin)->bool
{
    let program = function.program
    let param   = origin.root == .Value and origin.isExact ? paramAt(program, function.info, origin.index) : NoValue
    if param == NoValue
    {
        return false
    }

    let type = program.params[function.info.firstParam + param].type
    return isConstView(program, type) and not leadsToWrites(program, function.signatures, type)
}

// Returns the parameter that an argument of the code belongs to, or `NoValue`.
func paramAt(program: *const Program, info: *const FunctionInfo, index: u32)->u32
{
    var first = returnsInMemory(program, info.returnType) ? 1_u32 : 0
    for i in info.paramCount
    {
        let next = first + (TypeTable.isPair(program.types.storageKind(program.params[info.firstParam + i].type)) ? 2_u32 : 1)
        if index >= first and index < next
        {
            return i
        }

        first = next
    }

    return NoValue
}

// Returns whether an argument of the code of a function is a number, which leads nowhere: a value, or the size of a slice.
private func isNumberArgument(function: *const StrictFunction, index: u32)->bool
{
    let param = paramAt(function.program, function.info, index)
    if param == NoValue
    {
        return false
    }

    let types = ref function.program.types
    let kind  = types.kindOf(function.program.params[function.info.firstParam + param].type)
    return kind == .Bool or
           kind == .Enum or
           TypeTable.isNumeric(kind) or
           (kind == .Slice or kind == .String) and
           index != argumentOf(function.program, function.info, param)
}

// Returns whether the code of a function leaves something to a task.
private func lendsSomething(function: *const StrictFunction)->bool
{
    let code = ref function.code.code
    for at in function.effects.sitesOf(function.index) where code[at].op == .Call
    {
        let callee = function.program.owners[code[at].a]
        if function.effects.callOf(callee) == .Start or function.effects.lendsOf(callee).count != 0
        {
            return true
        }
    }

    return false
}
