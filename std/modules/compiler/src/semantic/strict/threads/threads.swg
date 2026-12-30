#global internal
#global namespace Semantic

using Core, Swag

// Checks what tasks reach, the levels of the locks and the waits.
//
// The locks that are held follow the scopes of the code, so that one walk over a function knows them at each instruction. The
// signatures tell the rest.
struct ThreadChecker
{
    private
    {
        function:    maybe *const StrictFunction
        findings:    maybe *Array!{StrictFinding}
        places:      ThreadPlaces
        origins:     ThreadOrigins     // Read when a field is shared
        ways:        WayChecker
        found:       Array!{ThreadOrigin}
        tasks:       TaskChecker
        stale:       StaleChecker
        promises:    PromiseChecker
        uses:        Array!{GuardedUse}     // Guarded storage that the code reaches
        waits:       Array!{GuardedWait}
        atomics:     Array!{LockedAtomic}
        held:        Array!{HeldLock}          // Those of the current instruction, in the order they were taken
        kept:        Array!{HeldLock}          // Those at the start of the blocks that something jumps to
        states:      Array!{HeldState}         // Where they are in `kept`, by block
        order:       Array!{u32}               // Blocks in the order of their code
        shared:      Array!{SharedField}       // Fields that the code reaches with a lock that others can hold too
        tried:       Array!{TriedLock}         // Locks that the code has or not, as a value tells
        field:       u64                       // Next one of the marks
        at:          u32                       // The current instruction
        given:       Array!{HeldLock}          // Those that the caller of a closure holds when it gives it
        stop:        u32                       // Where a walk stops, to know the locks there, or `NoValue`
        dropped:     Array!{StrictFinding}     // The mistakes of such a walk, which are told elsewhere
        executor:    SymbolId                  // The executor that the function runs on, or zero
        waited:      bool                      // The function is the condition of a wait
        isStated:    bool                      // The signature tells what the function takes
        isAllocator: bool                      // It is a method of an allocator, which can run under any lock
        isBelieved:  bool                      // Somebody read the function instead of the compiler, and its clauses are believed
        stated:      ThreadEffect              // This, or what its interface tells
    }
}

// Holds a lock that the function has.
private struct HeldLock
{
    place:    ThreadPlace
    level:    u32
    isShared: bool     // Others can read at the same time
    at:       u32      // Instruction that takes it, or `NoValue` for one that the caller has
}

// Holds a lock that `tryLock` took when `result` is true.
private struct TriedLock
{
    using lock: HeldLock
    result:     IrValue
}

private struct HeldState
{
    first, count: u32
    isKnown:      bool
    isEntered:    bool     // The walk passed there
}

// Holds a field that can only be read.
private struct SharedField
{
    place: ThreadPlace
    size:  u64
    lock:  u32     // Instruction that takes its lock
    name:  NameId
}

impl ThreadChecker
{
    // Adds to `findings` the mistakes of a function.
    mtd check(function: *const StrictFunction, findings: *Array!{StrictFinding})
    {
        // The compiler writes the others, and what they do counts where the source asks for it.
        let kind = function.info.kind
        if kind == .View or
           kind == .Preset or
           kind == .Equal or
           kind == .Fields or
           kind == .Hook or
           kind == .Entry or
           kind == .End or
           kind == .Judged
        {
            return
        }

        .given.clear()
        .readGiven(function, function.index)
        .stop     = NoValue
        .function = function
        .findings = findings
        .start()
        .reportEscape()
        .checkErrors()
        .checkMuted()
        if .waited or
           not .given.isEmpty() or
           .promises.owesSomething() or
           .needsWalk()
        {
            .places.readClosure(function.program, function.code, function.info, function.effects.testCalls())
            .walk()
        }

        .ways.check(function, findings)
        .stale.check(function, ref .uses, ref .waits, ref .atomics, findings)

        // The function belongs to who calls.
        .function = null
        .findings = null
        .places.forget()
    }
}

private impl ThreadChecker
{
    // Reads what is known of the function before its code.
    mtd start()
    {
        let function = unwrap .function
        .tasks.check(function, unwrap .findings)
        .promises.check(function, .findings)
        .uses.clear()
        .waits.clear()
        .atomics.clear()
        .readSignature()
        .executor = function.effects.executorOf(function.index)
        .waited   = function.effects.waitedLock(function.index) != null
    }

    // Reads the locks that are held where a closure is given, when it only runs during this call: in `given`, as the closure
    // names them.
    mtd readGiven(function: *const StrictFunction, body: u32)
    {
        let program = function.program
        let effects = function.effects
        let use     = effects.closureUseOf(body)
        if use == null or use.at == NoValue
        {
            return
        }

        // The locks of the caller of the caller count too.
        .readGiven(function, use.function)
        let info   = program.functions.opIndexPtr(use.function)
        let caller = StrictFunction{
            program: program,
            signatures: function.signatures,
            index: use.function,
            info: info,
            code: ref program.module.functions[info.target],
            marks: program.marksOf(info.target),
            effects: effects}
        .walkUntil(ref caller, use)
    }

    // Walks through a function up to the call that receives a closure, and reads in `given` the locks that are held there.
    mtd walkUntil(function: *const StrictFunction, use: *const ClosureUse)
    {
        let program = function.program
        .dropped.clear()
        .function = function
        .findings = ref .dropped
        .start()
        .places.readClosure(program, function.code, function.info, function.effects.testCalls())
        .stop = use.at
        .walk()

        let call    = function.code.code.opIndexPtr(use.at)
        let callee  = ref program.functions[program.owners[call.a]]
        let closure = .places.placeOf(.places.argumentOf(call, argumentOf(program, callee, use.param)))
        .given.clear()
        for ref lock in .held
        {
            let place = placeInClosure(program, ref program.functions[use.body], ref .places, closure, lock.place)
            .given.add({place, lock.level, lock.isShared, NoValue})
        }

        .function = null
        .findings = null
        .places.forget()
    }

    // Checks the values that the function gives to an owner that does not tell which locks their end takes.
    mtd checkMuted()
    {
        let function = unwrap .function
        let program  = function.program
        if not function.effects.hasMuted()
        {
            return
        }

        for at in function.effects.sitesOf(function.index)
        {
            let inst   = ref function.code.code[at]
            let callee = inst.op == .Call ? program.owners[inst.a] : NoValue
            let type   = callee == NoValue ? Native.Invalid : function.effects.mutedBy(callee)
            if type != Native.Invalid
            {
                let ended = String.from(program.names.get(program.symbols[program.types.structOf(type).symbol].name))
                .report(.StrictErrLockOrder, inst.position, {"sym", nameOfCallee(program, callee)}, {"func", ended})
            }
        }
    }

    // Checks the errors that the function gives: their end runs wherever a caller drops them, under any lock.
    mtd checkErrors()
    {
        let function = unwrap .function
        let program  = function.program
        for ref mark in function.marks.leaves
        {
            if mark.isBoxed
            {
                if not .isCaught(mark.address, mark.offset)
                {
                    .report(.StrictErrLockOrder, mark.position)
                }
            }
            else if function.effects.canErrorLock(program, mark.type)
            {
                .report(.StrictErrLockOrder, mark.position, {"what", program.typeName(mark.type)})
            }
        }
    }

    // Returns whether an address is the one of the value in an error that the function caught, which was judged where it was made.
    mtd const isCaught(address: IrValue, offset: u64)->bool
    {
        let function = unwrap .function
        let program  = function.program
        for ref inst in function.code.code where inst.op == .Call and inst.imm != 0
        {
            if isOfError(program, ref program.functions[program.owners[inst.a]], "opDrop") and isWithin(function.code, address, offset, function.code.arguments[inst.b])
            {
                return true
            }
        }

        // A variable that only receives what `Swag.Error.value` returns.
        var places: ThreadPlaces
        places.read(function.code, function.effects.testCalls())
        var place = places.placeOf(address).at(offset)
        for ref inst in function.code.code where inst.op == .Load and inst.dst == address
        {
            // The code only names what the value shows, which is its first word.
            place = places.placeOf(inst.a).at(inst.imm)
        }

        if place.root != .Slot
        {
            return false
        }

        var isGiven = false
        for ref inst in function.code.code
        {
            switch inst.op
            {
            case .Store, .MemCopy, .Vector, .AtomicStore, .AtomicExchange:
                let target = places.placeOf(inst.a)
                if target.root == .Slot and target.index == place.index
                {
                    return false
                }

            case .Call, .CallIndirect, .CallHost:
                for i in cast(u32, inst.imm)
                {
                    let target = places.placeOf(function.code.arguments[inst.b + i])
                    let callee = inst.op == .Call ? program.owners[inst.a] : NoValue
                    if target.root != .Slot or
                       target.index != place.index or
                       callee != NoValue and
                       function.effects.callOf(callee) == .Test
                    {
                        continue
                    }

                    if i != 0 or
                       callee == NoValue or
                       not target.isSame(place) or
                       not isOfError(program, ref program.functions[callee], "value")
                    {
                        return false
                    }

                    isGiven = true
                }

            default:
                break
            }
        }

        return isGiven
    }

    // Reports a closure that can run after the call, where the signature does not say it.
    mtd reportEscape()
    {
        let function = unwrap .function
        let escape   = function.effects.closureEscapeOf(function.index)
        if escape
        {
            let name = function.program.params[function.info.firstParam + escape.param].name
            let inst = ref function.code.code[escape.at]
            let many = inst.op == .Call and function.effects.runsByMany(function.program.owners[inst.a])
            .report(.StrictErrMissingClause, inst.position, {many ? "closure" : "param", String.from(function.program.names.get(name))})
        }
    }

    // Returns whether the code can do something that the walk checks.
    mtd const needsWalk()->bool
    {
        let function = unwrap .function
        let program  = function.program
        let effects  = function.effects
        for ref mark in function.marks.fields where mark.uses != 0 and
                                                    (effects.levels.guardOf(program, mark.uses) != 0 or effects.executors.boundOf(program, mark.uses) != 0)
        {
            return true
        }

        // A lock that the callers have changes what each call can take.
        if needsLock(program, function.index)
        {
            return true
        }

        for at in effects.sitesOf(function.index)
        {
            let inst = ref function.code.code[at]
            if inst.op == .Call
            {
                let callee = program.owners[inst.a]
                let call   = effects.callOf(callee)
                if call != .None and call != .Request and call != .Stop or effects.executorOf(callee) != 0 or effects.hasCallback(callee) or needsLock(program, callee) or .isMore(effects.of(program, callee))
                {
                    return true
                }
            }
            else if inst.op == .CallIndirect
            {
                if .isMore(effects.ofIndirect(program, function.index, at))
                {
                    return true
                }
            }
            else if .valueOf(inst) != NoValue or inst.op == .GlobalAddress and (.guardOfGlobal(inst) != null or .boundOfGlobal(inst) != null)
            {
                return true
            }
        }

        return false
    }

    // Returns whether what a call does can be a mistake, in a function that has no lock.
    mtd const isMore(effect: ThreadEffect)->bool
    {
        return effect.waits or .isStated and effect.runs and not .stated.runs or .isStated and not .function!.effects.levels.isWithin(effect.level, .stated.level)
    }

    // Reads what the function says of itself.
    mtd readSignature()
    {
        let function = unwrap .function
        let program  = function.program
        let effects  = function.effects
        .stated      = {}
        .isAllocator = false
        let isSaid = effects.isStated(program, function.index, ref .stated)
        .isStated   = isSaid
        .isBelieved = isSaid and isTrustedWhole(function.info)
        let method = effects.methodOf(function.index)
        if method != NoValue
        {
            // An implementation does no more than what its interface tells.
            // Memory is asked for under any lock, where nothing tells which allocator is there.
            .isAllocator = isOfAllocator(program, method)
            let asked = .isAllocator ? ThreadEffect{level: effects.levels.bottomOf(RuntimeModule)} : effects.of(program, method)
            .isBelieved = .isBelieved and
                          not .isAllocator and
                          effects.levels.isWithin(.stated.level, asked.level) and
                          (asked.waits or not .stated.waits)
            .stated.level = isSaid and not effects.levels.isWithin(.stated.level, asked.level) ? asked.level : isSaid ? .stated.level : asked.level
            .stated.waits = asked.waits
            .stated.runs  = asked.runs
            .stated.floor = asked.floor
            .isStated     = true
            let executor = effects.statedExecutor(program, function.info)
            if executor != 0 and executor != effects.executorOf(method)
            {
                .report(.StrictErrMissingClause, positionOf(program, function.info.unit, function.info.node), {"sym", String.from(nameOfCallee(program, function.index).toString())}, {"tok", "on"})
            }

            // A call through the interface does not know what a group has on loan.
            if lendsToGroup(effects, function.index)
            {
                .report(.StrictErrMissingClause, positionOf(program, function.info.unit, function.info.node), {"sym", String.from(nameOfCallee(program, function.index).toString())}, {"tok", "lends"})
            }
        }

        let info = function.info
        for i in info.firstClause until info.firstClause + info.clauseCount
        {
            let clause = ref program.clauses[i]
            if clause.kind == .On and function.effects.statedExecutor(program, info) == 0
            {
                .report(.SemaErrUnknownSymbol, positionOf(program, info.unit, clause.node), {"sym", String.from(program.names.get(clause.name))})
            }

            if clause.kind == .Locks and effects.levels.find(program, moduleOf(program, info.unit), clause.name) == NoLevel
            {
                .report(.SemaErrUnknownSymbol, positionOf(program, info.unit, clause.node), {"sym", String.from(program.names.get(clause.name))})
            }
        }
    }

    mtd report(id: DiagnosticId, position: u32, args: StrictArgument...)
    {
        let function = unwrap .function
        addFinding(unwrap .findings, function, id, positionShown(function, .at, position), args)
    }

    // ------------------------------------------------------------------------------------------------
    // Walk

    mtd walk()
    {
        let function = unwrap .function
        let code     = function.code
        .held.clear()
        .kept.clear()
        .shared.clear()
        .tried.clear()
        .states.clear()
        .states.resize(code.blocks.count)
        .order.clear()
        .field = 0
        for i in cast(u32, code.blocks.count) where code.blocks[i].count != 0
        {
            .order.add(i)
        }

        .order.sort(func|code|(a, b) => code.blocks[a].first <=> code.blocks[b].first)
        .holdStated()
        for block, i in .order
        {
            if i != 0
            {
                .enter(block)
            }

            let range = code.blocks[block]
            for at in range.first until range.first + range.count
            {
                if at == .stop
                {
                    return
                }

                .at = at
                .visitFields(at)
                .visit(at, code.code.opIndexPtr(at))
            }
        }
    }

    // Checks that the condition of a wait only reads what its lock guards: nothing else changes under this lock alone.
    mtd visitWaited(at: u32, inst: *const IrInst)
    {
        let function = unwrap .function
        switch inst.op
        {
        case .Call, .CallHost, .CallIndirect:
            let callee = inst.op == .Call ? function.program.owners[inst.a] : NoValue
            let quiet  = callee != NoValue and function.program.functions[callee].never & .Writes != .Zero
            for i in cast(u32, inst.imm) where callee == NoValue or isAddressArgument(function.program, callee, i)
            {
                let address = function.code.arguments[inst.b + i]
                .requireGuarded(at, address, 0)
                if not quiet and callee != NoValue and writesArgument(function.program, callee, i)
                {
                    .refuseWrite(at, address)
                }
            }

        case .Load, .AtomicLoad:
            .requireGuarded(at, inst.a, inst.imm)

        case .MemCopy:
            .requireGuarded(at, inst.b, 0)
            .refuseWrite(at, inst.a)

        case .Store, .MemZero, .Vector, .AtomicStore, .AtomicAdd, .AtomicAnd,
             .AtomicOr, .AtomicXor, .AtomicExchange, .AtomicCompare:
            .refuseWrite(at, inst.a)

        default:
            break
        }
    }

    // Refuses a write of the condition of a wait outside its own variables: it can run any number of times.
    mtd refuseWrite(at: u32, address: IrValue)
    {
        var isExact = true
        let place   = .places.originOf(address, ref isExact)
        if not isExact or place.root != .Slot
        {
            .report(.StrictErrUnguardedStorage, .function!.code.code[at].position, {"tok", "waitUntil"}, {"what", "condition"})
        }
    }

    // Checks that an address of the condition of a wait is in its own variables, in what it captured or in what the lock guards.
    mtd requireGuarded(at: u32, address: IrValue, offset: u64)
    {
        let function = unwrap .function
        var isExact  = true
        let place    = .places.originOf(address, ref isExact).at(offset)
        if isExact and (place.root == .Slot or place.root == .Value)
        {
            return
        }

        // A constant is no variable, and one with a lock is checked where the code names it.
        if place.root == .Global
        {
            let known = function.effects.globalAt(place.offset)
            if known == null or function.effects.levels.guardOf(function.program, function.program.symbols[known.symbol].attributes.uses) != 0
            {
                return
            }
        }

        for ref use in .uses where use.place.root == place.root and
                                   use.place.index == place.index and
                                   (not isExact or place.offset - #wrap use.place.offset < Math.max(use.size, 1))
        {
            return
        }

        .report(.StrictErrUnguardedStorage, function.code.code[at].position, {"value", "waitUntil"})
    }

    // Takes the locks that the callers must have.
    mtd holdStated()
    {
        let function = unwrap .function
        let program  = function.program
        let info     = function.info
        for i in info.firstClause until info.firstClause + info.clauseCount where program.clauses[i].kind == .Holds
        {
            let clause = ref program.clauses[i]
            let lock   = ref program.clausePlaces[clause.firstPlace]
            var place  = lock.root == .Param ? ThreadPlace{.Value, argumentOf(program, info, lock.index), 0} : ThreadPlace{}
            let level  = placeOfLock(program, function.effects, lock, info, ref place)
            .held.add({place: place, level: level, at: NoValue})
        }

        if let waited = function.effects.waitedLock(function.index)
        {
            .held.add({place: waited.place, level: waited.level, at: NoValue})
        }

        .held.add(.given.toSlice())
    }

    // Starts a block with the locks of the code that goes there.
    mtd enter(block: u32)
    {
        let state = .states.opIndexPtr(block)
        state.isEntered = true
        .held.clear()
        .held.add(rangeOf(ref .kept, state.first, state.count))
    }

    // Notes the locks that a jump to a block leaves there.
    mtd leave(block, at: u32)
    {
        let state = .states.opIndexPtr(block)
        if not state.isKnown
        {
            deref state = {cast(u32, .kept.count), cast(u32, .held.count), true, false}
            .kept.add(.held.toSlice())
            return
        }

        // A lock that only some paths have protects nothing, and still counts for the next waits.
        var isSame = state.count == .held.count
        for i in state.first until state.first + state.count
        {
            let known  = .kept.opIndexPtr(i)
            var isHeld = false
            for ref item in .held where item.at == known.at
            {
                isHeld = item.place.root != .Unknown
            }

            if not isHeld and known.place.root != .Unknown
            {
                known.place = {}
                isSame      = false
            }
        }

        if isSame
        {
            return
        }

        // Another path joins this one later than the code that already counted on its locks.
        if state.isEntered
        {
            .report(.StrictErrUnguardedStorage, .function!.code.code[at].position)
            return
        }

        .report(.StrictErrUntrustedOperation, .function!.code.code[at].position)
        let first = cast(u32, .kept.count)
        for i in state.first until state.first + state.count
        {
            .kept.add(.kept[i])
        }

        for item in .held
        {
            var isKnown = false
            for i in first until first + state.count where .kept[i].at == item.at
            {
                isKnown = true
            }

            if not isKnown
            {
                .kept.add({level: item.level, isShared: item.isShared, at: item.at})
            }
        }

        state.first = first
        state.count = cast(u32, .kept.count) - first
    }

    mtd visit(at: u32, inst: *const IrInst)
    {
        if .waited
        {
            .visitWaited(at, inst)
        }

        let value = .valueOf(inst)
        if value != NoValue and (.wordOf(value) != "waits" or not .isThreadEntry(inst.dst))
        {
            .report(.StrictErrMissingClause, inst.position, {"sym", nameOfCallee(.function!.program, value)}, {"tok", .wordOf(value)})
        }

        switch inst.op
        {
        case .Call:
            .visitCall(at, inst)

        case .CallIndirect:

            // Who gives a closure that only runs during the call adds what it does, and does not know the locks taken since.
            let function = unwrap .function
            if .hasOwnLock() or function.effects.callbackCalled(function.program, function.index, ref .places, inst) == NoValue
            {
                .meet(at, function.effects.ofIndirect(function.program, function.index, at), "this value")
            }

        case .GlobalAddress:
            .visitGlobal(inst)

        case .Jump:
            .leave(inst.a, at)

        case .Branch:
            .visitBranch(at, inst)

        case .Store, .MemCopy, .MemZero, .AtomicStore, .AtomicAdd, .AtomicAnd,
             .AtomicOr, .AtomicXor, .AtomicExchange, .AtomicCompare, .Vector:
            .requireWrite(inst.a, inst.op == .Store ? inst.imm : 0, inst.position)

        default:
            break
        }
    }

    // ------------------------------------------------------------------------------------------------
    // Calls

    mtd visitCall(at: u32, inst: *const IrInst)
    {
        let function = unwrap .function
        let program  = function.program
        let effects  = function.effects
        let callee   = program.owners[inst.a]
        let call     = effects.callOf(callee)
        let first    = inst.imm != 0 ? function.code.arguments[inst.b] : NoValue
        let executor = effects.executorOf(callee)
        if executor != 0 and executor != .executor
        {
            let name = program.names.get(program.symbols[executor].name)
            .report(.StrictErrMissingClause, inst.position, {"type", nameOfCallee(program, callee)}, {"value", String.from(name)})
        }

        switch call
        {
        case .Lock, .LockShared:
            .requireScope(at, inst.position, callee)
            .take(at, first, call == .LockShared)
            return

        case .LockTwo:
            .requireScope(at, inst.position, callee)
            .takeTwo(at, inst)
            return

        case .UnlockTwo:
            .requireScope(at, inst.position, callee)
            .giveBack(.places.placeOf(function.code.arguments[inst.b + 1]))
            .giveBack(.places.placeOf(first))
            return

        case .TryLock:
            .requireScope(at, inst.position, callee)
            .tryTake(at, first, inst.dst)
            return

        case .Unlock:
            .requireScope(at, inst.position, callee)
            .giveBack(.places.placeOf(first))
            return

        case .Start, .Join:
            var effect = effects.ofTasks(program, function.index, ref .places, inst)
            effect.runs = true
            .meet(at, effect, nameOfCallee(program, callee).toString())
            return

        case .Help:

            // Any task of the program can run there.
            if not .held.isEmpty()
            {
                .meet(at, {level: AnyLevel}, nameOfCallee(program, callee).toString())
                return
            }

            .report(.StrictErrUnboundedWait, inst.position, {"sym", nameOfCallee(program, callee)})
            return

        case .Wait:
            .report(.StrictErrUnboundedWait, inst.position, {"sym", nameOfCallee(program, callee)})

            // A condition gives its lock back and takes it again, trusted or not: what was read before is old.
            if cast(u32, inst.imm) == 2
            {
                let lock = .places.placeOf(.places.argumentOf(inst, 1))
                for ref item in .held where item.place.isSame(lock)
                {
                    .waits.add({.at, item.at})
                }
            }

            return

        case .Gather:
            .report(.StrictErrUnboundedWait, inst.position, {"type", String.from("arrive")})
            return

        case .Meet:
            .meet(at, {waits: true, floor: AnyLevel}, nameOfCallee(program, callee).toString())
            return

        case .Close:
            .meet(at, {waits: true, floor: effects.levelOfExecutor(program, function.index, .places.placeOf(first)), runs: true}, nameOfCallee(program, callee).toString())
            return

        case .WaitLimited:
            .waitLimited(inst, 1, "waitFor")
            return

        case .WaitUntil:
            let body = effects.bodyOf(program, function.index, ref .places, inst)
            .waitLimited(inst, 0, "waitUntil")
            if body == NoValue or effects.waitedLock(body) == null
            {
                .report(.StrictErrUnguardedStorage, inst.position, {"value", "waitUntil"})
            }

            .meet(at, {level: body == NoValue ? AnyLevel : effects.of(program, body).level}, "waitUntil")
            return

        case .Once:
            .makeOnce(at, inst, callee)
            return

        case .Release:
            let ended = effects.releaseOf(program, ref .places, first)
            .meet(at, ended == NoValue ? ThreadEffect{level: AnyLevel, runs: true} : effects.of(program, ended), nameOfCallee(program, callee).toString())
            return

        case .Test:
            return

        default:
            break
        }

        for ref lock in .held where not lock.isShared and lock.place.root != .Unknown
        {
            if nameOfAtomicCall(program, callee).count != 0
            {
                .atomics.add({at, lock.at})
            }

            break
        }

        for i in cast(u32, inst.imm) where not .shared.isEmpty()
        {
            if changesArgument(program, callee, i)
            {
                .requireWrite(function.code.arguments[inst.b + i], 0, inst.position)
            }
        }

        .requireHeld(inst, callee)

        // The callee of the end of an `Own` can be one that nothing else calls: what was found of it depends on the other sources.
        if not effects.isOwnerEnd(function.index)
        {
            .meetOwn(at, effects.of(program, callee), effects.ofCall(program, function.index, callee), nameOfCallee(program, callee).toString())
        }

        // What the callee can run during its call.
        let info = ref program.functions[callee]
        for i in Math.min(info.paramCount, 64) where effects.runsDuringCall(callee, i)
        {
            let place = .places.placeOf(.places.argumentOf(inst, argumentOf(program, info, i)))
            if effects.callbackAt(program, function.index, place) != NoValue and not .hasOwnLock()
            {
                continue
            }

            let body   = effects.closureAt(program, ref .places, place)
            let effect = body == NoValue ? ThreadEffect{level: AnyLevel, runs: true} : effects.of(program, body)
            let use    = body == NoValue ? null : effects.closureUseOf(body)
            if use != null and use.at == at
            {
                // The locks that are held here are checked in the closure, which does not know what is owed.
                .requireGiven(at, effect)
                .requireStated(inst.position, effect)
                continue
            }

            .meet(at, effect, "this value")
        }
    }

    // Takes the lock of a `Swag.Once`, runs its closure, and gives the lock back.
    mtd makeOnce(at: u32, inst: *const IrInst, callee: u32)
    {
        let function = unwrap .function
        let program  = function.program
        let effects  = function.effects
        let info     = ref program.functions[callee]
        let lock     = .places.argumentOf(inst, argumentOf(program, info, 0))
        let place    = .places.placeOf(.places.argumentOf(inst, argumentOf(program, info, 1)))
        let body     = effects.closureAt(program, ref .places, place)
        .take(at, lock, false)
        .meet(at, body == NoValue ? ThreadEffect{level: AnyLevel, runs: true} : effects.of(program, body), "this value")
        .giveBack(.places.placeOf(lock))
    }

    // Returns whether the function holds a lock that its callers do not know.
    mtd const hasOwnLock()->bool
    {
        for ref lock in .held where lock.at != NoValue
        {
            return true
        }

        var name = 0_u32
        return .promises.isOwedAt(.at, ref name)
    }

    // Checks that nobody waits for a promise that the function still has when an instruction can wait.
    mtd requireGiven(at: u32, effect: ThreadEffect)
    {
        let function = unwrap .function
        var name     = 0_u32
        if (effect.waits or effect.level == AnyLevel) and .promises.isOwedAt(at, ref name)
        {
            let text = String.from(name == 0 ? "promise" : function.program.names.get(name))
            if .promises.isBetweenSources(at)
            {
                .report(.StrictErrLockOrder, function.code.code[at].position, {"param", text}, {"tok", String.from("receive")})
            }
            else
            {
                .report(.StrictErrLockOrder, function.code.code[at].position, {"param", text})
            }
        }
    }

    // Checks that a call can take what it takes with the locks that are held, and that the signature tells it.
    mtd meet(at: u32, effect: ThreadEffect, name: string) => .meetOwn(at, effect, effect, name)

    // Does the same for a call, when the callers of the function add a part of what it does: `own` leaves this part out.
    mtd meetOwn(at: u32, effect, own: ThreadEffect, name: string)
    {
        let function = unwrap .function
        let program  = function.program
        let levels   = ref function.effects.levels
        let position = function.code.code[at].position
        for ref lock in .held
        {
            if lock.level == levels.bottomOf(RuntimeModule) and (effect.waits or effect.level != NoLevel)
            {
                .report(.StrictErrLockOrder, position, {"right", String.from(name)})
                break
            }

            if effect.level == AnyLevel
            {
                .report(.StrictErrLockOrder, position, {"what", String.from(name)}, {"value", levels.nameOf(program, lock.level)})
                break
            }

            if effect.waits and effect.level == NoLevel
            {
                .report(.StrictErrLockOrder, position, {"type", String.from(name)}, {"value", levels.nameOf(program, lock.level)})
                break
            }

            if effect.waits or not levels.isAbove(effect.level, lock.level)
            {
                .report(.StrictErrLockOrder, position, {"sym", levels.nameOf(program, effect.level)}, {"value", levels.nameOf(program, lock.level)})
                break
            }
        }

        .requireGiven(at, effect)

        // What waits for an executor from one of its tasks waits for itself.
        if effect.waits and
           .executor != 0 and
           not levels.isAbove(effect.floor, function.effects.executors.levelOf(.executor))
        {
            .report(.StrictErrLockOrder, position, {"value", String.from(program.names.get(program.symbols[.executor].name))})
            return
        }

        .requireStated(position, own)
    }

    // Checks that the signature tells what an instruction takes.
    mtd requireStated(position: u32, effect: ThreadEffect)
    {
        // The type of a function value does not say that it waits, so that a task or a callback cannot.
        // One that only runs during a call leaves it to the function that gives it.
        let function = unwrap .function
        if .isAllocator and .isMore(effect)
        {
            .report(.StrictErrLockOrder, position, {"owner", String.from(nameOfCallee(function.program, function.index))})
            return
        }

        if .isBelieved
        {
            return
        }

        let isTold = function.info.isLambda and function.effects.closureUseOf(function.index) == null
        if effect.waits and not .stated.waits and (.isStated or isTold)
        {
            .report(.StrictErrMissingClause, position, {"tok", "waits"})
        }

        let program = function.program
        let levels  = ref function.effects.levels
        if effect.waits and .stated.waits and not levels.isWithin(effect.floor, .stated.floor)
        {
            .report(.StrictErrMissingClause, position, {"what", effect.floor == AnyLevel ? String.from("anything") : levels.nameOf(program, effect.floor)}, {"tok", levels.nameOf(program, .stated.floor)})
        }

        if not .isStated
        {
            return
        }

        if levels.isWithin(effect.level, .stated.level)
        {
            if effect.runs and not .stated.runs
            {
                .report(.StrictErrMissingClause, position, {"type", String.from("tls")})
            }
        }
        else
        {
            let isFree  = .stated.level == NoLevel or .stated.level == levels.bottomOf(RuntimeModule)
            let isNever = isFree and function.info.never & (Effects.Locks | .Waits) != .Zero
            let taken   = levels.nameOf(program, effect.level)
            if isNever
            {
                .report(.StrictErrEffect, position, {"sym", taken})
            }
            else
            {
                .report(.StrictErrMissingClause, position, {"sym", taken}, {"value", levels.nameOf(program, .stated.level)})
            }
        }
    }

    // Refuses a lock that the code takes or gives back by hand: nothing would tell where it ends.
    mtd requireScope(at, position, callee: u32)
    {
        let function = unwrap .function
        let program  = function.program
        let number   = function.marks.expansionAt(at)
        if number == 0 or not isScopedLock(program, program.expansionCalls[number - 1].function)
        {
            .report(.StrictErrUntrustedOperation, position, {"sym", nameOfCallee(program, callee)})
        }
    }

    mtd take(at: u32, lock: IrValue, isShared: bool)
    {
        let function = unwrap .function
        let position = function.code.code[at].position
        let level    = function.effects.levelOfLock(function.program, function.index, ref .places, lock)
        let levels   = ref function.effects.levels
        for ref item in .held where not levels.isAbove(level, item.level)
        {
            .report(.StrictErrLockOrder, position, {"sym", levels.nameOf(function.program, level)}, {"value", levels.nameOf(function.program, item.level)})
            break
        }

        // Nobody waits for the lock of a variable that no task ever has.
        let place = .places.placeOf(lock)
        if place.root != .Slot or .tasks.isEverLent(place.index)
        {
            .requireStated(position, {level: level})
        }

        .held.add({place, level, isShared, at})
    }

    // Takes two locks of one level, which the runtime orders.
    mtd takeTwo(at: u32, inst: *const IrInst)
    {
        let function = unwrap .function
        let levels   = ref function.effects.levels
        let second   = function.code.arguments[inst.b + 1]
        .take(at, function.code.arguments[inst.b], false)
        let level = function.effects.levelOfLock(function.program, function.index, ref .places, second)
        let first = .held.back().level
        if level != first
        {
            .report(.StrictErrLockOrder, inst.position, {"sym", levels.nameOf(function.program, level)}, {"value", levels.nameOf(function.program, first)})
        }

        .held.add({.places.placeOf(second), level, false, at})
    }

    // Notes a lock that the code only has where the result of the call is true.
    mtd tryTake(at: u32, lock: IrValue, result: IrValue)
    {
        let function = unwrap .function
        let code     = function.code
        let level    = function.effects.levelOfLock(function.program, function.index, ref .places, lock)
        .tried.add({{.places.placeOf(lock), level, false, at}, result})

        // Trying again is a wait.
        for ref inst, i in code.code
        {
            let isBack = i >= at and
                         (inst.op == .Jump and code.blocks[inst.a].first <= at or inst.op == .Branch and Math.min(code.blocks[inst.a].first, code.blocks[inst.b].first) <= at)
            if isBack
            {
                .meet(at, {level: level}, "tryLock")
                return
            }
        }
    }

    // Goes on in two blocks, with the lock that the condition tells of in one of them.
    mtd visitBranch(at: u32, inst: *const IrInst)
    {
        var isTrue    = true
        let condition = .places.conditionOf(inst.dst, ref isTrue)
        for ref item in .tried where item.result == condition
        {
            .leave(isTrue ? inst.b : inst.a, at)
            .held.add(item.lock)
            .leave(isTrue ? inst.a : inst.b, at)
            .held.removeBack()
            return
        }

        .leave(inst.a, at)
        .leave(inst.b, at)
    }

    mtd giveBack(place: ThreadPlace)
    {
        for i in reversed(.held.count)
        {
            if .held[i].place.isSame(place)
            {
                .held.removeAtOrdered(i)
                return
            }
        }

        // The place of a lock can be one that nothing names.
        if not .held.isEmpty() and .held.back().place.root == .Unknown
        {
            .held.removeBack()
        }
    }

    // Checks a wait that gives back its lock: it takes it again after, so it has to be the highest one.
    mtd waitLimited(inst: *const IrInst, index: u32, name: string)
    {
        var limit = 0_u64
        if .places.isConstant(.places.argumentOf(inst, cast(u32, inst.imm) - 1), ref limit) and cast(u32, limit & Swag.U32.Max) == Swag.InfiniteWait
        {
            .report(.StrictErrUnboundedWait, inst.position, {"sym", String.from(name)})
        }

        .requireStated(inst.position, {waits: true})
        let lock = .places.placeOf(.places.argumentOf(inst, index))
        if .held.isEmpty() or .held.back().isShared or not .held.back().place.isSame(lock)
        {
            .report(.StrictErrLockOrder, inst.position, {"type", String.from(name)})
            return
        }

        .waits.add({.at, .held.back().at})
    }

    // Checks that the locks that the signature of a callee names are held.
    mtd requireHeld(inst: *const IrInst, callee: u32)
    {
        let function = unwrap .function
        let program  = function.program
        let info     = ref program.functions[callee]
        for i in info.firstClause until info.firstClause + info.clauseCount where program.clauses[i].kind == .Holds
        {
            let lock = ref program.clausePlaces[program.clauses[i].firstPlace]
            var place: ThreadPlace
            if lock.root == .Param
            {
                place = .places.placeOf(function.code.arguments[inst.b + argumentOf(program, info, lock.index)])
            }

            discard placeOfLock(program, function.effects, lock, info, ref place)
            if not .holds(place, true)
            {
                .report(.StrictErrUnguardedStorage, inst.position, {"what", nameOfCallee(program, callee)}, {"value", String.from(lastName(program, lock))})
            }
        }
    }

    // ------------------------------------------------------------------------------------------------
    // Guarded storage

    // Returns whether a lock is held, alone or not.
    mtd const holds(place: ThreadPlace, isAlone: bool)->bool
    {
        for ref item in .held where item.place.isSame(place) and (not isAlone or not item.isShared)
        {
            return true
        }

        return false
    }

    // Returns the instruction that takes a lock that is held, or `NoValue` when the caller has it.
    mtd const scopeOf(place: ThreadPlace)->u32
    {
        for ref item in .held where item.place.isSame(place)
        {
            return item.at
        }

        return NoValue
    }

    // Returns whether a place is in a variable of the function, or in the result that it makes, which no other task has.
    mtd const isLocal(place: ThreadPlace)->bool
    {
        let function = unwrap .function
        return place.root == .Slot or
               place.root == .Value and
               place.index == 0 and
               returnsInMemory(function.program, function.info.returnType)
    }

    // Checks the fields that the code names before an instruction.
    mtd visitFields(at: u32)
    {
        let function = unwrap .function
        let program  = function.program
        let marks    = function.marks.fields
        while .field < marks.count and marks[.field].at <= at
        {
            let mark  = ref marks[.field]
            let guard = function.effects.levels.guardOf(program, mark.uses)
            .field += 1
            let bound = function.effects.executors.boundOf(program, mark.uses)
            if bound != 0 and bound != .executor
            {
                let owner = .places.placeOf(mark.address)
                if not .isLocal(owner) or owner.root == .Slot and .tasks.isLentAt(function, at, owner.index)
                {
                    .reportBound(mark.position, mark.name, bound)
                }
            }

            if guard == 0
            {
                continue
            }

            let lock  = fieldNamed(program, mark.owner, guard)
            let place = .places.placeOf(mark.address).at(mark.offset - #wrap mark.place)
            if .isLocal(place) and (place.root != .Slot or not .tasks.isLentAt(function, at, place.index))
            {
                continue
            }

            if lock == null or not .holds(place.at(lock.offset), false)
            {
                .report(.StrictErrUnguardedStorage, mark.position, {"sym", String.from(program.names.get(mark.name))}, {"value", String.from(program.names.get(guard))})
            }
            else
            {
                .uses.add({place.at(mark.place), program.types.sizeOf(mark.type), at, .scopeOf(place.at(lock.offset)), mark.name})
            }

            if lock != null and
               .holds(place.at(lock.offset), false) and
               not .holds(place.at(lock.offset), true)
            {
                .share(place.at(mark.place), program.types.sizeOf(mark.type), .scopeOf(place.at(lock.offset)), mark.name)
            }
        }
    }

    // Checks a variable of the program that the code names.
    mtd visitGlobal(inst: *const IrInst)
    {
        let function = unwrap .function
        let program  = function.program
        let other    = .boundOfGlobal(inst)
        if other
        {
            let variable = ref program.symbols[other.symbol]
            .reportBound(inst.position, variable.name, function.effects.executors.boundOf(program, variable.attributes.uses))
        }

        let known = .guardOfGlobal(inst)
        if known == null
        {
            return
        }

        let symbol = ref program.symbols[known.symbol]
        let guard  = function.effects.levels.guardOf(program, symbol.attributes.uses)
        let lock   = program.find(symbol.parent, guard)
        let place  = lock == 0 or program.symbols[lock].kind != .Global ? ThreadPlace{} : ThreadPlace{.Global, 0, program.symbols[lock].value.bits}
        if not .holds(place, false)
        {
            .report(.StrictErrUnguardedStorage, inst.position, {"sym", String.from(program.names.get(symbol.name))}, {"value", String.from(program.names.get(guard))})
        }
        else
        {
            .uses.add({{.Global, 0, known.offset}, known.size, .at, .scopeOf(place), symbol.name})
        }

        if .holds(place, false) and not .holds(place, true)
        {
            .share({.Global, 0, known.offset}, known.size, .scopeOf(place), symbol.name)
        }
    }

    mtd reportBound(position: u32, name: NameId, executor: SymbolId)
    {
        let program = .function!.program
        .report(.StrictErrUnguardedStorage, position, {"sym", String.from(program.names.get(name))}, {"type", String.from(program.names.get(program.symbols[executor].name))})
    }

    // Returns the variable that an address is in when it is bound to an executor that the function does not run on, or null.
    mtd const boundOfGlobal(inst: *const IrInst)->maybe *const ThreadGlobal
    {
        let function = unwrap .function
        let known    = inst.detail == 1 ? null : function.effects.globalAt(inst.imm)
        if known == null
        {
            return null
        }

        let bound = function.effects.executors.boundOf(function.program, function.program.symbols[known.symbol].attributes.uses)
        return bound != 0 and bound != .executor ? known : null
    }

    // Returns the function whose address an instruction gives, when the type of a function value cannot say what it needs.
    mtd const valueOf(inst: *const IrInst)->u32
    {
        let function = unwrap .function
        let program  = function.program
        var target   = NoValue
        if inst.op == .FuncAddress
        {
            target = inst.a
        }
        else if inst.op == .GlobalAddress
        {
            let known = program.relocationAt(inst.imm)
            target = known != null and known.isFunction ? cast(u32, known.target) : NoValue
        }

        if target == NoValue
        {
            return NoValue
        }

        // A closure says nothing: its body is checked as it is. The table of an interface has the clauses of the interface.
        let index = program.owners[target]
        let info  = ref program.functions[index]
        if info.isLambda or info.kind != .Normal or function.effects.methodOf(index) != NoValue
        {
            return NoValue
        }

        return .wordOf(index) == "" ? NoValue : index
    }

    // Returns whether a function value is only read as the function that starts a new thread. The system calls it there with no
    // lock held, so that it can wait, which the type of the parameter does not say.
    mtd const isThreadEntry(value: IrValue)->bool
    {
        let function = unwrap .function
        let program  = function.program
        let code     = cast #unconst(*IrFunction, function.code)
        var reads, starts: u32
        for ref inst in code.code
        {
            var item = deref inst
            visitReads(code, ref item)
            {
                if deref operand == value
                {
                    reads += 1
                }
            }

            // A foreign function is reached through a host of the module.
            if (inst.op == .Call or inst.op == .CallHost) and inst.imm > EntryParameter and code.arguments[inst.b + EntryParameter] == value
            {
                let callee = inst.op == .Call ? program.owners[inst.a] : function.signatures.ofHost(inst.a)
                if callee == NoValue or not startsThread(program, callee)
                {
                    continue
                }

                starts += 1
            }
        }

        return starts != 0 and starts == reads
    }

    // Returns the clause that a function has and that no type of function can say, or an empty text.
    mtd const wordOf(function: u32)->string
    {
        let checked = unwrap .function
        let program = checked.program
        let effects = checked.effects
        if lendsToGroup(effects, function)
        {
            return "lends"
        }

        return effects.executorOf(function) != 0 ? "on" : needsLock(program, function) ? "holds" : effects.of(program, function).waits ? "waits" : ""
    }

    // Returns the guarded variable that an address is in, or null.
    mtd const guardOfGlobal(inst: *const IrInst)->maybe *const ThreadGlobal
    {
        let function  = unwrap .function
        let known     = inst.detail == 1 ? null : function.effects.globalAt(inst.imm)
        let isGuarded = known != null and
                        function.effects.levels.guardOf(function.program, function.program.symbols[known.symbol].attributes.uses) != 0
        return isGuarded ? known : null
    }

    // Notes that the code can only read a place, until its lock is given back.
    mtd share(place: ThreadPlace, size: u64, lock: u32, name: NameId)
    {
        if .shared.isEmpty()
        {
            let function = unwrap .function
            .origins.read(function.code, function.info, function.effects.testCalls())
        }

        .shared.add({place, size, lock, name})
    }

    // Returns whether the lock that lets others read a field too is still held.
    mtd const isShared(field: *const SharedField)->bool
    {
        for ref lock in .held where lock.at == field.lock and lock.isShared
        {
            return true
        }

        return false
    }

    // Checks that a write does not go to storage that others can read.
    mtd requireWrite(address: IrValue, offset: u64, position: u32)
    {
        if .shared.isEmpty()
        {
            return
        }

        var isExact = true
        let place   = .places.originOf(address, ref isExact).at(offset)
        for ref item in .shared where .isShared(item) and item.place.root == place.root and item.place.index == place.index
        {
            if not isExact or place.offset >= item.place.offset and place.offset - item.place.offset < item.size
            {
                .report(.StrictErrUnguardedStorage, position, {"tok", String.from(.function!.program.names.get(item.name))})
                return
            }
        }

        if isExact and place.root != .Unknown and place.root != .Value
        {
            return
        }

        // A call can give a pointer to what is there.
        let function = unwrap .function
        .found.clear()
        .origins.find(function.program, function.signatures, address, ref .found)
        for ref origin in .found where not origin.isExact and origin.root != .Unknown
        {
            for ref item in .shared where .isShared(item) and item.place.root == origin.root and item.place.index == origin.index
            {
                if origin.offset >= item.place.offset and origin.offset - item.place.offset < item.size
                {
                    .report(.StrictErrUnguardedStorage, position, {"tok", String.from(function.program.names.get(item.name))})
                    return
                }
            }
        }
    }
}

// Returns the position to show for a mistake at instruction `at`: what a macro does is shown where the source calls it.
func positionShown(function: *const StrictFunction, at, position: u32)->u32
{
    let program = function.program
    var number  = function.marks.expansionAt(at)
    var place   = position
    while number != 0 and unitAt(program, place, function.info.unit) != function.info.unit
    {
        let call = ref program.expansionCalls[number - 1]
        place  = positionOf(program, call.unit, call.node)
        number = call.outer
    }

    return place
}

// ------------------------------------------------------------------------------------------------
// Signatures

// Returns the first argument of the code that a parameter takes.
func argumentOf(program: *const Program, info: *const FunctionInfo, param: u32)->u32
{
    var result = returnsInMemory(program, info.returnType) ? 1_u32 : 0
    for i in param
    {
        result += TypeTable.isPair(program.types.storageKind(program.params[info.firstParam + i].type)) ? 2 : 1
    }

    return result
}

// Returns the value that the first parameter of a call receives, which the address of its result can come before.
func receiverOf(program: *const Program, places: *const ThreadPlaces, inst: *const IrInst)->IrValue
{
    let isInMemory = returnsInMemory(program, program.functions[program.owners[inst.a]].returnType)
    return places.argumentOf(inst, isInMemory ? 1 : 0)
}

// Returns whether a function can write what its argument `index` shows.
func writesArgument(program: *const Program, function, index: u32)->bool
{
    let info  = ref program.functions[function]
    var first = returnsInMemory(program, info.returnType) ? 1_u32 : 0
    if index < first
    {
        return true
    }

    for i in info.paramCount
    {
        let param = ref program.params[info.firstParam + i]
        let next  = first + (TypeTable.isPair(program.types.storageKind(param.type)) ? 2_u32 : 1)
        if index < next
        {
            return index == first and canWrite(program, param.type)
        }

        first = next
    }

    return true
}

// Returns whether a call changes what its argument `index` shows, and does not only give a pointer that can change it later.
func changesArgument(program: *const Program, function, index: u32)->bool
{
    let info = ref program.functions[function]
    return writesArgument(program, function, index) and
           info.never & .Writes == .Zero and
           not isElementOf(program, info)
}

// Returns whether a function receives an address as its argument `index`, and not only a number.
private func isAddressArgument(program: *const Program, function, index: u32)->bool
{
    let info  = ref program.functions[function]
    var first = returnsInMemory(program, info.returnType) ? 1_u32 : 0
    for i in info.paramCount
    {
        let type = program.params[info.firstParam + i].type
        let kind = program.types.kindOf(type)
        let next = first + (TypeTable.isPair(program.types.storageKind(type)) ? 2_u32 : 1)
        if index < next
        {
            return index == first and kind != .Bool and kind != .Enum and not TypeTable.isNumeric(kind)
        }

        first = next
    }

    return true
}

// Returns whether the signature of a function asks for a lock.
private func needsLock(program: *const Program, function: u32)->bool
{
    let info = ref program.functions[function]
    for i in info.firstClause until info.firstClause + info.clauseCount where program.clauses[i].kind == .Holds
    {
        return true
    }

    return false
}

// Moves `place`, a parameter, to the lock that a clause names there. Returns its level.
//
// The place becomes unknown when a pointer leads to the lock, since it can change.
private func placeOfLock(program: *const Program, effects: *const ThreadEffects, lock: *const ClausePlace, info: *const FunctionInfo, place: *ThreadPlace)->u32
{
    let module = moduleOf(program, info.unit)
    if lock.root == .Global
    {
        let symbol = ref program.symbols[lock.index]
        deref place = {.Global, 0, symbol.value.bits}
        if lock.fieldCount == 0
        {
            return effects.levels.levelOf(program, symbol.attributes.uses, moduleOf(program, symbol.unit))
        }
    }

    var owner = lock.root == .Global ? program.symbols[lock.index].type : program.params[info.firstParam + lock.index].type
    var uses  = 0_u32
    for i in lock.fieldCount
    {
        let isAddress = TypeTable.isAddress(program.types.kindOf(owner))
        let holder    = isAddress ? program.types.plainOf(program.types.get(owner).element) : program.types.plainOf(owner)
        let field     = fieldNamed(program, holder, program.clauseFields[lock.firstField + i])
        if field == null or isAddress and (i != 0 or lock.root == .Global)
        {
            deref place = {}
            return AnyLevel
        }

        deref place = place.at(field.offset)
        owner       = field.type
        uses        = field.uses
    }

    return effects.levels.levelOf(program, uses, module)
}

private func lastName(program: *const Program, place: *const ClausePlace)->string
{
    return program.names.get(place.fieldCount != 0 ? program.clauseFields[place.firstField + place.fieldCount - 1] : program.symbols[place.root == .Global ? place.index : 0].name)
}

// Returns the field of a struct with this name, or null.
func fieldNamed(program: *const Program, type: TypeId, name: NameId)->maybe *const Field
{
    if program.types.kindOf(type) != .Struct
    {
        return null
    }

    let layout = ref program.types.structs[program.types.records[program.types.plainOf(type)].index]
    for i in layout.fieldCount
    {
        let field = ref program.types.fields[layout.firstField + i]
        if field.name == name
        {
            return field
        }
    }

    return null
}

// Returns the name of a function as the program calls it.
func nameOfCallee(program: *const Program, function: u32)->String
{
    let symbol = program.functions[function].symbol
    return symbol == 0 ? String.from("func") : String.from(program.names.get(program.symbols[symbol].name))
}

// Returns whether a mixin holds a lock until the end of the scope around it.
private func isScopedLock(program: *const Program, function: u32)->bool
{
    let symbol = ref program.symbols[program.functions[function].symbol]
    let name   = program.names.get(symbol.name)
    let module = moduleOf(program, symbol.unit)
    let isBase = module == RuntimeModule or
                 module != NoModule and
                 program.names.get(program.symbols[program.modules[module].space].name) == "Core"
    return isBase and (name == "scopedLock" or name == "scopedLockShared" or name == "sharedLock" or name == "lockAll")
}

// Returns whether a function is a method of `Swag.Error`.
private func isOfError(program: *const Program, info: *const FunctionInfo, name: string)->bool
{
    let layout = program.types.kindOf(info.receiver) == .Struct ? program.types.structOf(info.receiver).symbol : 0_u32
    return layout != 0 and
           info.symbol != 0 and
           program.names.get(program.symbols[layout].name) == "Error" and
           moduleOf(program, program.symbols[layout].unit) == RuntimeModule and
           program.names.get(program.symbols[info.symbol].name) == name
}

// Returns whether an address is the one of the content of an error, which the code computes from the address of this error.
private func isWithin(code: *const IrFunction, address: IrValue, offset: u64, error: IrValue)->bool
{
    var sum = 0_u32
    for ref inst, i in code.code where inst.dst == address
    {
        if sum != 0 or inst.op != .Add or inst.a != error
        {
            return false
        }

        sum = cast(u32, i) + 1
    }

    if sum == 0
    {
        return false
    }

    let right = code.code[sum - 1].b
    for ref inst in code.code where inst.dst == right
    {
        if inst.op != .Const or inst.imm + offset != ErrorContent
        {
            return false
        }
    }

    return true
}

// Returns whether a function leaves something to a task that runs after it returns.
private func lendsToGroup(effects: *const ThreadEffects, function: u32)->bool
{
    for ref lend in effects.lendsOf(function) where lend.group != NoValue
    {
        return true
    }

    return false
}

// Position of the function that a thread runs, in the parameters of `pthread_create` and of `CreateThread`.
private const EntryParameter = 2

// Returns whether a function starts a thread of the system: `pthread_create` or `CreateThread` of the system, or the one of the
// module `win32`, which only reports its failure.
private func startsThread(program: *const Program, function: u32)->bool
{
    let info = ref program.functions[function]
    if info.symbol == 0 or info.paramCount <= EntryParameter
    {
        return false
    }

    let name = program.names.get(program.symbols[info.symbol].name)
    if info.kind == .Foreign
    {
        return name == "pthread_create" or name == "CreateThread"
    }

    let module = program.units[info.unit].module
    return name == "CreateThread" and
           module != NoModule and
           program.modules[module].space != RootSymbol and
           program.names.get(program.symbols[program.modules[module].space].name) == "Win32"
}
