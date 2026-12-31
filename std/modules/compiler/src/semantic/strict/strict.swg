#global internal
#global namespace Semantic

using Core

// Strict safety: what the compiler cannot prove in a source with `Swag.StrictSafety` is refused.
//
// Three checkers look at each function alone, with the signatures of what it calls: see `docs/design/safety`. They do not
// know each other, and only read the program, so that several threads can run them at once.

// Tells a checker what it looks at.
struct StrictFunction
{
    program:    *const Program
    signatures: *const StrictSignatures
    index:      u32     // Number of the function in the program
    info:       *const FunctionInfo
    code:       *const IrFunction        // Its code, before the optimizer
    marks:      KeptMarks                // What the code generator knows of this code
    effects:    *const ThreadEffects     // What the calls take and wait for
}

// Fills one placeholder of a message, or none when it has no name.
struct StrictArgument
{
    name:  string = ""
    value: String
}

// A mistake that a checker found.
struct StrictFinding
{
    unit:   u32
    start:  u32     // Offset of the text to show
    length: u32     // Its length in bytes
    id:     DiagnosticId
    args:   [3] StrictArgument     // Values of the message
    owner:  u32 = NoValue          // Function whose signature lacks a clause `ends any`
    body:   u32 = NoValue          // Function whose body it is in
}

// Returns the text of an instruction of a function, which has no finding yet. In a macro of another source, it is the call.
private func strictPlace(function: *const StrictFunction, at: u32)->ErrorPlace
{
    let program  = function.program
    let unit     = ref program.units[function.info.unit]
    let position = function.code.code[at].position
    if unit.contains(position)
    {
        let start = position - unit.base
        for ref token, i in unit.syntax.tokens.items where token.start == start
        {
            return {function.info.unit, start, unit.syntax.tokens.lengthOf(cast(u32, i)), .StrictErrEffect}
        }
    }

    var node   = function.info.node
    var number = function.marks.expansionAt(at)
    while number != 0
    {
        let call = ref program.expansionCalls[number - 1]
        if call.unit == function.info.unit
        {
            node = call.node
        }

        number = call.outer
    }

    return program.placeOf(function.info.unit, node)
}

// Returns a finding at an instruction of a function, whose values are for the caller to give.
func findingAt(function: *const StrictFunction, at: u32, id: DiagnosticId)->StrictFinding
{
    let place = strictPlace(function, at)
    return StrictFinding{unit: place.unit, start: place.start, length: place.length, id: id}
}

// Reuses its memory from one function to the next.
private struct StrictWorker
{
    memory:  MemoryChecker
    threads: ThreadChecker
    values:  ValueChecker
    order:   Array!{u32}     // Functions of a source, each one after those that it calls and that have no clause
    visits:  MarkTable       // Functions that are in the order, or 0 for those that wait for one
}

// Holds what a thread learned in all its sources, once each function was judged.
private struct StrictFound
{
    shown:  Array!{SelfPlace}     // Fields whose storage a function shows
    silent: Array!{SilentEnd}     // Fields whose storage a function ends without saying it
    hiders: Array!{SelfPlace}     // Fields that hide what the functions have a view of, by the numbers of `held` of its sources
}

// Holds the strict functions of a source, and what the checkers say of them.
private struct StrictUnit
{
    functions: Array!{u32}
    findings:  Array!{StrictFinding}
    stores:    Array!{SelfStore}
    relied:    Array!{SelfPlace}         // Fields that the functions take as showing nothing of their object
    judged:    Array!{StrictJudged}      // The functions, in the order in which they were judged
    tied:      TiedGraphs                // Of these functions
    hidden:    Array!{SelfPlace}         // Fields whose storage they take as shown to nobody
    held:      Array!{u64}               // The fields that can hide what they have a view of, in the lists of the thread. They take them as ended by no function silently
    owed:      Array!{SilentFinding}     // Clauses that they owe if some fields are shown
    owedBy:    Array!{SelfPlace}         // These fields
    callees:   Array!{u32}               // What their calls run that can end these views, or `NoValue`
    parts:     Array!{HeldPart}          // Where the views are around which they do not know every object
    goals:     Array!{TypeId}            // What these views show, when no type tells the place
    isDone:    bool
    weight:    u64     // About how long the thread that has it takes
    thread:    u32     // Number of this thread
}

// Tells what a function relied on, and what was said of it.
private struct StrictJudged
{
    function:     u32
    firstRelied:  u32     // In `relied` of the source
    firstFinding: u32     // In `findings`
    reliedCount:  u32
    findingCount: u32
    firstHidden:  u32     // In `hidden` of the source
    hiddenCount:  u32
    firstHeld:    u32     // In `held` of the source
    heldCount:    u32
    firstCallee:  u32     // In `callees` of the source
    calleeCount:  u32
    firstPart:    u32     // In `parts` of the source
    partCount:    u32
    firstGoal:    u32     // In `goals` of the source
    goalCount:    u32
    firstSilent:  u32     // In `owed` of the source
    silentCount:  u32
    steps:        u64      // Of the checker of the memory
    isAgain:      bool     // It relied on something false
}

// Tells whether a body comes from a source, and not from the compiler or from another library.
private func isWritten(kind: FunctionKind)->bool
{
    switch kind
    {
    case .Normal, .Test, .Main, .Run, .Init, .PreMain, .Drop, .Compute: return true
    default: return false
    }
}

// Tells whether each parameter of a function has a type: one with an error there has no code to read.
private func isTyped(program: *const Program, info: *const FunctionInfo)->bool
{
    for ref param in program.paramsOf(info) where param.type == Native.Invalid
    {
        return false
    }

    return true
}

// Tells whether a function is a `#run` block whose value is known: the compiler ran it, and the program has a trap in its place.
private func isRunBefore(program: *const Program, info: *const FunctionInfo)->bool
{
    let code = ref program.module.functions[info.target].code
    return (info.kind == .Run or info.kind == .Compute) and code.count == 1 and code[0].op == .Trap
}

// Holds how much a program has, which its checkers leave as they found it.
//
// The types and their fields are not there: `resolveEnds` still reads the end of types that nothing ends, and adds a few.
private struct ProgramSize
{
    functions: u64
    instances: u64
    structs:   u64
    codes:     u64
    data:      u64
}

private func sizeOf(program: *const Program)->ProgramSize
{
    return {program.functions.count,
            program.instances.count,
            program.types.structs.count,
            program.module.functions.count,
            program.module.data.count}
}

// Checks the strict functions of a program, which has a cost for these only.
func checkStrict(program: *Program, workers = 0_u32)
{
    // A source is checked by one thread: what one of its functions does tells what another one needs.
    var list:  Array!{u32}
    var units: Array!{StrictUnit}
    var known: HashTable!{u32, u32}
    for ref info, i in program.functions where info.bodyState == .Done and
                                               program.rareOf(ref info.attributes).foreign == 0 and
                                               info.shared == 0 and
                                               isWritten(info.kind) and
                                               isTyped(program, info) and
                                               info.target < program.module.functions.count and
                                               not isRunBefore(program, info) and
                                               program.units[info.unit].isStrict
    {
        list.add(cast(u32, i))
    }

    orderFunctions(program, ref list)
    for index in list
    {
        let entry = known.findOrAdd(program.functions[index].unit)
        if entry.value == 0
        {
            units.add(StrictUnit{})
            entry.value = cast(u32, units.count)
        }

        units[entry.value - 1].functions.add(index)
    }

    if units.isEmpty() and not program.isStrict
    {
        return
    }

    resolveExecutors(program)
    let size = sizeOf(program)
    defer Swag.assert(sizeOf(program) == size, "a checker changed the program that it reads")
    var copies: DebugCopies
    copies.hide(program)
    defer copies.restore(program)

    var signatures: StrictSignatures
    var effects:    ThreadEffects
    signatures.read(program)
    signatures.noteAsked(program)
    if program.checksClauses
    {
        // What each function does beside its clauses goes to those that call it, whatever their source.
        for index in list
        {
            signatures.change(index).isInferred = not isTrustedWhole(ref program.functions[index])
        }

        units.clear()
        units.add(StrictUnit{})
        units[0].functions = list
    }
    else
    {
        signatures.leaveCalled(program, ref list)
    }

    effects.read(program, ref signatures, ref list)
    readLends(program, ref signatures, ref effects)
    signatures.completeStructs(program)

    let threads = Math.max(Math.min(cast(u32, units.count), workers ? workers : Hardware.processorCount()), 1)
    var founds: Array!{StrictFound}
    founds.resize(threads)
    for ref unit in units
    {
        for index in unit.functions
        {
            unit.weight += program.module.functions[program.functions[index].target].code.count
        }
    }

    deal(ref units, threads)
    checkUnits(program, ref founds, ref units, ref signatures, ref effects)

    for ref found in founds
    {
        signatures.hidden.add(ref program.types, ref found.shown)
    }

    for ref found in founds
    {
        signatures.hidden.addEnds(ref program.types, ref found.silent)
    }

    if program.checksClauses
    {
        // A clause is owed for the storage that some function shows, wherever this one is.
        checkClausesAgain(program, ref units[0], ref signatures, ref effects)
        var check = ClauseCheck{program: program, signatures: ref signatures}
        check.run(ref list)
        return
    }

    // A function that relied on a field that shows its own object, or on hidden storage, is judged again, now that all of it is known.
    var stores: Array!{SelfStore}
    for ref unit in units
    {
        for ref store in unit.stores
        {
            stores.add(#move store)
        }
    }

    signatures.selves.add(ref program.types, ref stores)
    checkAgain(program, ref founds, ref units, ref signatures, ref effects)

    var findings: Array!{StrictFinding}
    for ref unit in units
    {
        for ref item in unit.findings
        {
            findings.add(#move item)
        }
    }

    // A field that already shows its own object by the source of its type learns nothing from another source.
    for ref store in stores where store.isApart and
                                  store.finding.length != 0 and
                                  not signatures.selves.has(ref program.types, ref store.place) and
                                  (store.from.type == Native.Invalid or signatures.selves.has(ref program.types, ref store.from))
    {
        findings.add(#move store.finding)
    }

    checkGlobals(program, ref signatures, ref effects, ref findings)
    checkDataFunctions(program, ref signatures, ref findings)
    checkFields(program, ref signatures.structs, ref findings)
    checkLostTests(program, ref findings)
    nameGroups(program, ref findings)
    let errors = program.errors
    report(program, #move findings)
    if program.errors == errors
    {
        leaveProven(program, ref list)
        leaveUnasked(program)
    }
}

// Orders functions as the sources do, and the instances of one by their arguments.
//
// The program has them in the order in which its threads found them. What is said of functions that call each other in a circle depends on
// the one that comes first.
private func orderFunctions(program: *const Program, list: *Array!{u32})
{
    struct Ordered
    {
        place:    u64     // Source and position in it
        function: u32
    }

    var items: Array!{Ordered}
    for index in list
    {
        let info = ref program.functions[index]
        items.add({cast(u64, info.unit) << 32 | program.placeOf(info.unit, info.node).start, index})
    }

    items.sort(func|program|(left, right)
    {
        let first  = ref program.functions[left.function]
        let second = ref program.functions[right.function]
        if left.place != right.place or first.kind != second.kind
        {
            return left.place != right.place ? left.place <=> right.place : cast(s32, first.kind) <=> cast(s32, second.kind)
        }

        var one   = first.bindings
        var other = second.bindings
        while one != 0 and other != 0 and one != other
        {
            let from  = ref program.instances[one - 1]
            let into  = ref program.instances[other - 1]
            let order = Utf8.compare(program.names.get(from.text), program.names.get(into.text))
            if order != 0
            {
                return order
            }

            one   = from.outer
            other = into.outer
        }

        return left.function <=> right.function
    })

    for ref item, i in items
    {
        list[i] = item.function
    }
}

// Gives the sources to the threads, the heaviest one first and each to the thread that has the least. The weights are known before, so that a
// source always has the same thread.
private func deal(units: *Array!{StrictUnit}, threads: u32)
{
    var order: Array!{u32}
    var loads: Array!{u64}
    loads.resize(threads)
    for i in units.count
    {
        order.add(cast(u32, i))
    }

    order.sort(func|units|(left, right) => units[left].weight != units[right].weight ? units[right].weight <=> units[left].weight : left <=> right)
    for index in order
    {
        var thread = 0_u32
        for i in 1 until threads
        {
            thread = loads[i] < loads[thread] ? i : thread
        }

        units[index].thread = thread
        loads[thread]       += units[index].weight
    }
}

// Runs the checkers on the sources, each one by one thread.
private func checkUnits(program: *const Program, founds: *Array!{StrictFound}, units: *Array!{StrictUnit}, signatures: *StrictSignatures, effects: *const ThreadEffects)
{
    let threads = cast(u32, founds.count)
    forEachIndex(threads, threads, func|program, founds, units, signatures, effects|(number: u64)
    {
        var state: StrictWorker
        for ref unit in units where unit.thread == number
        {
            unit.findings.clear()
            state.memory.startUnit()
            state.sort(program, signatures, ref unit.functions)
            for index in state.order
            {
                if program.checksClauses
                {
                    // Nothing was known of those that call each other in a circle.
                    let function = functionOf(program, signatures, index, effects)
                    let first    = cast(u32, state.memory.hiddenRelied.count)
                    signatures.change(index).isInferred = not isTrustedWhole(function.info)
                    state.memory.startFunction()
                    state.memory.check(ref function, ref unit.findings)
                    state.memory.tell(signatures.change(index))
                    unit.judged.add(StrictJudged{function: index, firstHidden: first, hiddenCount: cast(u32, state.memory.hiddenRelied.count) - first})

                    // The second time, one of them is judged from the start.
                    state.memory.tied.forget(index)
                    continue
                }

                var judged = StrictJudged{function: index, firstRelied: cast(u32, state.memory.relied.count), firstFinding: cast(u32, unit.findings.count),
                                          firstHidden: cast(u32, state.memory.hiddenRelied.count), firstHeld: cast(u32, state.memory.hiddenHeld.count),
                                          firstCallee: cast(u32, state.memory.heldCallees.count), firstPart: cast(u32, state.memory.heldParts.count),
                                          firstGoal: cast(u32, state.memory.heldGoals.count), firstSilent: cast(u32, state.memory.silentFindings.count)}
                state.judge(program, signatures, index, effects, ref unit.findings)
                judged.steps        = state.memory.graph.steps
                judged.reliedCount  = cast(u32, state.memory.relied.count) - judged.firstRelied
                judged.findingCount = cast(u32, unit.findings.count) - judged.firstFinding
                judged.hiddenCount  = cast(u32, state.memory.hiddenRelied.count) - judged.firstHidden
                judged.heldCount    = cast(u32, state.memory.hiddenHeld.count) - judged.firstHeld
                judged.calleeCount  = cast(u32, state.memory.heldCallees.count) - judged.firstCallee
                judged.silentCount  = cast(u32, state.memory.silentFindings.count) - judged.firstSilent
                judged.partCount    = cast(u32, state.memory.heldParts.count) - judged.firstPart
                judged.goalCount    = cast(u32, state.memory.heldGoals.count) - judged.firstGoal
                unit.judged.add(judged)
                if judged.reliedCount == 0 and
                   judged.hiddenCount == 0 and
                   judged.heldCount == 0 and
                   judged.partCount == 0 and
                   judged.goalCount == 0 and
                   judged.silentCount == 0
                {
                    state.memory.tied.forget(index)
                }
            }

            unit.isDone  = true
            unit.stores  = #move state.memory.selfStores
            unit.relied  = #move state.memory.relied
            unit.tied    = #move state.memory.tied
            unit.hidden  = #move state.memory.hiddenRelied
            unit.held    = #move state.memory.hiddenHeld
            unit.owed    = #move state.memory.silentFindings
            unit.owedBy  = #move state.memory.silentHiders
            unit.callees = #move state.memory.heldCallees
            unit.parts   = #move state.memory.heldParts
            unit.goals   = #move state.memory.heldGoals
        }

        let found = ref founds[number]
        found.shown  = #move state.memory.hiddenShown
        found.silent = #move state.memory.hiddenSilent
        found.hiders = #move state.memory.partHiders
    })
}

// Returns how many of the fields that hide what a function ends are shown by some function.
private func shownCount(program: *const Program, signatures: *const StrictSignatures, unit: *const StrictUnit, item: *const SilentFinding)->u32
{
    var result: u32
    for ref place in rangeOf(ref unit.owedBy, item.firstHider, item.hiderCount) where signatures.hidden.isShown(ref program.types, place)
    {
        result += 1
    }

    return result
}

// Finds the functions of a source to judge again, now that each function of the program was judged once.
private func markAgain(program: *const Program, signatures: *StrictSignatures, memory: *MemoryChecker, unit: *StrictUnit)
{
    for ref judged in unit.judged where isJudgedAgain(program, signatures, memory, unit, judged)
    {
        judged.isAgain = true
        unit.isDone    = false
    }

    for ref item in unit.owed where unit.isDone
    {
        unit.isDone = shownCount(program, signatures, unit, item) == 0
    }
}

// Tells whether what a function relied on is false, now that each function was judged.
private func isJudgedAgain(program: *const Program, signatures: *StrictSignatures, memory: *MemoryChecker, unit: *const StrictUnit, judged: *const StrictJudged)->bool
{
    if signatures.selves.hasAny(ref program.types, rangeOf(ref unit.relied, judged.firstRelied, judged.reliedCount))
    {
        return true
    }

    for ref place in rangeOf(ref unit.hidden, judged.firstHidden, judged.hiddenCount) where signatures.hidden.isShown(ref program.types, place)
    {
        return true
    }

    // A clause that only some of these fields owe is not told: another field may still hide the storage.
    for ref item in rangeOf(ref unit.owed, judged.firstSilent, judged.silentCount)
    {
        let shown = shownCount(program, signatures, unit, item)
        if shown != 0 and shown != item.hiderCount
        {
            return true
        }
    }

    return signatures.hidden.isAnySilent() and
           memory.isHeldEnded(rangeOf(ref unit.callees, judged.firstCallee, judged.calleeCount),
                              rangeOf(ref unit.held, judged.firstHeld, judged.heldCount)) or
           signatures.hidden.isAnySilent() and
           memory.isFarEnded(rangeOf(ref unit.callees, judged.firstCallee, judged.calleeCount),
                             rangeOf(ref unit.parts, judged.firstPart, judged.partCount),
                             rangeOf(ref unit.goals, judged.firstGoal, judged.goalCount))
}

// Reads again what a function does when it ends storage that another one shows, and the callers of those that do something else then.
private func checkClausesAgain(program: *const Program, unit: *StrictUnit, signatures: *StrictSignatures, effects: *const ThreadEffects)
{
    var state: StrictWorker
    state.memory.startUnit()
    state.visits.clear()
    for ref judged in unit.judged
    {
        var isAgain = state.callsChanged(program, signatures, judged.function)
        for ref place in rangeOf(ref unit.hidden, judged.firstHidden, judged.hiddenCount) where signatures.hidden.isShown(ref program.types, place)
        {
            isAgain = true
            break
        }

        if not isAgain
        {
            continue
        }

        let function = functionOf(program, signatures, judged.function, effects)
        let known    = deref signatures.of(judged.function)
        state.memory.startFunction()
        state.memory.check(ref function, ref unit.findings)
        state.memory.tell(signatures.change(judged.function))
        state.memory.tied.forget(judged.function)
        if not tellsSame(ref known, signatures.of(judged.function))
        {
            state.visits.set(judged.function, 1)
        }
    }
}

// Judges again the functions that relied on something false, as [[isJudgedAgain]] says, and those that call one without clause that was judged again.
// What was said of the others stays.
//
// Nothing needs a third judgment. The first one tells what the module shows, what it ends without a clause, and which fields show their own object,
// and these facts do not change after it. A function that is judged again reads them as they are, whatever the order: what it learns goes only to
// its callers in the same source, by its signature, and they come after it in this list: in a circle, one of the functions says all in clauses.
private func checkAgain(program: *const Program, founds: *Array!{StrictFound}, units: *Array!{StrictUnit}, signatures: *StrictSignatures, effects: *const ThreadEffects)
{
    let threads = cast(u32, founds.count)
    forEachIndex(threads, threads, func|program, founds, units, signatures|(number: u64)
    {
        // The numbers of `held` are those of the thread that judged the source.
        var memory: MemoryChecker
        memory.startAgain(program, signatures)
        memory.partHiders = #move founds[number].hiders
        for ref unit in units where unit.thread == number
        {
            markAgain(program, signatures, ref memory, unit)
        }
    })

    for ref unit in units
    {
        unit.weight = 0
        for ref judged in unit.judged where judged.isAgain
        {
            unit.weight += judged.steps
        }
    }

    deal(units, threads)
    forEachIndex(threads, threads, func|program, units, signatures, effects|(number: u64)
    {
        var state: StrictWorker
        state.memory.startAgain(program, signatures)
        for ref unit in units where unit.thread == number and not unit.isDone
        {
            var findings: Array!{StrictFinding}
            state.memory.startUnit()
            state.memory.tied = #move unit.tied
            state.visits.clear()
            for ref judged in unit.judged
            {
                let isChanged = state.callsChanged(program, signatures, judged.function)
                if isChanged or judged.isAgain
                {
                    if isChanged
                    {
                        // What it calls does something else now.
                        state.memory.tied.forget(judged.function)
                    }

                    let isInferred = signatures.of(judged.function).isInferred
                    let known      = isInferred ? deref signatures.of(judged.function) : StrictSignature{}
                    state.judge(program, signatures, judged.function, effects, ref findings)
                    if isInferred and not tellsSame(ref known, signatures.of(judged.function))
                    {
                        state.visits.set(judged.function, 1)
                    }

                    continue
                }

                for i in judged.firstFinding until judged.firstFinding + judged.findingCount
                {
                    findings.add(#move unit.findings[i])
                }

                for ref item in rangeOf(ref unit.owed, judged.firstSilent, judged.silentCount) where shownCount(program, signatures, unit, item) != 0
                {
                    findings.add(item.finding)
                }
            }

            unit.findings = #move findings
            unit.isDone   = true
        }
    })
}

// Returns what the checkers read of a function.
private func functionOf(program: *const Program, signatures: *const StrictSignatures, index: u32, effects: *const ThreadEffects)->StrictFunction
{
    let info = program.functions.opIndexPtr(index)
    return StrictFunction{
        program: program,
        signatures: signatures,
        index: index,
        info: info,
        code: ref program.module.functions[info.target],
        marks: program.marksOf(info.target),
        effects: effects}
}

// Takes out the tests that only the proof asked for: what runs is the choice of the configuration, never of the checkers.
private func leaveUnasked(program: *Program)
{
    for ref info in program.functions where info.bodyState == .Done and info.target < program.module.functions.count
    {
        let marks = program.marksOf(info.target)
        if marks.unasked.count == 0
        {
            continue
        }

        let code = ref program.module.functions[info.target]
        for at in marks.unasked
        {
            let inst = ref code.code[at]
            if inst.op == .Branch
            {
                deref inst = {op: .Jump, dst: NoValue, a: inst.b, b: NoValue, position: inst.position}
            }
            else
            {
                leaveTrap(code, at)
            }
        }
    }
}

// Makes the branches that lead to the trap at `at` go on to their other side.
private func leaveTrap(code: *IrFunction, at: u32)
{
    var stop = NoValue
    for ref block, i in code.blocks where block.first <= at and at < block.first + block.count
    {
        stop = cast(u32, i)
    }

    for i in code.blocks.count where code.blocks[i].count != 0
    {
        let last = code.terminatorOf(cast(u32, i))
        if last.op == .Branch and (last.a == stop or last.b == stop)
        {
            deref last = {op: .Jump, dst: NoValue, a: last.a == stop ? last.b : last.a, b: NoValue, position: last.position}
        }
    }
}

// Takes the conditions out of the strict functions, whose callers have proven them all.
private func leaveProven(program: *Program, list: *const Array!{u32})
{
    for index in list
    {
        let target = program.functions[index].target
        let marks  = program.marksOf(target)
        let code   = ref program.module.functions[target]
        for ref mark in marks.conditions
        {
            leaveTrap(code, mark.at)
        }
    }
}

impl StrictWorker
{
    // Runs the checkers on a function, and says what a function without clause does to those that call it.
    private mtd judge(program: *const Program, signatures: *StrictSignatures, index: u32, effects: *const ThreadEffects, findings: *Array!{StrictFinding})
    {
        let function = functionOf(program, signatures, index, effects)
        let first    = findings.count
        let silent   = .memory.silentFindings.count
        .memory.startFunction()
        .memory.check(ref function, findings)
        if signatures.of(index).isExchange
        {
            // Its values only change places: none of them ends, even while one of them is in a variable. One that says that each
            // keeps the other, and that values end, says all that a caller of two places has to know: no other clause is owed.
            let isSaid = saysExchange(program, signatures.of(index).clauses)
            var kept   = first
            for i in first until findings.count
                where findings[i].id != .StrictErrEndedView and (not isSaid or findings[i].id != .StrictErrMissingClause)
            {
                findings[kept] = findings[i]
                kept += 1
            }

            findings.resize(kept)
            if isSaid
            {
                .memory.silentFindings.resize(silent)
            }
        }

        .threads.check(ref function, findings)
        .values.check(ref function, findings)
        for i in first until findings.count
        {
            findings[i].body = index
        }

        for i in silent until .memory.silentFindings.count
        {
            .memory.silentFindings[i].finding.body = index
        }

        .memory.tell(signatures.change(index))
    }

    // Returns whether a function calls one of `visits`.
    private mtd const callsChanged(program: *const Program, signatures: *const StrictSignatures, index: u32)->bool
    {
        if .visits.count == 0
        {
            return false
        }

        for ref inst in program.module.functions[program.functions[index].target].code
        {
            let callee = signatures.namedBy(inst)
            if callee != NoValue and .visits.contains(callee)
            {
                return true
            }
        }

        return false
    }

    // Orders the functions of a source.
    //
    // When some without clause call each other in a circle, the first one is taken as if nothing was left to say about it: what it
    // does beside is then an error, and its clause ends the circle.
    private mtd sort(program: *const Program, signatures: *StrictSignatures, list: *const Array!{u32})
    {
        .order.clear()
        .visits.clear()
        for function in list
        {
            .visit(program, signatures, function)
        }
    }

    private mtd visit(program: *const Program, signatures: *StrictSignatures, function: u32)
    {
        let known = .visits.find(function)
        if known != Swag.U64.Max
        {
            if known == 0
            {
                signatures.change(function).isInferred = false
            }

            return
        }

        .visits.set(function, 0)
        let info = ref program.functions[function]
        for ref inst in program.module.functions[info.target].code
        {
            let callee = signatures.namedBy(inst)
            if callee != NoValue and
               signatures.of(callee).isInferred and
               program.functions[callee].bodyState == .Done and
               (program.functions[callee].unit == info.unit or program.checksClauses)
            {
                .visit(program, signatures, callee)
            }
        }

        .visits.set(function, 1)
        .order.add(function)
    }
}

// Finds what the functions that only their source can call leave to tasks, for their callers.
private func readLends(program: *const Program, signatures: *const StrictSignatures, effects: *ThreadEffects)
{
    var checker: TaskChecker
    var lends:   Array!{TaskLend}
    var writes:  Array!{TaskWrite}
    let list = effects.calledFirst()
    for index in list
    {
        let info = program.functions.opIndexPtr(index)
        if not program.units[info.unit].isStrict or
           info.target >= program.module.functions.count or
           effects.mustSay(program, index)
        {
            continue
        }

        lends.clear()
        let function = functionOf(program, signatures, index, effects)
        checker.readLends(ref function, ref lends)
        effects.setLends(index, ref lends)
        effects.leaveOwnLocks(program, index, ref checker)
        if info.isClosure
        {
            writes.clear()
            checker.readWrites(ref function, ref writes)
            effects.setWrites(index, ref writes)
        }
    }
}

// Adds a mistake at a position of the sources, which is shown up to the end of its word.
func addFinding(findings: *Array!{StrictFinding}, function: *const StrictFunction, id: DiagnosticId, position: u32, args: StrictArgument...)
    where ends findings
{
    let program = function.program
    let unit    = unitAt(program, position, function.info.unit)
    let start   = position - program.units[unit].base
    let tokens  = ref program.units[unit].syntax.tokens
    var low     = 0_u64
    var high    = tokens.items.count
    while low + 1 < high
    {
        let middle = (low + high) / 2
        if tokens.items[middle].start <= start
        {
            low = middle
        }
        else
        {
            high = middle
        }
    }

    var finding = StrictFinding{unit: unit, start: tokens.items[low].start, length: tokens.lengthOf(cast(u32, low)), id: id}
    for ref arg, i in args
    {
        finding.args[i] = deref arg
    }

    findings.add(#move finding)
}

// Names a group in place of several of its clauses, when a function lacks enough of them.
private func nameGroups(program: *Program, findings: *Array!{StrictFinding})
{
    var lacking: Array!{u32}
    for ref finding, i in findings where finding.owner != NoValue and
                                         finding.id == .StrictErrMissingClause and
                                         finding.args[1].name == "what" and
                                         Utf8.startsWith(finding.args[1].value.toString(), "ends any ")
    {
        lacking.add(cast(u32, i))
    }

    lacking.sort(func|findings|(left, right)
    {
        let byOwner = findings[left].owner <=> findings[right].owner
        return byOwner != 0 ? byOwner : left <=> right
    })

    var groups: GroupTexts
    var at = 0_u64
    while at < lacking.count
    {
        let owner = findings[lacking[at]].owner
        var texts: Array!{String}
        var last  = at
        while last < lacking.count and findings[lacking[last]].owner == owner
        {
            let text = findings[lacking[last]].args[1].value.toString()
            if not texts.contains(text)
            {
                texts.add(text)
            }

            last += 1
        }

        let known = groups.find(program, owner, texts.toSlice())
        for i in at until last where not known.name.isEmpty()
        {
            let value = ref findings[lacking[i]].args[1].value
            if groups.has(known.index, value.toString())
            {
                deref value = Format.toString("ends %", known.name)
            }
        }

        at = last
    }
}

// Returns whether a body is an instance of a generic of an imported module for a type that leads to a struct of another module whose source is not
// strict.
//
// The fields of this struct say nothing of who owns what they show, and the source of the generic cannot answer for them. The program that asks for the
// instance chose to have no checker. A generic of the module that is compiled is judged for every type: its own source answers for its body.
private func isOfPlainType(program: *const Program, function: u32)->bool
{
    let info = ref program.functions[function]
    if not program.units[info.unit].isLazy
    {
        return false
    }

    let owner = moduleOf(program, info.unit)
    var next  = instanceOf(program, info.container)
    while next != 0
    {
        let item      = ref program.instances[next - 1]
        let arguments = program.argumentsOf(item)
        for ref param, i in program.paramsOf(ref program.generics[item.generic]) where not param.isValue and leadsToPlain(program, arguments[i].type, owner)
        {
            return true
        }

        // A method of a generic struct can be generic too.
        next = instanceOf(program, program.symbols[item.place].parent)
    }

    return false
}

// Returns whether a type has, or shows, a struct of a source that is not strict and belongs to another module than `owner`.
private func leadsToPlain(program: *const Program, type: TypeId, owner: u32)->bool
{
    let types = ref program.types
    var seen: Array!{TypeId}
    seen.add(types.plainOf(type))
    var at = 0_u64
    while at < seen.count
    {
        let record = types.get(seen[at])
        at += 1
        switch record.kind
        {
        case .Pointer, .BlockPointer, .Slice, .Array:
            let element = types.plainOf(record.element)
            if not seen.contains(element)
            {
                seen.add(element)
            }

        case .Struct, .Record:
            let layout = deref types.structOf(seen[at - 1])
            let unit   = layout.symbol != 0 ? program.symbols[layout.symbol].unit : NoValue
            let module = unit != NoValue ? moduleOf(program, unit) : owner
            if module != owner and module != RuntimeModule and not program.units[unit].isStrict
            {
                return true
            }

            for i in layout.firstField until layout.firstField + layout.fieldCount
            {
                let field = types.plainOf(types.fields[i].type)
                if not seen.contains(field)
                {
                    seen.add(field)
                }
            }

        default:
            break
        }
    }

    return false
}

// Reports the findings in the order of the sources, each one once: the instances of a generic function have the same.
private func report(program: *Program, all: #move Array!{StrictFinding})
{
    var order: Array!{u32}
    for i in all.count
    {
        order.add(cast(u32, i))
    }

    order.sort(func|ref all|(left, right)
    {
        let first   = ref all[left]
        let second  = ref all[right]
        let byUnit  = first.unit <=> second.unit
        let byStart = byUnit != 0 ? byUnit : first.start <=> second.start
        if byStart != 0 or first.id != second.id
        {
            return byStart != 0 ? byStart : cast(s32, first.id) <=> cast(s32, second.id)
        }

        // One of them is shown, which must be the same one each time.
        for i in first.args.count
        {
            let byName = Utf8.compare(first.args[i].name, second.args[i].name)
            let order  = byName != 0 ? byName : Utf8.compare(first.args[i].value.toString(), second.args[i].value.toString())
            if order != 0
            {
                return order
            }
        }

        return first.body <=> second.body
    })

    var trusted: TrustedCode
    trusted.read(program)
    let outer = program.instance
    defer program.instance = outer
    var last: maybe *const StrictFinding
    for index in order
    {
        let item = ref all[index]
        if trusted.accepts(item) or item.body != NoValue and isOfPlainType(program, item.body)
        {
            continue
        }

        if last != null and last.unit == item.unit and last.start == item.start and last.id == item.id
        {
            continue
        }

        // The error says for which types the body is wrong.
        last             = item
        program.instance = item.body != NoValue ? instanceOf(program, program.functions[item.body].container) : 0_u32
        program.reportAt(item.unit, item.id, item.start, item.length, {item.args[0].name, item.args[0].value.toString()}, {item.args[1].name, item.args[1].value.toString()}, {item.args[2].name, item.args[2].value.toString()})
    }
}
