#global internal
#global namespace Semantic

using Core

// Reports the views of the whole program that outlive what they show.
//
// The rule belongs to the language: no attribute and no option of the program changes it.
//
// At most `workers` threads take part, or one per processor when it is zero. The result does not depend on
// their number.
func reportViews(program: *Program, workers = 0_u32)
{
    if program.quiet != 0
    {
        return
    }

    resolveSummaries(program)
    var judge: ProgramJudge
    judge.start(program, workers)
    var schedule = judge.schedule(program, workers)
    schedule.run()
    reportEndedViews(program)
    checkStrict(program, workers)
}

// Judges the functions of the imported modules before the sources of the program are there, and keeps in the program what
// is found for [[reportViews]]. Nothing is reported.
//
// `spare` gives the memory that is only needed meanwhile.
func judgeImports(program: *Program, workers: u32, spare: maybe Swag.IAllocator)
{
    // The checks that this adds to the code depend on the whole program.
    if program.quiet != 0 or program.holdsValues
    {
        return
    }

    judgeValues(program, workers)
    resolveSummaries(program)
    let context = Swag.getContext()
    let kept    = context.allocator
    context.allocator = spare
    defer context.allocator = kept
    var judge: ProgramJudge
    judge.start(program, workers)
    var schedule = judge.schedule(program, workers)
    schedule.keep(ref program.keptJudgments, kept)
}

// What the threads that judge a program share.
private struct ProgramJudge
{
    isWrong:   Array!{bool}     // What a function with an error does is not known
    summaries: BorrowSummaries
    releases:  KnownReleases
    order:     CallGroups
}

private impl ProgramJudge
{
    // Finds what is known before any analysis, and the order of the functions.
    mtd start(program: *Program, workers: u32)
    {
        let count     = program.module.functions.count
        let summaries = ref .summaries
        program.marks.resize(count)
        .isWrong.resize(count)
        summaries.changers.resize(count)
        summaries.viewers.resize(count)
        for ref info in program.functions where info.kind == .View and info.target < count
        {
            summaries.viewers[info.target] = true
        }

        for ref info in program.functions where info.bodyState == .Failed and info.target < count
        {
            .isWrong[info.target] = true
        }

        program.spare.mark(ref .isWrong, false)

        // The rest is only judged in a function that is finished.
        .releases.isWrong = .isWrong
        program.spare.mark(ref .releases.isWrong, true)

        // The language runs those of a lifetime by itself.
        for ref info in program.functions where info.target < count and info.hook == .Zero and canWriteReceiver(program, info)
        {
            summaries.changers[info.target] = true
        }

        findDroppers(program, summaries)
        summaries.start(ref program.module, program.relocatedPlaces())
        fixAllocators(program, summaries)
        fixForeign(program, summaries)
        addStated(program, summaries)
        for function in borrowChecks(program)
        {
            summaries.keepNothing(function, 0, 0)
        }

        let space = program.find(RootSymbol, program.names.intern("Swag"))
        for ref symbol in program.symbols where symbol.kind == .Global and symbol.state == .Done and symbol.value.type != Native.Invalid
        {
            summaries.markVariable(symbol.value.bits, program.types.get(symbol.type).size)
        }

        let keep = space != 0 ? program.find(space, program.names.intern("keepError")) : 0_u32
        if keep != 0
        {
            summaries.settled = program.function(program.symbols[keep].index).target
        }

        let runtime = program.hasRuntime ? 0_u32 : runtimeScope(program)
        for name in ["__openBorrow", "__guardWrite", "__guardRange"] where runtime != 0
        {
            let symbol = program.find(runtime, program.names.intern(name))
            if symbol != 0
            {
                summaries.watchers.add(program.function(program.symbols[symbol].index).target)
            }
        }

        .order.build(ref program.module, summaries, workers)
        .releases.start(program, ref .order, ref summaries.groupOf)
    }

    mtd schedule(program: *Program, workers: u32)->GroupSchedule
    {
        // Threads take longer to start than a small program to analyze.
        const MinParallelSize = 20_000_u64
        var size = 0_u64
        for ref code in program.module.functions
        {
            size += code.code.count
        }

        return {
            program: program,
            order: ref .order,
            isWrong: ref .isWrong,
            summaries: ref .summaries,
            releases: ref .releases,
            threads: size < MinParallelSize ? 1_u32 : workers ? workers : Hardware.processorCount()}
    }
}

// Finds the function that ends the receiver of each method that can write it.
private func findDroppers(program: *Program, summaries: *BorrowSummaries)
{
    let count = summaries.changers.count
    let name  = program.names.intern("opDrop")
    var drops: HashTable!{TypeId, u32}
    for ref info in program.functions where info.target < count and info.receiver != Native.Invalid
    {
        // The one of the compiler also ends the fields.
        let isWhole = info.kind == .Hook and info.hook == .Drop
        if isWhole or info.symbol != 0 and program.symbols[info.symbol].name == name and not drops.contains(info.receiver)
        {
            drops[info.receiver] = info.target
        }
    }

    reset(ref summaries.droppers, count, NoValue)
    for ref info in program.functions where info.target < count and summaries.changers[info.target]
    {
        let found = drops.tryFind(info.receiver)
        if found
        {
            summaries.droppers[info.target] = found.value
        }
    }
}

// States what the functions that take a request for memory do: a block that is given back is no view.
private func fixAllocators(program: *Program, summaries: *BorrowSummaries)
{
    let space   = program.find(RootSymbol, program.names.intern("Swag"))
    let request = space != 0 ? program.find(space, program.names.intern("AllocatorRequest")) : 0_u32
    if request == 0 or program.symbols[request].type == Native.Invalid
    {
        return
    }

    let wanted = program.symbols[request].type
    let count  = program.module.functions.count
    for ref info in program.functions where info.target < count and info.bodyState == .Done and info.paramCount != 0 and info.isMethod
    {
        let last   = program.params[info.firstParam + info.paramCount - 1].type
        let record = program.types.get(last)
        if record.kind == .Pointer and program.types.plainOf(record.element) == wanted
        {
            let given = program.module.functions[info.target].paramCount
            summaries.keepNothing(info.target, info.isMethod ? 1_u32 : 0, given)
        }
    }
}

// Finds what the functions of a program do with the addresses that they handle, for one thread.
struct ViewFollower
{
    program:   maybe *Program
    marks:     KeptMarks     // Those of the last function analyzed
    isWrong:   maybe *const Array!{bool}
    summaries: maybe *BorrowSummaries
    analyzer:  BorrowAnalyzer
    writer:    SummaryWriter
    notes:     maybe *JudgmentNotes     // Receives what the analyses read
    findings:  Array!{ViewFindings}     // The mistakes, those of one group being in order
}

impl ViewFollower
{
    // Writes the summaries of the functions of a group, once those that they call are known.
    //
    // Returns the function whose summary is needed and still to come, after which the group starts again, or `NoValue`.
    mtd follow(group: [..] const u32)->u32
    {
        let known = unwrap .summaries
        let first = group[0]
        let code  = ref .program!.module.functions[first]
        if group.count == 1 and not isRecursive(code, first)
        {
            if code.code.isEmpty() or .isWrong![first]
            {
                return NoValue
            }

            known.records[first].isKnown = true
            .analyze(first, known.levels[first])
            if .analyzer.missed == NoValue
            {
                .note(first)
                discard .writer.keep(known, first, ref .analyzer)
                .keepFindings(first)
            }

            return .analyzer.missed
        }

        var records: Array!{CallSummary}
        var levels:  Array!{MergeLevel}
        for function in group
        {
            records.add(known.records[function])
            levels.add(known.levels[function])
        }

        let count  = .findings.count
        let missed = .followTogether(group)
        for function, i in group where missed != NoValue
        {
            known.records[function] = records[i]
            known.levels[function]  = levels[i]
        }

        if missed != NoValue
        {
            .findings.resize(count)
        }

        return missed
    }

    // Keeps the mistakes of the last function analyzed.
    private mtd keepFindings(function: u32)
    {
        let hasChanges = .analyzer.changes.hasMistakes()
        if hasChanges or not .analyzer.findings.isEmpty()
        {
            .findings.add(ViewFindings{function, .analyzer.findings, hasChanges})
        }
    }

    // Notes what the last analysis of a function read.
    private mtd note(function: u32)
    {
        if .notes != null
        {
            .notes.add(function, ref .analyzer)
        }
    }

    mtd analyze(function: u32, level: MergeLevel)
    {
        .analyzer.table.keepsRead = .notes != null
        let program = unwrap .program
        let known   = unwrap .summaries
        .marks = program.marksOf(function)
        .analyzer.analyze(ref program.module, ref program.module.functions[function], ref .marks, known, level, function)
    }

    // Analyzes functions that call each other until what they do for their callers no longer changes.
    //
    // After some turns without an end, nothing is known of them, and their callers report nothing about these calls.
    private mtd followTogether(group: [..] const u32)->u32
    {
        const MaxRounds = 4
        let isWrong   = unwrap .isWrong
        let summaries = unwrap .summaries
        let analyzer  = ref .analyzer
        for function in group
        {
            // Each one starts with doing nothing.
            summaries.records[function].isKnown = not isWrong[function]
        }

        // What each function gave when it was last analyzed, and the number of the analysis that last changed it.
        var found:      Array!{Array!{BorrowFinding}}
        var doneAt:     Array!{u32}
        var movedAt:    Array!{u32}
        var hasChanges: Array!{bool}
        var turn      = 1_u32
        var isChanged = true
        var rounds    = 0
        found.resize(group.count)
        doneAt.resize(group.count)
        movedAt.resize(group.count)
        hasChanges.resize(group.count)
        while isChanged and rounds < MaxRounds
        {
            isChanged = false
            rounds    += 1
            for function, i in group
            {
                let code = ref .program!.module.functions[function]
                if code.code.isEmpty() or
                   isWrong[function] or
                   doneAt[i] != 0 and
                   not callsChanged(code, group, movedAt.toSlice(), doneAt[i])
                {
                    continue
                }

                turn += 1
                .analyze(function, summaries.levels[function])
                if analyzer.missed != NoValue
                {
                    return analyzer.missed
                }

                .note(function)
                let isMoved = .writer.keep(summaries, function, analyzer)
                isChanged     = isMoved or isChanged
                doneAt[i]     = turn
                movedAt[i]    = isMoved ? turn : movedAt[i]
                found[i]      = analyzer.findings
                hasChanges[i] = analyzer.changes.hasMistakes()
            }
        }

        for function in group where isChanged
        {
            summaries.giveUp(function)
        }

        for function, i in group where doneAt[i] != 0
        {
            if isChanged or hasChanges[i]
            {
                // What was found refers to the tables of the last function.
                .analyze(function, summaries.levels[function])
                if analyzer.missed != NoValue
                {
                    return analyzer.missed
                }

                .keepFindings(function)
            }
            else if not found[i].isEmpty()
            {
                .findings.add(ViewFindings{function, found[i]})
            }
        }

        return NoValue
    }
}

// Mistakes of a function, to report once those of the functions before it are known.
struct ViewFindings
{
    function:   u32
    items:      Array!{BorrowFinding}
    hasChanges: bool     // It has others, which refer to the tables of its analysis
}

// Returns whether a function calls one of its group that changed after a turn.
func callsChanged(code: *const IrFunction, group: [..] const u32, movedAt: [..] const u32, turn: u32)->bool
{
    for ref inst in code.code where inst.op == .Call
    {
        for function, i in group where function == inst.a and movedAt[i] >= turn
        {
            return true
        }
    }

    return false
}

func isRecursive(code: *const IrFunction, function: u32)->bool
{
    for ref inst in code.code where inst.op == .Call and inst.a == function
    {
        return true
    }

    return false
}

// Returns the macro that the code at a position of the source was written for, or zero.
func expansionOf(program: *Program, function, position: u32)->u32
{
    let marks = program.marksOf(function)
    for ref inst, i in program.module.functions[function].code where inst.position == position
    {
        let expansion = marks.expansionAt(cast(u32, i))
        if expansion != 0
        {
            return expansion
        }

        break
    }

    // The function itself can be in a macro.
    return function < program.owners.count ? expansionAround(program, program.function(program.owners[function])) : 0
}

// Returns whether the checkers of strict safety judge the views of a function of the code, instead of the analysis.
func isStrictCode(program: *const Program, function: u32)->bool
{
    return function < program.owners.count and program.units[program.functions[program.owners[function]].unit].isStrict
}

// Reports the mistakes of one function, except those that its changes make.
func reportViewFindings(program: *Program, function: u32, findings: *const Array!{BorrowFinding})
{
    if isStrictCode(program, function)
    {
        return
    }

    let marks = program.marksOf(function)
    if not findings.isEmpty()
    {
        retractUnused(program, function)
    }

    for ref finding in deref findings
    {
        // Several instances of a generic function come from one source.
        let key = cast(u64, finding.position) << 16 | cast(u16, finding.id)
        if program.foundValues.contains(key)
        {
            continue
        }

        program.foundValues.add(key)
        let place = stopPlace(program, finding.position)
        if place.token == NoToken
        {
            continue
        }

        let expansion = program.expansion
        defer program.expansion = expansion
        program.expansion = expansionOf(program, function, finding.position)
        let source = ref marks.places[finding.source]
        let name   = program.names.get(source.name)
        let keeper = finding.destination == NoValue ? "" : program.names.get(marks.places[finding.destination].name)
        if source.kind == .Cast
        {
            program.reportToken(place.unit, finding.id, place.token, {"cast", "cast"}, {"what", finding.what})
            continue
        }

        program.reportToken(place.unit, finding.id, place.token, {"sym", name}, {"what", finding.what}, {"value", keeper})
        let origin = stopPlace(program, source.position)
        if origin.token != NoToken
        {
            let id = source.name != 0
                     ? DiagnosticId.SemaNoteBorrowSourceDeclaredHere
                     : DiagnosticId.SemaNoteBorrowTemporaryHere
            program.reportToken(origin.unit, id, origin.token, {"sym", name})
        }

        let target = finding.id == .SanityErrBorrowScopeEscape
                     ? stopPlace(program, marks.places[finding.destination].position)
                     : StopPlace{}
        if target.token != NoToken
        {
            program.reportToken(target.unit, .SemaNoteBorrowDestinationDeclaredHere, target.token, {"value", keeper})
        }

        for index in finding.route
        {
            let symbol = index < program.owners.count ? program.function(program.owners[index]).symbol : 0
            if symbol != 0
            {
                let item = ref program.symbols[symbol]
                program.reportToken(item.unit, .SemaNoteBorrowPropagatedThrough, item.token, {"sym", program.names.get(item.name)})
            }
        }
    }
}
