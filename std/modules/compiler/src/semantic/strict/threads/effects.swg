#global internal
#global namespace Semantic

using Core

// What the calls take and wait for: what the signatures say, and what is found in the bodies that need no clause.

// Names the functions of the runtime that take a lock, give it back or wait.
enum ThreadCall: u8
{
    None            // Any other function
    Lock            // Takes a lock, alone
    LockShared      // Takes one with others that only read
    TryLock         // Takes one when it is free
    LockTwo         // Takes two of one level
    Unlock          // Gives one back
    UnlockTwo       // Gives two back
    Wait            // Waits for what nobody owes, without a limit of time
    Help            // Runs any task of the program until something is true, without a limit of time
    Gather          // Waits for the other parts of a barrier, which no task owes
    Meet            // Waits for the other end of a promise or of a channel
    WaitLimited     // Gives back the lock that it receives, waits, and takes it again
    WaitUntil       // The same, until the function that it receives tells that it is enough
    Start           // Starts a task, or runs it when nothing else can
    Join            // Waits for the children of a group, or for a task
    Stop            // Ends the program
    Close           // Waits for all the work of an executor
    Test            // Looks for a mistake while the program runs, in some configurations only
    Request         // Asks an allocator for memory
    Release         // Ends what a closure owns
    Once            // Takes the lock of a `Swag.Once`, and runs the closure that it receives under it
}

// Tells what a call does with the locks and the other tasks.
struct ThreadEffect
{
    level: u32      // The lowest level that it takes, `NoLevel` or `AnyLevel`
    waits: bool     // It waits for something else than a lock or its own children
    floor: u32      // The lowest level that it waits for, `NoLevel` when each wait has a limit of time
    runs:  bool     // Another task can run on this thread meanwhile
}

// Tells what a method of `Swag.AtomicValue` does.
enum AtomicUse: u8
{
    None
    Read
    Write
}

// How far the search for the effect of a function went.
private enum EffectState: u8
{
    Unknown
    Open
    Done
}

// Tells whether the clauses of a function say what it does.
private enum ClauseState: u8
{
    Unread
    Silent
    Said
}

private struct FoundEffect
{
    using effect: ThreadEffect
    state:        EffectState
    call:         ThreadCall
    order:        u32           // Place among the functions being searched
    low:          u32           // The first of these that it leads to
    firstTask:    u32           // First of the bodies that it starts in tasks
    taskCount:    u32           // Number of these
    firstLend:    u32           // First of what it leaves to tasks
    lendCount:    u32           // Number of these
    statedLends:  u32           // Number of the first ones, which its signature says
    firstWrite:   u32           // First of its writes through what it captured
    writeCount:   u32           // Number of these
    hasWrites:    bool          // These are known
    executor:     SymbolId      // The executor that it runs on, or zero
    submitted:    u32           // The lowest level of the executors that it gives tasks to, or `NoLevel`
    callbacks:    u64           // Parameters whose closure it runs during its call, one bit for each
    isTurn:       bool          // It is the body of a parallel loop
    isRunByMany:  bool          // It is a closure that several tasks can run at the same time
    isCircle:     bool          // It leads to itself, so that its callers cannot be told what its body does
    isOpen:       bool          // It starts one that nothing names, so that they can do anything
    isAlone:      bool          // Only itself was needed to know its effect, and not a circle of functions
    atomic:       AtomicUse     // What it does with an atomic value
    readsAtomic:  bool          // Its body reads an atomic value
    writesAtomic: bool          // Its body writes one
    namesGlobal:  bool          // Its body names a variable of the program
    locks:        bool          // Its body takes a lock
    isLighter:    bool          // Its effect lost the locks of its own variables
    isRead:       bool          // Its instructions were read
    clauses:      ClauseState
    stated:       ThreadEffect     // What its clauses say, when they are `Said`
    firstDrop:    u32              // First of the `ends` of the types that its clauses `drops` name, plus one, or zero when their end runs nothing
    endsThem:     bool             // Its body runs these ends, which `effect` leaves out
    firstSite:    u32              // First of the instructions of its body that matter here
    siteCount:    u32              // Number of these
}

// Holds the lock that a closure runs under, because the closure is written in a call of `waitUntil`.
struct WaitedLock
{
    function: u32
    place:    ThreadPlace     // As the closure sees it
    level:    u32
}

// Holds what the calls of a program do. Nothing changes it once the checkers run.
struct ThreadEffects
{
    levels:    ThreadLevels
    executors: ThreadExecutors

    private
    {
        items:      Array!{FoundEffect}         // By the number of the function in the program
        closed:     Array!{u32}                 // Strict functions whose effect was found, each one after those that it calls
        lent:       Array!{TaskLend}            // What the functions leave to tasks, together for each function
        writes:     Array!{TaskWrite}           // What the closures write, together for each one
        closures:   ClosureUses                 // The closures that only run during a call
        waited:     Array!{WaitedLock}          // The locks of the functions that only `waitUntil` calls
        owner:      NameId                      // `Up`
        owners:     HashTable!{u32, u32}        // For the end of an `Own`, the first of its `ends` plus one
        ends:       Array!{u32}                 // What the end of the object of an `Own` runs, then `NoValue`, for each one
        errors:     HashTable!{TypeId, u32}     // For the type of an error, the first of its `ends`
        muted:      HashTable!{u32, TypeId}     // For a function that takes a value over in an owner that does not tell all the locks of its end, the type of this value
        dropped:    HashTable!{TypeId, u32}     // For a type that a clause `drops` names, the first of its `ends` plus one, or zero
        firstError: u32                         // First of the `ends` of the errors
        tested:     Array!{u32}                 // Functions of the module that only test the code
        steps:      Array!{EffectStep}          // The functions being searched, each one called by the one before
        opened:     Array!{u32}                 // Those whose effect is not known yet
        sites:      Array!{u32}                 // Instructions that matter, together for each function
        readers:    Array!{u32}                 // For each function, the last one whose code calls it, plus one
        ofMethod:   HashTable!{u32, u32}        // For a method that implements one of an interface, the declaration of this one
        tasks:      Array!{u32}                 // Functions that tasks run, for each one that starts them
        places:     ThreadPlaces                // Those of `readCode`
        readCode:   maybe *const IrFunction
        many:       Array!{ManyCapture}          // What the turns of loops captured of a closure that several tasks can run
        ownedBy:    maybe *const TaskChecker     // Tells the variables that no task has, while a function is read again
        globals:    Array!{ThreadGlobal}         // Variables of the program, in the order of their places
        promises:   bool                         // The program has a promise
        watches:    bool                         // The program has a variable that a lock guards or that an executor owns
        hasLighter: bool                         // A function has `isLighter`
    }
}

// Tells that a turn captured a closure that its function received, and that several tasks can run at the same time.
private struct ManyCapture
{
    function: u32     // The body of the loop
    offset:   u64     // Place of the captured value
}

// Holds a variable of the program.
struct ThreadGlobal
{
    offset:    u64
    size:      u64
    symbol:    SymbolId
    isWatched: bool     // A lock guards it, or an executor owns it
}

// Tells where the ends of the types that a function drops start.
private struct FunctionDrop
{
    function: u32
    first:    u32     // Among the `ends`, plus one
}

// Holds a function whose body is being searched.
private struct EffectStep
{
    function: u32
    at:       u32     // The next one of its sites
}

impl ThreadEffects
{
    // Reads what the calls of some functions do.
    mtd read(program: *Program, signatures: *const StrictSignatures, functions: *const Array!{u32})
    {
        .readOwners(program)
        .readErrors(program, functions)
        let drops = .findDrops(program)
        for ref start in signatures.heldStarts()
        {
            discard .dropOf(program, start.given)
            discard .dropOf(program, start.known)
        }

        .levels.read(program)
        .executors.read(program, ref .levels)
        .owner = program.names.intern("Up")
        .items.resize(program.functions.count)
        for item in drops
        {
            .items[item.function].firstDrop = item.first
        }

        .readers.resize(program.functions.count)
        for i in cast(u32, program.functions.count)
        {
            let info = ref program.functions[i]
            .items[i].call = callNamed(program, info)
            if .items[i].call == .Test and info.target != NoValue
            {
                .tested.add(info.target)
            }

            .readLendClauses(program, i, info)
            .items[i].executor = .statedExecutor(program, info)
            if moduleOf(program, info.unit) == RuntimeModule
            {
                .items[i].atomic = atomicUseOf(program, info)
                continue
            }

            if info.symbol == 0 or program.symbols[info.container].kind != .Implementation
            {
                continue
            }

            let method = knownInterfaceMethod(program, i)
            if method != NoValue and program.units[info.unit].isStrict
            {
                .ofMethod.add(i, method)
            }
        }

        // A variable `tls` has its place in other data.
        for ref symbol, i in program.symbols where symbol.kind == .Global and
                                                   symbol.state == .Done and
                                                   symbol.value.type != Native.Invalid and
                                                   symbol.value.count == 0
        {
            let uses      = symbol.attributes.uses
            let isWatched = uses != 0 and (.levels.guardOf(program, uses) != 0 or .executors.boundOf(program, uses) != 0)
            .globals.add({symbol.value.bits, program.types.sizeOf(symbol.type), cast(u32, i), isWatched})
            .watches = .watches or isWatched
        }

        .globals.sort(func(a, b) => a.offset <=> b.offset)

        for ref layout in program.types.structs
        {
            .promises = .promises or isGiver(program, layout.type)
        }

        .closures.readParams(program, signatures, me)

        // What a strict function calls is all that its checks ask for.
        for function in functions
        {
            .search(program, function)
        }

        for i in .firstError until cast(u32, .ends.count) where .ends[i] != NoValue
        {
            .search(program, .ends[i])
        }

        .findMuted(program, signatures)
        for function in .closed where program.units[program.functions[function].unit].isStrict
        {
            .closures.readUses(program, signatures, me, function)
        }

        // Each one comes after those that it calls. In a circle of functions, one of them has to say it.
        if .executors.isEmpty()
        {
            return
        }

        for function in .closed
        {
            .inferExecutor(program, function)
        }

        // A closure that only runs during a call runs where its function does.
        for ref use in .closures.all()
        {
            .items[use.body].executor = .executorAround(use.body)
        }
    }

    // Returns whether a function is the end of an `Own`. Its effect is the one of the end of what it owns, and of its memory, which is known
    // without its code: the call that releases the object there, which only has its address, is not judged.
    mtd const isOwnerEnd(function: u32)->bool => .owners.contains(function)

    // Returns the functions of the module that a configuration calls to test the code, which change nothing for the checkers.
    mtd const testCalls()->[..] const u32 => .tested.toSlice()

    // Returns the type of a value that a function takes over in an owner that does not tell all the locks of its end, or `Invalid`.
    mtd const mutedBy(function: u32)->TypeId
    {
        let found = .muted.tryFind(function)
        return found == null ? Native.Invalid : found.value
    }

    // Returns whether `mutedBy` has something to tell for some function.
    mtd const hasMuted()->bool => not .muted.isEmpty()

    // Returns the strict functions, each one after those that it calls.
    mtd const calledFirst()->*const Array!{u32} => ref .closed

    // Returns what a function leaves to tasks.
    mtd const lendsOf(function: u32)->[..] const TaskLend
    {
        let item = ref .items[function]
        return rangeOf(ref .lent, item.firstLend, item.lendCount)
    }

    // Returns what the signature of a function says that it leaves to tasks.
    mtd const statedLendsOf(function: u32)->[..] const TaskLend
    {
        let item = ref .items[function]
        return rangeOf(ref .lent, item.firstLend, item.statedLends)
    }

    // Keeps what the body of a function leaves to tasks, with what its signature says. A signature that says one thing can forget another.
    mtd setLends(function: u32, lends: *const Array!{TaskLend})
        where ends .lent
    {
        let item  = .items.opIndexPtr(function)
        let first = cast(u32, .lent.count)
        for i in item.statedLends
        {
            let stated = .lent[item.firstLend + i]
            .lent.add(stated)
        }

        .lent.add(lends.toSlice())
        item.firstLend = first
        item.lendCount = item.statedLends + cast(u32, lends.count)
    }

    // Leaves out of the effect of a function the locks of its own variables: `checker` just found that no task has them.
    //
    // The functions come in the order of [[calledFirst]], so that what it calls was done before.
    mtd leaveOwnLocks(program: *const Program, function: u32, checker: *const TaskChecker)
    {
        let item   = .items.opIndexPtr(function)
        let info   = ref program.functions[function]
        let isFree = not item.waits and .levels.isWithin(item.level, .levels.bottomOf(RuntimeModule))
        if isFree or
           not item.isAlone or
           info.target >= program.module.functions.count or
           not .canBeLighter(program, function)
        {
            return
        }

        let before = item.effect
        var step   = EffectStep{function: function}
        item.level = NoLevel
        item.waits = false
        item.runs  = false
        item.floor = NoLevel
        .ownedBy   = checker
        let missing = .nextCall(program, ref step)
        .ownedBy = null
        Swag.assert(missing == NoValue)
        item.isLighter = item.level != before.level or item.waits != before.waits or item.floor != before.floor
        .hasLighter    = .hasLighter or item.isLighter
    }

    // Returns whether a function takes a lock itself, or runs one whose own locks were left out.
    private mtd const canBeLighter(program: *const Program, function: u32)->bool
    {
        let item = ref .items[function]
        if item.locks or not .hasLighter
        {
            return item.locks
        }

        let code = ref program.module.functions[program.functions[function].target].code
        for at in .sitesOf(function) where code[at].op == .Call
        {
            let callee = program.owners[code[at].a]
            if .items[callee].isLighter or .hasCallback(callee)
            {
                return true
            }
        }

        return item.taskCount != 0 or .owners.contains(function)
    }

    // Keeps what the body of a closure writes through what it captured.
    mtd setWrites(function: u32, writes: *const Array!{TaskWrite})
        where ends .writes
    {
        let item = .items.opIndexPtr(function)
        item.hasWrites  = true
        item.firstWrite = cast(u32, .writes.count)
        item.writeCount = cast(u32, writes.count)
        .writes.add(writes.toSlice())
    }

    // Returns whether a closure can write through the value captured at a place. One that was not read yet can.
    mtd const canWriteAt(function: u32, capture, size: u64)->bool => not .items[function].hasWrites or .writeOf(function, capture, size) != NoValue

    // Returns the position of the first write that a closure makes through the value captured at a place, or `NoValue`.
    mtd const writeOf(function: u32, capture, size: u64)->u32
    {
        let item = ref .items[function]
        for ref write in rangeOf(ref .writes, item.firstWrite, item.writeCount) where write.capture >= capture and write.capture < capture + size
        {
            return write.position
        }

        return NoValue
    }

    // Returns the lock that a function runs under because `waitUntil` alone calls it, or null.
    mtd const waitedLock(function: u32)->maybe *const WaitedLock
    {
        for ref item in .waited where item.function == function
        {
            return item
        }

        return null
    }

    // Returns the executor that a function runs on, or zero when it runs anywhere.
    mtd const executorOf(function: u32)->SymbolId => .items[function].executor

    // Returns whether the body of a function reads an atomic value and writes one.
    mtd const changesAtomic(function: u32)->bool => .items[function].readsAtomic and .items[function].writesAtomic

    // Returns whether the body of a function can name a variable of the program.
    mtd const canNameGlobal(function: u32)->bool => .items[function].namesGlobal or not .items[function].isRead

    // Returns the instructions of a function that matter for the locks, the waits and the tasks, in their order: its calls, the
    // functions that it takes as values, and the variables that a lock guards or that an executor owns.
    //
    // Only the first call of a function is there, unless its arguments change what it does.
    mtd const sitesOf(function: u32)->[..] const u32
    {
        let item = ref .items[function]
        return rangeOf(ref .sites, item.firstSite, item.siteCount)
    }

    // Returns whether a closure given to a parameter can only run during the call, on the thread of the caller.
    //
    // It then has the executor of the caller, and the locks that the caller holds there. What the signature of the callee says does
    // not count what the closure does: the caller adds it.
    mtd const runsDuringCall(function, param: u32)->bool => .closures.runsDuringCall(function, param)

    // Returns whether a function has a parameter that only runs during the call.
    mtd const hasCallback(function: u32)->bool => .closures.hasCallback(function)

    // Returns where a closure is given, when it only runs during calls of the function that makes it, or null.
    mtd const closureUseOf(body: u32)->maybe *const ClosureUse => .closures.useOf(body)

    // Returns the instruction that lets a parameter run after the call while the signature does not say it, or null.
    mtd const closureEscapeOf(function: u32)->maybe *const ClosureEscape => .closures.escapeOf(function)

    // Returns the parameter that a call through an address runs, when this one only runs during the call, or `NoValue`.
    mtd const callbackCalled(program: *const Program, function: u32, places: *const ThreadPlaces, inst: *const IrInst)->u32
    {
        return .callbackAt(program, function, places.loadedFrom(inst.a))
    }

    // Returns the parameter that has its closure at a place, when it only runs during the call, or `NoValue`.
    mtd const callbackAt(program: *const Program, function: u32, place: ThreadPlace)->u32
    {
        let param = place.root == .Value and place.offset == 0 ? paramAt(program, ref program.functions[function], place.index) : NoValue
        return param < 64 and .closures.runsDuringCall(function, param) ? param : NoValue
    }

    // Returns the executor that the signature of a function names, or zero.
    mtd const statedExecutor(program: *const Program, info: *const FunctionInfo)->SymbolId
    {
        for i in info.firstClause until info.firstClause + info.clauseCount where program.clauses[i].kind == .On
        {
            return .executors.find(program, ref .levels, moduleOf(program, info.unit), program.clauses[i].name)
        }

        return 0
    }

    // Returns the level of the executor that an address leads to.
    mtd const levelOfExecutor(program: *const Program, function: u32, place: ThreadPlace)->u32
    {
        if place.root == .Slot
        {
            return .levels.bottomOf(moduleOf(program, program.functions[function].unit))
        }

        let known  = place.root == .Global ? .globalAt(place.offset) : null
        let result = known != null and known.offset == place.offset ? .executors.levelOf(known.symbol) : NoLevel
        return result == NoLevel ? AnyLevel : result
    }

    // Returns whether a function is the body of a parallel loop.
    mtd const isTurn(function: u32)->bool => .items[function].isTurn

    // Returns whether a function is a closure that several tasks can run at the same time.
    mtd const isRunByMany(function: u32)->bool => .items[function].isRunByMany

    // Returns whether the signature of a function says that several tasks can run the closure of a parameter at the same time.
    mtd const saysMany(function, param: u32)->bool
    {
        for ref lend in .statedLendsOf(function) where lend.isMany and lend.param == param
        {
            return true
        }

        return false
    }

    // Returns whether the signature of a function says that several tasks can run a closure that it receives.
    mtd const runsByMany(function: u32)->bool
    {
        for ref lend in .statedLendsOf(function) where lend.isMany
        {
            return true
        }

        return false
    }

    // Returns whether a captured value of a turn is a closure that several tasks can run at the same time.
    mtd const isManyCapture(function: u32, offset: u64)->bool
    {
        for ref item in .many where item.function == function and item.offset == offset
        {
            return true
        }

        return false
    }

    // Returns the function that a call starts in a task, or `NoValue`.
    mtd const bodyStarted(program: *const Program, code: *const IrFunction, places: *const ThreadPlaces, inst: *const IrInst)->u32
    {
        let closure = closureStarted(program, code, inst)
        return closure == NoValue ? NoValue : .closureAt(program, places, places.placeOf(closure))
    }

    // Returns the function that ends what the closure of a call that starts a task owns, or `NoValue`.
    mtd const releaseStarted(program: *const Program, code: *const IrFunction, places: *const ThreadPlaces, inst: *const IrInst)->u32
    {
        let closure = closureStarted(program, code, inst)
        return closure == NoValue ? NoValue : .releaseOf(program, places, closure)
    }

    // Returns the function that ends what the closure at an address owns, or `NoValue` when it is not known.
    mtd const releaseOf(program: *const Program, places: *const ThreadPlaces, closure: IrValue)->u32
    {
        // It follows the closure, see `Swag.MovedFunc`.
        let place = places.placeOf(closure).at(8 + ClosureCaptureSize)
        return place.root == .Slot ? .closureAt(program, places, place) : NoValue
    }

    // Returns whether a function must say what it leaves to tasks.
    mtd const mustLend(program: *const Program, function: u32)->bool => .items[function].isCircle or .mustSay(program, function)

    // Returns the function that a call starts in a task, or `NoValue`.
    mtd const bodyOf(program: *const Program, function: u32, places: *const ThreadPlaces, inst: *const IrInst)->u32
    {
        return .bodyStarted(program, ref program.module.functions[program.functions[function].target], places, inst)
    }

    // Returns whether every task can use a value of a type at the same time: it is atomic, a lock, or made of these and of what
    // they guard.
    mtd const isShareable(program: *const Program, type: TypeId, depth = 0_u32)->bool
    {
        const MaxDepth = 8
        let plain  = program.types.plainOf(type)
        let record = ref program.types.records[plain]
        if record.kind == .Array
        {
            return .isShareable(program, record.element, depth)
        }

        if record.kind != .Struct or depth >= MaxDepth
        {
            return false
        }

        let layout = ref program.types.structs[record.index]
        if layout.symbol != 0 and moduleOf(program, program.symbols[layout.symbol].unit) == RuntimeModule
        {
            let name = program.names.get(program.symbols[layout.symbol].name)
            for item in SharedTypes where item == name
            {
                return true
            }

            return false
        }

        for i in layout.fieldCount
        {
            let field = ref program.types.fields[layout.firstField + i]
            if .levels.guardOf(program, field.uses) == 0 and
               .executors.boundOf(program, field.uses) == 0 and
               not .isShareable(program, field.type, depth + 1)
            {
                return false
            }
        }

        return layout.fieldCount != 0
    }

    // Returns whether the program can owe a promise.
    mtd const hasPromises()->bool => .promises

    // Returns whether an object leads to the one that owns it, with a field marked by `Swag.Up`.
    mtd const hasOwner(program: *const Program, type: TypeId)->bool
    {
        let record = ref program.types.records[program.types.plainOf(type)]
        if record.kind != .Struct
        {
            return false
        }

        let layout = ref program.types.structs[record.index]
        for i in layout.fieldCount
        {
            var item = program.types.fields[layout.firstField + i].uses
            while item != 0
            {
                if program.attributeUses[item - 1].known == .owner
                {
                    return true
                }

                item = program.attributeUses[item - 1].previous
            }
        }

        return false
    }

    // Returns what a function of the runtime does with a lock.
    mtd const callOf(function: u32)->ThreadCall => .items[function].call

    // Returns what a call of a function does.
    mtd const of(program: *const Program, function: u32)->ThreadEffect
    {
        let item   = ref .items[function]
        var isSaid = false
        var result = .ofItself(program, function, ref isSaid)
        if item.firstDrop != 0 and (isSaid or item.endsThem)
        {
            var at = item.firstDrop - 1
            while .ends[at] != NoValue
            {
                result = .both(result, .ofItself(program, .ends[at], ref isSaid))
                at     += 1
            }
        }

        return result
    }

    // Returns what a call of `callee` does in `function`, without the end of the types that `function` says to drop: its callers add it.
    mtd const ofCall(program: *const Program, function, callee: u32)->ThreadEffect
    {
        if .items[function].firstDrop == 0
        {
            return .of(program, callee)
        }

        if .isDrop(program, function, callee)
        {
            return {}
        }

        let item   = ref .items[callee]
        var isSaid = false
        var result = .ofItself(program, callee, ref isSaid)
        if item.firstDrop != 0 and (isSaid or item.endsThem)
        {
            var at = item.firstDrop - 1
            while .ends[at] != NoValue
            {
                if not .isDrop(program, function, .ends[at])
                {
                    result = .both(result, .ofItself(program, .ends[at], ref isSaid))
                }

                at += 1
            }
        }

        return result
    }

    // Returns whether the end of an error of a type can take a lock of the program or wait.
    mtd const canErrorLock(program: *const Program, type: TypeId)->bool
    {
        let first = .errors.tryFind(type)
        if first == null
        {
            return false
        }

        var at = first.value
        while .ends[at] != NoValue
        {
            // Nothing is under the locks of the runtime.
            let effect = .of(program, .ends[at])
            if effect.waits or effect.level != NoLevel and effect.level != .levels.bottomOf(RuntimeModule)
            {
                return true
            }

            at += 1
        }

        return false
    }

    // Returns what a call through an address does, at instruction `at` of a function.
    mtd const ofIndirect(program: *const Program, function, at: u32)->ThreadEffect
    {
        // An allocator takes no other lock than those at the level of the runtime, whoever writes it: its own body is judged for that.
        let marks = program.marksOf(program.functions[function].target)
        if marks.requestAt(at)
        {
            return {level: .levels.bottomOf(RuntimeModule)}
        }

        for ref mark in marks.methods where mark.at == at
        {
            return .of(program, mark.function)
        }

        return {level: AnyLevel, runs: true}
    }

    // Returns whether another task can run on this thread during a call, so that the variables `tls` change.
    mtd const runsOthers(program: *const Program, function: u32, places: *const ThreadPlaces, at: u32, inst: *const IrInst)->bool
    {
        if inst.op != .Call
        {
            return .ofIndirect(program, function, at).runs
        }

        let callee = program.owners[inst.a]
        switch .items[callee].call
        {
        case .Start, .Join, .Help, .Close:
            return true

        case .Release:
            let ended = .releaseOf(program, places, places.argumentOf(inst, 0))
            return ended == NoValue or .of(program, ended).runs

        case .None:
            break

        default:
            return false
        }

        if .of(program, callee).runs
        {
            return true
        }

        let info = ref program.functions[callee]
        for i in Math.min(info.paramCount, 64) where .runsDuringCall(callee, i)
        {
            let body = .closureAt(program, places, places.placeOf(places.argumentOf(inst, argumentOf(program, info, i))))
            if body == NoValue or .of(program, body).runs
            {
                return true
            }
        }

        return false
    }

    // Returns what a call that starts a task or waits for some does in a function: what their bodies do.
    //
    // A task can run at once, when no other thread can take it. Only a group that belongs to the function has no other task.
    mtd const ofTasks(program: *const Program, function: u32, places: *const ThreadPlaces, inst: *const IrInst)->ThreadEffect
    {
        let code = ref program.module.functions[program.functions[function].target]
        if .items[program.owners[inst.a]].call != .Join
        {
            let body  = .bodyStarted(program, code, places, inst)
            let ended = .releaseStarted(program, code, places, inst)
            let level = ended == NoValue ? NoLevel : .of(program, ended).level
            return {level: body == NoValue ? AnyLevel : .levels.lowest(level, .of(program, body).level)}
        }

        // A group gives nothing to an executor.
        let item   = ref .items[function]
        let group  = places.placeOf(receiverOf(program, places, inst))
        let holder = nameOfReceiver(program, program.owners[inst.a])
        let isTask = holder == "Task" or holder == "Work"
        if item.isOpen or group.root != .Slot
        {
            let floor = not isTask ? NoLevel : group.root != .Slot ? AnyLevel : item.submitted
            return {level: AnyLevel, waits: floor != NoLevel, floor: floor}
        }

        // A child that waits is refused where it starts, so that a join is only held by the locks.
        var result: ThreadEffect
        result.floor = isTask ? item.submitted : NoLevel
        result.waits = result.floor != NoLevel
        for i in item.firstTask until item.firstTask + item.taskCount
        {
            result.level = .levels.lowest(result.level, .of(program, .tasks[i]).level)
        }

        // Another function can start tasks in the group.
        for ref call in code.code where call.op == .Call and .items[program.owners[call.a]].call == .None
        {
            let callee = program.owners[call.a]
            for i in cast(u32, call.imm) where moduleOf(program, program.functions[callee].unit) != RuntimeModule
            {
                let place = places.placeOf(places.argumentOf(call, i))
                if place.root == .Slot and place.index == group.index
                {
                    result.level = .levels.lowest(result.level, .of(program, callee).level)
                }
            }
        }

        return result
    }

    // Returns whether a function must say what it does. Otherwise, its callers know what its body does.
    mtd const mustSay(program: *const Program, function: u32)->bool
    {
        let info = ref program.functions[function]
        return program.units[info.unit].isStrict and isExported(program, info)
    }

    // Returns the declaration that the callers of a function see through an interface, or `NoValue`.
    mtd const methodOf(function: u32)->u32
    {
        let known = .ofMethod.tryFind(function)
        return known == null ? NoValue : known.value
    }

    // Reads the clauses of a function. Returns false when it has none, and its body tells the rest.
    mtd const isStated(program: *const Program, function: u32, effect: *ThreadEffect)->bool
    {
        let info   = ref program.functions[function]
        var isSaid = info.never & (Effects.Locks | .Waits) != .Zero

        // The runtime calls nothing of the program under its locks, so that only who never waits has to know them.
        effect.level = isSaid and info.never & .Waits == .Zero ? .levels.bottomOf(RuntimeModule) : effect.level
        for i in info.firstClause until info.firstClause + info.clauseCount
        {
            let clause = ref program.clauses[i]
            if clause.kind == .Locks
            {
                let level = .levels.find(program, moduleOf(program, info.unit), clause.name)
                effect.level = level == NoLevel ? AnyLevel : level
                isSaid       = true
            }
            else if clause.kind == .Ends and program.clausePlaces[clause.firstPlace].root == .Thread
            {
                effect.runs = true
            }
            else if clause.kind == .Waits
            {
                // The name is the one of an executor, or a level. Without one, nothing has to be above what the function waits for.
                let module   = moduleOf(program, info.unit)
                let executor = clause.name == 0 ? 0_u32 : .executors.find(program, ref .levels, module, clause.name)
                let level    = executor != 0 ? .executors.levelOf(executor) : clause.name == 0 ? NoLevel : .levels.find(program, module, clause.name)
                effect.waits = true
                effect.floor = level == NoLevel ? AnyLevel : level
            }
        }

        if not isSaid and (info.kind == .Prototype or .mustSay(program, function))
        {
            effect.level = AnyLevel
            isSaid       = true
        }

        // Who can take any lock can also run any task: only the function that says what it takes has to say this too.
        effect.runs = effect.runs or effect.level == AnyLevel
        return isSaid
    }

    // Returns the function of the closure at a place, or `NoValue`. What a variable of the program starts with can change.
    mtd const closureAt(program: *const Program, places: *const ThreadPlaces, place: ThreadPlace)->u32
    {
        var target = NoValue
        if place.root == .Global and .globalAt(place.offset) == null
        {
            target = functionIn(program, place.offset)
        }
        else if place.root == .Slot
        {
            target = places.functionIn(place)
        }

        return target == NoValue ? NoValue : program.owners[target]
    }

    // Returns the variable of the program that holds a byte of its data, or null.
    mtd const globalAt(offset: u64)->maybe *const ThreadGlobal
    {
        var low  = 0_u64
        var high = .globals.count
        while low < high
        {
            let middle = (low + high) / 2
            if .globals[middle].offset <= offset
            {
                low = middle + 1
            }
            else
            {
                high = middle
            }
        }

        if low == 0
        {
            return null
        }

        let found = .globals.opIndexPtr(low - 1)
        return offset - found.offset < Math.max(found.size, 1) ? found : null
    }

    // Returns the level of a lock that a call receives.
    mtd const levelOfLock(program: *const Program, function: u32, places: *const ThreadPlaces, lock: IrValue)->u32
    {
        let info   = ref program.functions[function]
        let marks  = program.marksOf(info.target)
        let module = moduleOf(program, info.unit)
        let place  = places.placeOf(lock)
        // The last field named there is the one that the code gives.
        for i in reversed(marks.fields.count)
        {
            let field = ref marks.fields[i]
            if (isLock(program, field.type) or isOnce(program, field.type)) and (field.address == lock and field.offset == 0 or places.placeOf(field.address).at(field.offset).isSame(place))
            {
                let owner  = program.types.kindOf(field.owner) == .Struct ? program.types.structOf(field.owner).symbol : 0_u32
                let holder = owner == 0 ? module : moduleOf(program, program.symbols[owner].unit)
                return .levels.levelOf(program, field.uses, holder)
            }
        }

        // A global that is the lock itself: the first field of one has its place, and its own level.
        if place.root == .Global
        {
            let known = .globalAt(place.offset)
            if known and known.offset == place.offset
            {
                let symbol = ref program.symbols[known.symbol]
                return .levels.levelOf(program, symbol.attributes.uses, moduleOf(program, symbol.unit))
            }
        }

        // A variable of the function that its tasks share.
        for ref mark in marks.strict where mark.kind == .Level and places.placeOf(mark.first).at(mark.position).isSame(place)
        {
            return .levels.levelOf(program, mark.what, module)
        }

        return .levels.bottomOf(module)
    }
}

private impl ThreadEffects
{
    // Finds what the end of each `Own` runs: its code only has the address of this.
    mtd readOwners(program: *Program)
    {
        for i in cast(u32, program.functions.count)
        {
            let info = deref ref program.functions[i]
            if not isEndOfOwn(program, ref info)
            {
                continue
            }

            // Its first field shows the object.
            let layout = deref program.types.structOf(info.receiver)
            let end    = endOf(program, program.types.get(program.types.fields[layout.firstField].type).element)
            .owners.add(i, cast(u32, .ends.count) + 1)
            for type in end.types
            {
                .ends.add(program.symbols[hookOf(program, type, .Drop)].index)
            }

            .ends.add(NoValue)
        }
    }

    // Finds what the end of the types that the clauses `drops` name runs.
    //
    // A generic function does not know it, so that what it says of its locks leaves it out, and each caller adds it for the real type.
    mtd findDrops(program: *Program)->Array!{FunctionDrop}
    {
        var result: Array!{FunctionDrop}
        for i in cast(u32, program.functions.count)
        {
            var first = 0_u32
            for number in program.functions[i].firstClause until program.functions[i].firstClause + program.functions[i].clauseCount
            {
                if program.clauses[number].kind != .Drops
                {
                    continue
                }

                let next = .dropOf(program, program.types.plainOf(program.clausePlaces[program.clauses[number].firstPlace].type))
                if first == 0 or next == 0 or first == next
                {
                    first = first == 0 ? next : first
                    continue
                }

                // One list has them all.
                let start = cast(u32, .ends.count)
                for from in [first, next]
                {
                    var at = from - 1
                    while .ends[at] != NoValue
                    {
                        .ends.add(deref ref .ends[at])
                        at += 1
                    }
                }

                .ends.add(NoValue)
                first = start + 1
            }

            if first != 0
            {
                result.add({i, first})
            }
        }

        return result
    }

    // Returns the first of the `ends` of a type, plus one, or zero when its end runs nothing.
    mtd dropOf(program: *Program, type: TypeId)->u32
    {
        let known = .dropped.tryFind(type)
        if known != null
        {
            return known.value
        }

        let end   = endOf(program, type)
        let first = end.types.isEmpty() ? 0_u32 : cast(u32, .ends.count) + 1
        for item in end.types
        {
            .ends.add(program.symbols[hookOf(program, item, .Drop)].index)
        }

        if first != 0
        {
            .ends.add(NoValue)
        }

        .dropped.add(type, first)
        return first
    }

    // Finds the functions that take over a value whose end takes a lock or waits, in an owner that only knows the end of its start.
    mtd findMuted(program: *const Program, signatures: *const StrictSignatures)
    {
        for ref start in signatures.heldStarts()
        {
            let given = .effectOfDrop(program, .dropped[start.given])
            let known = .effectOfDrop(program, .dropped[start.known])

            // The owner releases its memory anyway.
            if not .levels.isWithin(given.level, .levels.lowest(known.level, .levels.bottomOf(RuntimeModule))) or given.waits and not known.waits
            {
                .muted[start.function] = start.given
            }
        }
    }

    // Returns what the end of a type does. `first` is what `dropOf` gave.
    mtd effectOfDrop(program: *const Program, first: u32)->ThreadEffect
    {
        var result: ThreadEffect
        var at = first
        while at != 0 and .ends[at - 1] != NoValue
        {
            .search(program, .ends[at - 1])
            result = .both(result, .of(program, .ends[at - 1]))
            at     += 1
        }

        return result
    }

    // Returns whether a function is a part of the end of a type that the clauses of another one drop.
    mtd const isDrop(program: *const Program, function, callee: u32)->bool
    {
        let info = ref program.functions[callee]
        if info.kind == .Hook
        {
            if info.hook != .Drop
            {
                return false
            }

            let owner = ref program.functions[function]
            for i in owner.firstClause until owner.firstClause + owner.clauseCount where program.clauses[i].kind == .Drops
            {
                if program.types.plainOf(program.clausePlaces[program.clauses[i].firstPlace].type) == info.receiver
                {
                    return true
                }
            }

            return false
        }

        var at = .items[function].firstDrop
        while at != 0 and .ends[at - 1] != NoValue
        {
            if .ends[at - 1] == callee
            {
                return true
            }

            at += 1
        }

        return false
    }

    // Returns the first function that the end of what a call drops runs and whose effect is not known yet, or `NoValue`.
    mtd unknownDrop(program: *const Program, function: u32)->u32
    {
        var at = .items[function].firstDrop
        while at != 0 and .ends[at - 1] != NoValue
        {
            let callee = .ends[at - 1]
            if .items[callee].state == .Unknown and not .isSaid(program, callee)
            {
                return callee
            }

            at += 1
        }

        return NoValue
    }

    // Returns what a function does without the end of the types that it says to drop. `isSaid` tells that its clauses say it.
    mtd const ofItself(program: *const Program, function: u32, isSaid: *bool)->ThreadEffect
    {
        let item = ref .items[function]
        if item.clauses != .Unread
        {
            deref isSaid = item.clauses == .Said
            return item.clauses == .Said ? item.stated : item.effect
        }

        var effect: ThreadEffect
        deref isSaid = .isStated(program, function, ref effect)
        return deref isSaid ? effect : item.effect
    }

    // Returns what two calls do together.
    mtd const both(first, second: ThreadEffect)->ThreadEffect
    {
        return {
            level: .levels.lowest(first.level, second.level),
            waits: first.waits or second.waits,
            floor: .levels.lowest(first.floor, second.floor),
            runs: first.runs or second.runs}
    }

    // Finds what the end and the copy of each error that the functions give run.
    mtd readErrors(program: *Program, functions: *const Array!{u32})
    {
        .firstError = cast(u32, .ends.count)
        for function in functions
        {
            for ref mark in program.marksOf(program.functions[function].target).leaves
            {
                let type = mark.type
                if mark.isBoxed or
                   .errors.contains(type) or
                   lifetimeOf(program, type) & (.Drop | .PostCopy) == .Zero
                {
                    continue
                }

                .errors.add(type, cast(u32, .ends.count))
                for item in endOf(program, type).types
                {
                    .ends.add(program.symbols[hookOf(program, item, .Drop)].index)
                }

                // The runtime copies an error that keeps its name, and calls what its copy runs through its description.
                let copied = program.hooks.tryFind(cast(u64, type) << 8 | cast(u8, LifetimeFlags.PostCopy))
                let own    = program.types.kindOf(type) == .Struct ? hookOf(program, type, .PostCopy) : 0_u32
                if copied != null
                {
                    .ends.add(copied.value)
                }
                else if own != 0
                {
                    .ends.add(program.symbols[own].index)
                }

                .ends.add(NoValue)
            }
        }
    }

    // Reads what the signature of a function says that it leaves to tasks.
    mtd readLendClauses(program: *const Program, function: u32, info: *const FunctionInfo)
    {
        let item = .items.opIndexPtr(function)
        item.firstLend = cast(u32, .lent.count)
        for i in info.firstClause until info.firstClause + info.clauseCount where program.clauses[i].kind == .Lends
        {
            let clause = ref program.clauses[i]
            if clause.subject.root != .Param
            {
                continue
            }

            let type  = program.params[info.firstParam + clause.subject.index].type
            let group = clause.placeCount != 0 and program.clausePlaces[clause.firstPlace].root == .Param
                        ? program.clausePlaces[clause.firstPlace].index
                        : NoValue
            let isShared = TypeTable.isAddress(program.types.kindOf(type)) and .isShareable(program, program.types.get(type).element)
            .lent.add({clause.subject.index, group, canWrite(program, type), isShared, group == NoValue and isClosureParam(program, type)})
        }

        item.lendCount   = cast(u32, .lent.count) - item.firstLend
        item.statedLends = item.lendCount
    }

    // Finds what the body of a function does, after those that it leads to.
    //
    // Functions that call each other share what one of them does. The private ones of a strict source cannot: one of them must
    // have its clauses.
    mtd search(program: *const Program, first: u32)
    {
        if .items[first].state != .Unknown
        {
            return
        }

        .steps.clear()
        .opened.clear()
        .open(program, first)
        while not .steps.isEmpty()
        {
            let step = .steps.backPtr()
            let next = step.at == Swag.U32.Max ? NoValue : .nextCall(program, step)
            if next != NoValue
            {
                .open(program, next)
                continue
            }

            // Its last call is known.
            let done = step.function
            .steps.removeBack()
            .close(program, done)
            if not .steps.isEmpty()
            {
                .join(program, .steps.back().function, done)
            }
        }
    }

    // Returns whether the clauses of a function say what it does, and reads them once.
    mtd isSaid(program: *const Program, function: u32)->bool
    {
        let item = .items.opIndexPtr(function)
        if item.clauses == .Unread
        {
            item.clauses = .isStated(program, function, ref item.stated) ? .Said : .Silent
        }

        return item.clauses == .Said
    }

    // Finds the executor of a closure that only runs during a call of the function that makes it, or zero.
    mtd const executorAround(body: u32)->SymbolId
    {
        var index = body
        while .items[index].executor == 0
        {
            let use = .closures.useOf(index)
            if use == null
            {
                return 0
            }

            index = use.function
        }

        return .items[index].executor
    }

    // Notes the instructions of a function that matter, see [[sitesOf]].
    mtd readSites(program: *const Program, function: u32, code: *const IrFunction)
    {
        let item     = .items.opIndexPtr(function)
        let isStrict = program.units[program.functions[function].unit].isStrict
        item.firstSite = cast(u32, .sites.count)
        item.isRead    = true
        for ref inst, i in code.code
        {
            var isSite = false
            switch inst.op
            {
            case .Call:
                let callee = program.owners[inst.a]
                let call   = .items[callee].call
                let isOnce = call == .None and not .closures.hasCallback(callee) and not .runsByMany(callee)
                isSite            = call != .Test and (not isOnce or .readers[callee] != function + 1)
                .readers[callee]  = function + 1
                item.locks        = item.locks or call == .Lock or call == .LockShared
                item.readsAtomic  = item.readsAtomic or .items[callee].atomic == .Read
                item.writesAtomic = item.writesAtomic or .items[callee].atomic == .Write

            case .CallIndirect:
                isSite = true

            case .FuncAddress:
                isSite = isStrict

            case .GlobalAddress where not isStrict:
                item.namesGlobal = item.namesGlobal or inst.detail != 1

            case .GlobalAddress:
                item.namesGlobal = item.namesGlobal or inst.detail != 1
                let known    = program.relocationAt(inst.imm)
                let variable = .watches and inst.detail != 1 ? .globalAt(inst.imm) : null
                isSite = known != null and known.isFunction or variable != null and variable.isWatched

            default:
                break
            }

            if isSite
            {
                .sites.add(cast(u32, i))
            }
        }

        item.siteCount = cast(u32, .sites.count) - item.firstSite
    }

    // Finds the closures that a call lets several tasks run.
    mtd readMany(program: *const Program, function: u32, code: *const IrFunction, inst: *const IrInst)
    {
        let callee = program.owners[inst.a]
        let info   = ref program.functions[callee]
        for ref lend in .statedLendsOf(callee) where lend.isMany
        {
            let places = .placesOf(program, function, code)
            let body   = .closureAt(program, places, places.placeOf(code.arguments[inst.b + argumentOf(program, info, lend.param)]))
            if body != NoValue
            {
                .items[body].isRunByMany = true
            }
        }
    }

    // Finds what the body of a loop captured of the closures that its function receives, when several tasks can run these.
    mtd readManyCaptures(program: *const Program, function: u32, code: *const IrFunction, inst: *const IrInst, body: u32)
        where ends .many
    {
        let places  = .placesOf(program, function, code)
        let info    = ref program.functions[program.owners[inst.a]]
        let started = ref program.functions[body]
        var closure: ThreadPlace
        for i in info.paramCount where isClosureParam(program, program.params[info.firstParam + i].type)
        {
            closure = places.placeOf(code.arguments[inst.b + argumentOf(program, info, i)])
            break
        }

        for i in started.captureCount where closure.root == .Slot
        {
            let offset  = program.closureCaptures[started.firstCapture + i].offset
            let place   = closure.at(#sizeof(u64) + offset)
            var isKnown = false
            var isRight = true
            for ref write in code.code where write.op == .Store or write.op == .MemCopy
            {
                let target = places.placeOf(write.a).at(write.op == .Store ? write.imm : 0)
                if target.root != .Slot or
                   target.index != place.index or
                   target.offset > place.offset or
                   target.offset + (write.op == .Store ? 1 : write.imm) <= place.offset
                {
                    continue
                }

                let from  = places.placeOf(write.b).at(place.offset - target.offset)
                let param = from.root == .Value and from.offset == 0 ? paramAt(program, ref program.functions[function], from.index) : NoValue
                isKnown = true
                isRight = isRight and param != NoValue and .saysMany(function, param)
            }

            if isKnown and isRight
            {
                .many.add({body, offset})
            }
        }
    }

    mtd open(program: *const Program, function: u32)
    {
        let item = .items.opIndexPtr(function)
        item.state = .Open
        item.order = cast(u32, .opened.count)
        item.low   = item.order
        .opened.add(function)
        .steps.add({function: function})

        // Those of the system take no lock. The code of the other ones is not here because nothing calls them.
        let info    = ref program.functions[function]
        let isOwner = .owners.contains(function)
        if info.target >= program.module.functions.count or info.bodyState == .Failed
        {
            if isOwner
            {
                return
            }

            .steps.backPtr().at = Swag.U32.Max
            item.level = info.kind == .Normal and program.rareOf(ref info.attributes).foreign == 0 ? AnyLevel : item.level
            return
        }

        // What the end of an `Own` does is known without its code.
        let code = ref program.module.functions[info.target]
        .readSites(program, function, code)
        if not isOwner
        {
            .readTasks(program, function, code)
        }
    }

    // Returns what the addresses of a function show.
    mtd placesOf(program: *const Program, function: u32, code: *const IrFunction)->*const ThreadPlaces
        where result from .places
    {
        if .readCode != code
        {
            .readCode = code
            .places.readClosure(program, code, ref program.functions[function], .testCalls())
        }

        return ref .places
    }

    // Finds the bodies that a function starts in tasks.
    mtd readTasks(program: *const Program, function: u32, code: *const IrFunction)
    {
        let item = .items.opIndexPtr(function)
        item.firstTask = cast(u32, .tasks.count)
        for i in item.siteCount
        {
            let inst = code.code.opIndexPtr(.sites[item.firstSite + i])
            let call = inst.op == .Call ? .items[program.owners[inst.a]].call : ThreadCall.None
            if inst.op == .Call and call == .None
            {
                .readMany(program, function, code, inst)
            }

            if call == .Start or call == .WaitUntil
            {
                let body = .bodyStarted(program, code, .placesOf(program, function, code), inst)
                item.isOpen = item.isOpen or body == NoValue
                if call == .Start
                {
                    .readSubmitted(program, function, code, inst, body)
                }

                if body != NoValue and call == .WaitUntil
                {
                    .readWaited(program, function, code, inst, body)
                }
                else if body != NoValue and program.functions[program.owners[inst.a]].receiver == Native.Invalid
                {
                    .items[body].isTurn = true
                    if .runsByMany(function)
                    {
                        .readManyCaptures(program, function, code, inst, body)
                    }
                }

                // The task ends what its closure owns.
                for task in [body, call == .Start ? .releaseStarted(program, code, .placesOf(program, function, code), inst) : NoValue]
                {
                    if task != NoValue and not Slice.contains(rangeOf(ref .tasks, item.firstTask, .tasks.count - item.firstTask), task)
                    {
                        .tasks.add(task)
                    }
                }
            }
        }

        item.taskCount = cast(u32, .tasks.count) - item.firstTask
    }

    // Notes the executor that a call gives a task to.
    mtd readSubmitted(program: *const Program, function: u32, code: *const IrFunction, inst: *const IrInst, body: u32)
    {
        let places = .placesOf(program, function, code)
        let info   = ref program.functions[program.owners[inst.a]]
        let item   = .items.opIndexPtr(function)
        for i in info.paramCount
        {
            let type   = program.types.get(program.params[info.firstParam + i].type)
            let value  = places.argumentOf(inst, argumentOf(program, info, i))
            var number = 0_u64
            if type.kind != .Pointer or
               not isExecutor(program, type.element) or
               places.isConstant(value, ref number)
            {
                continue
            }

            let place = places.placeOf(value)
            let level = .levelOfExecutor(program, function, place)
            item.submitted = .levels.lowest(item.submitted, level)

            // Only a function that this call alone can run is known to run there.
            let known   = place.root == .Global ? .globalAt(place.offset) : null
            let closure = places.placeOf(places.argumentOf(inst, 1))
            if known and
               level != AnyLevel and
               body != NoValue and
               program.functions[body].isLambda and
               isOnlyGiven(code, places, closure, inst, .testCalls())
            {
                .items[body].executor = known.symbol
            }
        }
    }

    // Finds the executor that a function without a clause runs on: the one of what it calls and of what it reaches.
    mtd inferExecutor(program: *const Program, function: u32)
    {
        let item = .items.opIndexPtr(function)
        let info = ref program.functions[function]
        if item.executor != 0 or
           info.isLambda or
           info.kind != .Normal and
           info.kind != .Hook or
           info.target >= program.module.functions.count or
           not program.units[info.unit].isStrict or
           .mustSay(program, function)
        {
            return
        }

        item.executor = .executorIn(program, function)
    }

    // Returns the executor of what the code of a function uses, with the closures that only run during its calls, or zero.
    mtd const executorIn(program: *const Program, function: u32)->SymbolId
    {
        let target = program.functions[function].target
        for ref mark in program.marksOf(target).fields
        {
            let bound = .executors.boundOf(program, mark.uses)
            if bound != 0
            {
                return bound
            }
        }

        let code = ref program.module.functions[target]
        for ref inst in code.code
        {
            var result: SymbolId
            if inst.op == .Call
            {
                result = .items[program.owners[inst.a]].executor
            }
            else if inst.op == .GlobalAddress and inst.detail != 1
            {
                let known = .globalAt(inst.imm)
                result = known == null ? 0_u32 : .executors.boundOf(program, program.symbols[known.symbol].attributes.uses)
            }

            if result != 0
            {
                return result
            }
        }

        for ref use in .closures.madeIn(function)
        {
            let result = .items[use.body].executor != 0 ? 0_u32 : .executorIn(program, use.body)
            if result != 0
            {
                return result
            }
        }

        return 0
    }

    // Notes the lock that the condition of a wait runs under, when nothing else can call this condition.
    mtd readWaited(program: *const Program, function: u32, code: *const IrFunction, inst: *const IrInst, body: u32)
    {
        let places  = .placesOf(program, function, code)
        let info    = ref program.functions[body]
        let closure = places.placeOf(places.argumentOf(inst, 1))
        if not info.isLambda or not isOnlyGiven(code, places, closure, inst, .testCalls())
        {
            return
        }

        let value = places.argumentOf(inst, 0)
        let lock  = places.placeOf(value)
        let level = .levelOfLock(program, function, places, value)
        if lock.root == .Global
        {
            .waited.add({body, lock, level})
            return
        }

        .waited.add({body, placeInClosure(program, info, places, closure, lock), level})
    }

    // Goes on in the body of a function until a call whose effect is not known yet, which it returns, or `NoValue`.
    mtd nextCall(program: *const Program, step: *EffectStep)->u32
    {
        let item = .items.opIndexPtr(step.function)
        if let owner = .owners.tryFind(step.function)
        {
            // It releases its memory after what its object does.
            item.level = .levels.lowest(item.level, .levels.bottomOf(RuntimeModule))
            while .ends[owner.value - 1 + step.at] != NoValue
            {
                let callee = .ends[owner.value - 1 + step.at]
                if .items[callee].state == .Unknown and not .isSaid(program, callee)
                {
                    return callee
                }

                .join(program, step.function, callee)

                step.at += 1
            }

            return NoValue
        }

        let code = ref program.module.functions[program.functions[step.function].target]
        while step.at < item.siteCount
        {
            let at   = .sites[item.firstSite + step.at]
            let inst = code.code.opIndexPtr(at)
            step.at += 1
            if inst.op == .CallIndirect
            {
                let param = .hasCallback(step.function) ? .callbackCalled(program, step.function, .placesOf(program, step.function, code), inst) : NoValue
                if param != NoValue
                {
                    item.callbacks |= 1_u64 << param
                    continue
                }

                let effect = .ofIndirect(program, step.function, at)
                item.level = .levels.lowest(item.level, effect.level)
                item.runs  = item.runs or effect.runs
            }

            if inst.op != .Call
            {
                continue
            }

            let callee = program.owners[inst.a]
            switch .items[callee].call
            {
            case .Lock, .LockShared where .isOwnLock(program, step.function, code, inst):
                break

            case .Lock, .LockShared, .LockTwo:
                item.level = .levels.lowest(item.level, .levelTaken(program, step.function, code, inst))

            case .TryLock, .Unlock, .UnlockTwo, .Stop, .Test:
                break

            case .Request:
                item.level = .levels.lowest(item.level, .levels.bottomOf(RuntimeModule))

            case .Release:
                let ended = .releaseOf(program, .placesOf(program, step.function, code), code.arguments[inst.b])
                if ended == NoValue
                {
                    item.level = AnyLevel
                    item.runs  = true
                    break
                }

                if .items[ended].state == .Unknown
                {
                    step.at -= 1
                    return ended
                }

                .join(program, step.function, ended)

            case .Help:
                item.level = AnyLevel
                item.waits = true
                item.runs  = true

            case .WaitLimited:
                item.waits = true

            case .Wait, .Gather, .Meet:
                item.waits = true
                item.floor = AnyLevel

            case .Close:
                item.waits = true
                item.runs  = true
                item.floor = .levels.lowest(item.floor, .levelOfExecutor(program, step.function, .placesOf(program, step.function, code).placeOf(code.arguments[inst.b])))

            case .Start, .Join, .WaitUntil:
                let last = item.firstTask + item.taskCount
                for i in item.firstTask until last where .items[.tasks[i]].state == .Unknown
                {
                    // Its effect comes first, then this call again.
                    step.at -= 1
                    return .tasks[i]
                }

                for i in item.firstTask until last
                {
                    .join(program, step.function, .tasks[i])
                }

                let effect = .ofTasks(program, step.function, .placesOf(program, step.function, code), inst)
                item.level = .levels.lowest(item.level, effect.level)
                item.runs  = item.runs or .items[callee].call != .WaitUntil
                item.waits = item.waits or effect.waits or .items[callee].call == .WaitUntil
                item.floor = .levels.lowest(item.floor, effect.floor)

            case .Once, .None:
                if .items[callee].call == .Once and not .isOwnLock(program, step.function, code, inst)
                {
                    item.level = .levels.lowest(item.level, .levelTaken(program, step.function, code, inst))
                }

                if .items[callee].state == .Unknown and not .isSaid(program, callee)
                {
                    // Its effect comes first, then this call again.
                    step.at -= 1
                    return callee
                }

                let end = .unknownDrop(program, callee)
                if end != NoValue
                {
                    step.at -= 1
                    return end
                }

                .join(program, step.function, callee)
                let body = .joinCallbacks(program, step.function, callee, code, inst)
                if body != NoValue
                {
                    step.at -= 1
                    return body
                }
            }
        }

        return NoValue
    }

    // Adds to a function what the closures that it gives do. Returns the first one whose effect is not known yet, or `NoValue`.
    mtd joinCallbacks(program: *const Program, function, callee: u32, code: *const IrFunction, inst: *const IrInst)->u32
    {
        if not .hasCallback(callee)
        {
            return NoValue
        }

        let item = .items.opIndexPtr(function)
        let info = ref program.functions[callee]
        if .items[callee].state == .Open and callee != function
        {
            // It is not known yet which ones it runs.
            item.level = AnyLevel
            item.runs  = true
            return NoValue
        }

        for i in Math.min(info.paramCount, 64) where .closures.runsDuringCall(callee, i)
        {
            let places = .placesOf(program, function, code)
            let place  = places.placeOf(places.argumentOf(inst, argumentOf(program, info, i)))
            let param  = .callbackAt(program, function, place)
            if param != NoValue
            {
                item.callbacks |= callee == function and param == i ? 0_u64 : 1_u64 << param
                continue
            }

            let body = .closureAt(program, places, place)
            if body == NoValue
            {
                item.level = AnyLevel
                item.runs  = true
                continue
            }

            if .items[body].state == .Unknown
            {
                return body
            }

            .join(program, function, body)
        }

        return NoValue
    }

    // Adds to a function what one that it calls does.
    mtd join(program: *const Program, function, callee: u32)
    {
        let item = .items.opIndexPtr(function)
        if item.firstDrop != 0 and .isDrop(program, function, callee)
        {
            item.endsThem = true
            return
        }

        let isSaid = .isSaid(program, callee)
        let other  = ref .items[callee]
        if other.firstDrop != 0 and (isSaid or other.endsThem) and callee != function
        {
            // It is only its own end, or one of those that come with it.
            var at = other.firstDrop - 1
            while .ends[at] != NoValue
            {
                if .ends[at] != callee
                {
                    .joinDrop(program, function, .ends[at])
                }

                at += 1
            }
        }

        var effect = isSaid ? other.stated : other.effect
        if not isSaid
        {
            if other.state == .Open
            {
                item.low      = Math.min(item.low, other.low)
                item.isCircle = true
                effect.level  = program.units[program.functions[callee].unit].isStrict ? AnyLevel : effect.level
                effect.floor  = AnyLevel
                effect.runs   = effect.runs or effect.level == AnyLevel
            }
        }

        item.level = .levels.lowest(item.level, effect.level)
        item.waits = item.waits or effect.waits
        item.runs  = item.runs or effect.runs
        item.floor = effect.waits ? .levels.lowest(item.floor, effect.floor) : item.floor
    }

    // Adds to a function what the end of a value does. The list of these ends has all that each one leads to.
    mtd joinDrop(program: *const Program, function, callee: u32)
    {
        let item = .items.opIndexPtr(function)
        if item.firstDrop != 0 and .isDrop(program, function, callee)
        {
            item.endsThem = true
            return
        }

        var isSaid = .isSaid(program, callee)
        let effect = .ofItself(program, callee, ref isSaid)
        if not isSaid and .items[callee].state == .Open
        {
            item.low      = Math.min(item.low, .items[callee].low)
            item.isCircle = true
        }

        item.effect = .both(item.effect, effect)
    }

    // Ends the search of a function, and of those that wait for it.
    mtd close(program: *const Program, function: u32)
    {
        let item = deref ref .items[function]
        if item.low != item.order
        {
            // One that it leads to is still open, and gives them all their effect.
            return
        }

        // What the first one leaves out is only for its own callers.
        let isOne = .opened.back() == function
        let whole = isOne ? item.effect : .of(program, function)
        .items[function].isAlone = isOne and not item.isCircle
        for
        {
            let last  = .opened.popBack()
            let known = .items.opIndexPtr(last)
            known.effect = .both(known.effect, whole)
            known.state  = .Done

            // Nothing tells where the others of a circle have a parameter, nor whether a source that is not strict runs it under its lock.
            let isLocked = not .levels.isWithin(known.level, .levels.bottomOf(RuntimeModule))
            if known.callbacks != 0 and (not isOne or isLocked and not program.units[program.functions[last].unit].isStrict)
            {
                known.level = AnyLevel
                known.runs  = true
            }

            .closed.add(last)
            if last == function
            {
                return
            }
        }
    }

    // Returns whether a call takes the lock of a variable that no task ever has, once this is known.
    mtd isOwnLock(program: *const Program, function: u32, code: *const IrFunction, inst: *const IrInst)->bool
    {
        let checker = .ownedBy
        if checker == null
        {
            return false
        }

        let place = .placesOf(program, function, code).placeOf(code.arguments[inst.b])
        return place.root == .Slot and not checker.isEverLent(place.index)
    }

    // Returns the level that a call of `lock` takes.
    mtd levelTaken(program: *const Program, function: u32, code: *const IrFunction, inst: *const IrInst)->u32
    {
        let info = ref program.functions[function]
        if not program.units[info.unit].isStrict
        {
            // Its lock can have a level that a strict source counts on. What is not known is below all of them.
            let module = moduleOf(program, info.unit)
            let bottom = .levels.bottomOf(module)
            if not .levels.hasNames(module)
            {
                return bottom
            }

            let level = .levelOfLock(program, function, .placesOf(program, function, code), code.arguments[inst.b])
            return .levels.isNamed(level) ? level : bottom
        }

        let places = .placesOf(program, function, code)
        return .levelOfLock(program, function, places, code.arguments[inst.b])
    }
}

// Returns the address of the closure that a call starts in a task, or `NoValue`.
private func closureStarted(program: *const Program, code: *const IrFunction, inst: *const IrInst)->IrValue
{
    // The body is the first closure among the parameters.
    let info = ref program.functions[program.owners[inst.a]]
    for i in info.paramCount where isClosureParam(program, program.params[info.firstParam + i].type)
    {
        return code.arguments[inst.b + argumentOf(program, info, i)]
    }

    return NoValue
}

// Returns whether a function is the one of the runtime that a program calls `Swag.name`.
func isRuntimeFunction(program: *const Program, info: *const FunctionInfo, name: string)->bool
{
    return info.symbol != 0 and
           info.receiver == Native.Invalid and
           moduleOf(program, info.unit) == RuntimeModule and
           program.names.get(program.symbols[info.symbol].name) == name
}

// Returns whether code outside of the source of a function can call it by its name.
//
// What the end of a value runs is found with its type, so that no caller reads its signature.
func isExported(program: *const Program, info: *const FunctionInfo)->bool
{
    if info.kind != .Normal or
       info.isLambda or
       info.symbol == 0 or
       isLifetimeName(program.names.get(program.symbols[info.symbol].name))
    {
        return false
    }

    var at = info.symbol
    while at != 0
    {
        // An instance of a generic function has a block of its own.
        let symbol     = ref program.symbols[at]
        let isInstance = symbol.kind == .Block and symbol.index != 0
        if symbol.isPrivate or symbol.kind == .Block and not isInstance
        {
            return false
        }

        at = symbol.parent
    }

    return true
}

// Returns the name of a struct of the runtime, or an empty one for any other type.
func runtimeName(program: *const Program, type: TypeId)->string
{
    if program.types.kindOf(type) != .Struct
    {
        return ""
    }

    let symbol = ref program.symbols[program.types.structOf(type).symbol]
    return program.names.get(program.symbols[symbol.parent].name) == "Swag" ? program.names.get(symbol.name) : ""
}

// Returns whether a type is a lock of the runtime.
func isLock(program: *const Program, type: TypeId)->bool
{
    let name = runtimeName(program, type)
    return name == "Mutex" or name == "RWLock"
}

// Returns whether a name is the one of a type of the runtime that every task can use at the same time.
func isSharedName(name: string)->bool => Slice.contains(SharedTypes, name)

// Returns whether a type is a `Swag.Once`, which starts with its lock.
private func isOnce(program: *const Program, type: TypeId)->bool
{
    if program.types.kindOf(type) != .Struct
    {
        return false
    }

    let symbol = ref program.symbols[program.types.structOf(type).symbol]
    return program.names.get(symbol.name) == "Once" and moduleOf(program, symbol.unit) == RuntimeModule
}

// Returns whether a parameter receives a closure, which can own what it captured.
func isClosureParam(program: *const Program, type: TypeId)->bool
    where never writes
{
    return program.types.kindOf(type) == .Closure or isMovedFunc(program, type)
}

// Returns whether a call is all that uses a closure, once it is made.
private func isOnlyGiven(code: *const IrFunction, places: *const ThreadPlaces, closure: ThreadPlace, call: *const IrInst, tests: [..] const u32)->bool
{
    var made = 0_u32
    for ref inst in code.code where inst != call
    {
        switch inst.op
        {
        case .Call where Slice.contains(tests, inst.a):
            break

        case .Call, .CallHost, .CallIndirect:
            for i in cast(u32, inst.imm) where isIn(places.placeOf(code.arguments[inst.b + i]), closure)
            {
                return false
            }

        case .GlobalAddress where isIn({.Global, 0, inst.imm}, closure):
            made += 1

        case .Load where isIn(places.placeOf(inst.a), closure):
            return false

        case .MemCopy, .Store where isIn(places.placeOf(inst.b), closure):
            return false

        default:
            break
        }
    }

    return made <= 1
}

// Returns whether a place is in a closure, which has the address of its code and what it captured.
private func isIn(place, closure: ThreadPlace)->bool
{
    const ClosureSize = 72_u64
    return place.root == closure.root and
           place.index == closure.index and
           place.offset - #wrap closure.offset < ClosureSize
}

// Returns the function whose address is in the data of the program, or `NoValue`.
private func functionIn(program: *const Program, offset: u64)->u32
{
    let known = program.relocationAt(offset)
    return known == null or not known.isFunction ? NoValue : cast(u32, known.target)
}

// The types of the runtime that every task can use at the same time.
private const SharedTypes = ["AtomicValue", "AtomicFlag", "Mutex", "RWLock", "Condition", "Semaphore", "Barrier", "Once", "Executor"]

// The end of an error only gives back memory here: what its value runs is judged where a function fails, by `checkErrors`.
private const CallNames: [..] const struct {type: string, name: string, call: ThreadCall} = [
    {"Mutex",     "lock",                    .Lock},
    {"Mutex",     "unlock",                  .Unlock},
    {"Mutex",     "waitUntil",               .WaitUntil},
    {"Mutex",     "tryLock",                 .TryLock},
    {"RWLock",    "lock",                    .Lock},
    {"RWLock",    "unlock",                  .Unlock},
    {"RWLock",    "tryLock",                 .TryLock},
    {"RWLock",    "lockShared",              .LockShared},
    {"RWLock",    "unlockShared",            .Unlock},
    {"RWLock",    "tryLockShared",           .TryLock},
    {"",          "lockTwo",                 .LockTwo},
    {"",          "unlockTwo",               .UnlockTwo},
    {"Condition", "wait",                    .Wait},
    {"Condition", "waitFor",                 .WaitLimited},
    {"Semaphore", "acquire",                 .Wait},
    {"Barrier",   "arrive",                  .Gather},
    {"Promised",  "wait",                    .Meet},
    {"Sender",    "send",                    .Meet},
    {"Receiver",  "receive",                 .Meet},
    {"TaskGroup", "spawn",                   .Start},
    {"TaskGroup", "join",                    .Join},
    {"TaskGroup", "wait",                    .Join},
    {"TaskGroup", "opDrop",                  .Join},
    {"Task",      "submit",                  .Start},
    {"Task",      "wait",                    .Join},
    {"Task",      "take",                    .Join},
    {"Task",      "opDrop",                  .Join},
    {"Work",      "submit",                  .Start},
    {"Work",      "wait",                    .Join},
    {"Work",      "opDrop",                  .Join},
    {"Executor",  "close",                   .Close},
    {"Executor",  "opDrop",                  .Close},
    {"",          "__parallelRange",         .Start},
    {"",          "__parallelRangeFallible", .Start},
    {"",          "parallelRange",           .Start},
    {"Error",     "opDrop",                  .Request},
    {"",          "keepError",               .Request},
    {"",          "dropError",               .Request},
    {"MovedFunc", "opDrop",                  .Release},
    {"Once",      "get",                     .Once},
    {"",          "__openBorrow",            .Test},
    {"",          "__guardWrite",            .Test},
    {"",          "__guardRange",            .Test},
    {"",          "__holdValue",             .Test},
    {"",          "__leaveHeld",             .Test},
    {"",          "helpUntil",               .Help},
    {"",          "__failWith",              .Stop},
    {"",          "__indexPanic",            .Stop},
    {"",          "__sliceBoundsPanic",      .Stop},
    {"",          "__loopCountPanic",        .Stop},
    {"",          "__stopWithError",         .Stop},
    {"",          "__messagePlace",          .Test},
    {"",          "__messageBlock",          .Test},
    {"",          "__closeMessages",         .Test}]

// Returns whether a function is the `opDrop` of `Core.Own`.
private func isEndOfOwn(program: *const Program, info: *const FunctionInfo)->bool
{
    if info.symbol == 0 or
       program.types.kindOf(info.receiver) != .Struct or
       program.names.get(program.symbols[info.symbol].name) != "opDrop"
    {
        return false
    }

    let holder = ref program.symbols[program.types.structOf(info.receiver).symbol]
    return program.names.get(holder.name) == "Own" and
           program.names.get(program.symbols[spaceOf(program, holder)].name) == "Core" and
           program.types.structOf(info.receiver).fieldCount != 0
}

// Returns whether a method without a body is one of `Swag.IAllocator`.
func isOfAllocator(program: *const Program, function: u32)->bool
{
    let info = ref program.functions[function]
    if moduleOf(program, info.unit) != RuntimeModule
    {
        return false
    }

    var at = info.symbol
    while at != 0
    {
        if program.names.get(program.symbols[at].name) == "IAllocator"
        {
            return true
        }

        at = program.symbols[at].parent
    }

    return false
}

// Returns the name of the struct that a function is a method of, or an empty text.
private func nameOfReceiver(program: *const Program, function: u32)->string
{
    let type = program.functions[function].receiver
    return program.types.kindOf(type) == .Struct ? program.names.get(program.symbols[program.types.structOf(type).symbol].name) : ""
}

// Returns what a function of the runtime does with an atomic value, by its name.
private func atomicUseOf(program: *const Program, info: *const FunctionInfo)->AtomicUse
{
    if info.symbol == 0 or program.types.kindOf(info.receiver) != .Struct
    {
        return .None
    }

    let name    = program.names.get(program.symbols[info.symbol].name)
    let isRead  = Utf8.startsWith(name, "load")
    let isWrite = Utf8.startsWith(name, "store")
    if not isRead and not isWrite or program.names.get(program.symbols[program.types.structOf(info.receiver).symbol].name) != "AtomicValue"
    {
        return .None
    }

    return isRead ? .Read : .Write
}

// Returns what a function of the runtime does, by its name.
private func callNamed(program: *const Program, info: *const FunctionInfo)->ThreadCall
{
    let isDrop = info.kind == .Hook and info.hook & .Drop != .Zero
    let holder = program.types.kindOf(info.receiver) == .Struct ? program.types.structOf(info.receiver).symbol : 0_u32
    if info.symbol == 0 and not isDrop or moduleOf(program, holder == 0 ? info.unit : program.symbols[holder].unit) != RuntimeModule
    {
        return .None
    }

    let name = isDrop ? "opDrop" : program.names.get(program.symbols[info.symbol].name)
    let type = holder == 0 ? "" : program.names.get(program.symbols[holder].name)
    for item in CallNames where item.name == name and item.type == type
    {
        return item.call
    }

    if type == "__BorrowRecord"
    {
        return .Test
    }

    // A program can bring its own allocator, which then belongs to the runtime.
    return Utf8.endsWith(type, "Allocator") ? .Request : .None
}

// Returns the place that a lock has in a closure which captured its address, or an unknown one: the closure cannot name it then.
func placeInClosure(program: *const Program, info: *const FunctionInfo, places: *const ThreadPlaces, closure, lock: ThreadPlace)->ThreadPlace
{
    if lock.root == .Global
    {
        return lock
    }

    for i in info.firstCapture until info.firstCapture + info.captureCount where closure.root == .Slot and lock.root != .Unknown
    {
        // What it captured comes after the address of its code.
        let capture   = ref program.closureCaptures[i]
        let isAddress = capture.isAddress or TypeTable.isAddress(program.types.kindOf(capture.type))
        let captured  = isAddress ? places.valueIn(closure.at(#sizeof(u64) + capture.offset)) : NoValue
        let start     = captured == NoValue ? ThreadPlace{} : places.placeOf(captured)
        if start.root == lock.root and start.index == lock.index
        {
            return {.Capture, cast(u32, capture.offset), lock.offset - #wrap start.offset}
        }
    }

    return {}
}
