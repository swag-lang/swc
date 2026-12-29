#global internal
#global namespace Semantic

using Core

// Tells the analysis of the releases that the call just written asks an allocator for something.
func markRequest(body: *Body, info: FunctionInfo)
{
    let program = body.program
    if info.paramCount == 0 or info.symbol == 0 or program.quiet != 0
    {
        return
    }

    let last  = program.params[info.firstParam + info.paramCount - 1].type
    let types = ref program.types
    if types.kindOf(last) != .Pointer or types.kindOf(types.get(last).element) != .Struct
    {
        return
    }

    let space   = program.find(RootSymbol, program.names.intern("Swag"))
    let request = space != 0 ? program.find(space, program.names.intern("AllocatorRequest")) : 0_u32
    let element = types.plainOf(types.get(last).element)
    if request == 0 or program.symbols[request].type != element
    {
        return
    }

    let layout  = deref types.structOf(element)
    let address = program.names.intern("address")
    for i in layout.fieldCount
    {
        let field = ref types.fields[layout.firstField + i]
        if field.name != address
        {
            continue
        }

        let name = program.names.get(program.symbols[info.symbol].name)
        let kind = name == "free" ? RequestKind.Release : name == "alloc" or name == "realloc" ? RequestKind.Make : RequestKind.None
        body.builder.markRequest(kind, field.offset)
        return
    }
}

// Returns whether a function only looks for the context of the thread, which changes nothing that the program sees.
private func findsContext(function: *const IrFunction)->bool
{
    return function.isOpening or
           function.name == "Swag.__getContext" or
           function.name == "Swag.__contextOf"
}

// A thread follows the functions of a group.
private const OpenGroup = 1_u32

// What the functions of a group release is known.
private const FollowedGroup = 2_u32

// What is known of the blocks that the functions of a program release.
//
// Several threads read it, while each one writes what is known of the functions that it follows.
struct KnownReleases
{
    isWrong:   Array!{bool}                       // Functions of which nothing can be said
    summaries: Array!{ReleaseSummary}             // Those of the functions, then those of the hosts
    lost:      Array!{bool}                       // Functions that always leave with an error
    isApart:   Array!{bool}                       // Functions that check the program, or look for its context or for a value, and change nothing that it sees
    states:    Array!{Swag.AtomicValue!{u32}}     // Whether each group is followed: zero, [[OpenGroup]] or [[FollowedGroup]]
    groups:    maybe *const CallGroups
    groupOf:   maybe *const Array!{u32}     // Group of each function
    uses:      VariableUses
    naming:    Swag.Mutex     // Held to read the types of the program. Those that the code uses are complete, so nothing is added to the module
}

impl KnownReleases
{
    // States that a function changes nothing that the program sees.
    mtd look(function: u32)
    {
        .isApart[function] = true
        .summaries[function].isKnown = true
    }

    // Returns whether what the functions of a group release is known.
    mtd const isFollowed(group: u32)->bool => .states[group].loadAcquire() == FollowedGroup

    // Tells the other threads that it is.
    mtd endGroup(group: u32) { .states[group].storeRelease(FollowedGroup) }

    mtd start(program: *Program, groups: *const CallGroups, groupOf: *const Array!{u32})
    {
        .groups  = groups
        .groupOf = groupOf
        .states.resize(groups.starts.count - 1)
        let count = program.module.functions.count
        .summaries.resize(count + program.module.hosts.count)
        .lost.resize(count)
        .isApart.resize(count)
        .uses.watchers.resize(count)
        fixReleases(program, ref .summaries)
        for ref code, i in program.module.functions where findsContext(code)
        {
            .look(cast(u32, i))
        }

        // The checks of the values that a call uses only look at the addresses that they receive.
        for function in borrowChecks(program)
        {
            .look(function)
            .uses.watchers[function] = true
        }

        // A variable `tls` has its place in other data.
        var variables: Array!{VariableRange}
        for ref symbol in program.symbols where symbol.kind == .Global and
                                                symbol.state == .Done and
                                                symbol.value.type != Native.Invalid and
                                                symbol.value.count == 0 and
                                                program.types.sizeOf(symbol.type) != 0
        {
            variables.add({symbol.value.bits, symbol.value.bits + program.types.sizeOf(symbol.type)})
        }

        .uses.start(#move variables)
        .uses.namers = groups.namers
    }
}

// Mistakes of a function, to report once those of the functions before it are known.
struct ReleaseFindings
{
    function: u32
    items:    Array!{ReleaseFinding}
}

// Finds the blocks that are used, or released again, after their release, for one thread.
struct ReleaseFollower
{
    program:  maybe *Program
    known:    maybe *KnownReleases
    notes:    maybe *JudgmentNotes        // Receives what the analyses read
    findings: Array!{ReleaseFindings}     // The mistakes, those of one group being in order

    private
    {
        analyzer: ReleaseAnalyzer
        marks:    KeptMarks     // Those of the last function analyzed
        judged:   Array!{u32}
        doneAt:   Array!{u32}
        movedAt:  Array!{u32}
        found:    Array!{Array!{ReleaseFinding}}     // Mistakes of each one of these when it was last looked at
    }
}

impl ReleaseFollower
{
    // Follows the functions of a group, once those that they call are known.
    //
    // Only a function that releases something can have a mistake. The small ones that it calls are followed too: they often
    // only hand over what they receive.
    mtd follow(group: u32)
    {
        let program   = unwrap .program
        let known     = unwrap .known
        let list      = known.groups!.groupAt(group)
        var isRelease = false
        for function in list
        {
            isRelease = isRelease or .releasesSome(function)
        }

        // Whether a function always fails is only looked at when a caller of it, or its group, comes first.
        if not isRelease or .callEachOther(list)
        {
            for function in list
            {
                known.lost[function] = alwaysFails(ref program.module.functions[function], program.marksOf(function).failures)
            }
        }

        if isRelease
        {
            .followCallees(group)
            .judge(list)
            known.endGroup(group)
        }
    }

    // Follows the small functions that those of a group call, when nothing did.
    private mtd followCallees(group: u32)
    {
        let program = unwrap .program
        let known   = unwrap .known
        for function in known.groups!.groupAt(group)
        {
            for ref inst in program.module.functions[function].code where inst.op == .Call
            {
                let callee = known.groupOf![inst.a]
                if callee != group and
                   not known.isFollowed(callee) and
                   .isSmall(callee)
                {
                    .followSmall(callee)
                }
            }
        }
    }

    private mtd const isSmall(group: u32)->bool => hasSmallCode(unwrap .program, .known!.groups!.groupAt(group))

    // Follows a group of small functions, or waits for the thread that does.
    mtd followSmall(group: u32)
    {
        let known = unwrap .known
        if known.states[group].compareExchange(0, OpenGroup) == 0
        {
            .followCallees(group)
            .judge(known.groups!.groupAt(group))
            known.endGroup(group)
            return
        }

        while not known.isFollowed(group)
        {
            Threading.Thread.yield()
        }
    }

    // Returns whether a function releases something that its own code, or the one of its callers, can still use.
    private mtd const releasesSome(function: u32)->bool
    {
        let program = unwrap .program
        for ref request in program.marksOf(function).requests where request.kind == .Release
        {
            return true
        }

        let module = ref program.module
        for ref inst in module.functions[function].code where inst.op == .Call or inst.op == .CallHost
        {
            let target = inst.op == .CallHost ? module.functions.count + inst.a : cast(u64, inst.a)
            if not .known!.summaries[target].releases.isEmpty()
            {
                return true
            }
        }

        return false
    }

    // Returns whether a function of a group calls one of them.
    private mtd const callEachOther(group: [..] const u32)->bool
    {
        for function in group
        {
            for ref inst in .program!.module.functions[function].code where inst.op == .Call and not .known!.isApart[inst.a]
            {
                if Slice.contains(group, inst.a)
                {
                    return true
                }
            }
        }

        return false
    }

    // Judges the functions of a group. Those that call each other are judged again until nothing changes, and
    // nothing is known of them when that takes too long.
    private mtd judge(all: [..] const u32)
    {
        const MaxTurns = 4
        let program = unwrap .program
        let known   = unwrap .known
        .judged.clear()
        for function in all where not known.isApart[function]
        {
            if program.module.functions[function].code.isEmpty() or known.isWrong[function]
            {
                return
            }

            .judged.add(function)
        }

        for function in .judged
        {
            known.summaries[function] = {isKnown: true, isNever: true}
        }

        // The number of the analysis that last looked at each function, and of the one that last changed what it does. The
        // analysis of a function only depends on those that it calls.
        var turn  = 1_u32
        let count = .judged.count
        reset(ref .doneAt, count, 0_u32)
        reset(ref .movedAt, count, 0_u32)
        .found.resize(count)
        for _ in MaxTurns
        {
            var isDone = true
            for function, i in .judged
            {
                let code = ref program.module.functions[function]
                if .doneAt[i] != 0 and not callsChanged(code, .judged.toSlice(), .movedAt.toSlice(), .doneAt[i])
                {
                    continue
                }

                if not .analyze(function)
                {
                    .forget()
                    return
                }

                turn       += 1
                .doneAt[i] = turn
                .found[i]  = .analyzer.findings
                .keepShown(function, ref .analyzer.summary)
                if not .analyzer.summary.isLike(ref known.summaries[function])
                {
                    known.summaries[function] = .analyzer.summary
                    .movedAt[i] = turn
                    isDone      = false
                }

                if count == 1 and not isRecursive(code, function)
                {
                    isDone = true
                }
            }

            if isDone
            {
                for function, i in .judged where not .found[i].isEmpty()
                {
                    .findings.add(ReleaseFindings{function, .found[i]})
                }

                return
            }
        }

        .forget()
    }

    private mtd analyze(function: u32)->bool
    {
        let program = unwrap .program
        let known   = unwrap .known
        let module  = ref program.module
        .marks = program.marksOf(function)
        let isKnown = .analyzer.analyze(module, ref module.functions[function], ref .marks, ref known.summaries, ref known.lost, ref known.uses)
        if .notes != null
        {
            .notes.addWrites(function, ref .analyzer)
        }

        return isKnown
    }

    private mtd forget()
    {
        for function in .judged
        {
            .known!.summaries[function] = {}
        }
    }

    // Keeps what the callers of a function learn that it releases.
    //
    // A type that ends its own values can release a field under conditions of its own. Its callers only learn of the
    // fields that the program marks with `Swag.Owns`.
    private mtd keepShown(function: u32, summary: *ReleaseSummary)
    {
        let known = unwrap .known
        if summary.releases.isEmpty()
        {
            return
        }

        known.naming.lock()
        defer known.naming.unlock()
        var count = 0_u64
        for i in summary.releases.count
        {
            var item = summary.releases[i]
            if isShown(unwrap .program, function, ref item)
            {
                summary.releases[count] = item
                count += 1
            }
        }

        summary.releases.resize(count)
    }
}

// Returns whether functions are small enough to be followed for those that call them.
func hasSmallCode(program: *const Program, group: [..] const u32)->bool
{
    const MaxSmall = 48
    for function in group where program.module.functions[function].code.count > MaxSmall
    {
        return false
    }

    return true
}

// Returns whether the callers of a function learn that it releases what a path leads to.
private func isShown(program: *Program, function: u32, path: *ReleasePath)->bool
{
    if path.count == 0 or path.param == NoValue
    {
        return true
    }

    let types = ref program.types
    var type  = typeOfParam(program, function, path.param)
    for i in path.count
    {
        if types.kindOf(type) != .Pointer
        {
            return true
        }

        type = types.get(type).element
        var offset = path.offsets[i]
        while types.kindOf(type) == .Struct
        {
            let layout  = deref types.structOf(type)
            var isFound = false
            var isLast  = false
            let isEnded = lifetimeOf(program, type) & .Drop != .Zero
            for j in layout.fieldCount
            {
                let field = types.fields[layout.firstField + j]
                if offset < field.offset or offset - field.offset >= types.sizeOf(field.type)
                {
                    continue
                }

                isFound = true
                isLast  = types.kindOf(field.type) != .Struct
                if isLast and i + 1 == path.count and isEnded
                {
                    path.isOwned = hasOwner(program, ref field)
                    return path.isOwned
                }

                offset -= field.offset
                type   = field.type
                break
            }

            if not isFound or isLast
            {
                break
            }
        }
    }

    return true
}

// Returns the type of the value that a register receives from the callers of a function.
private func typeOfParam(program: *Program, function, wanted: u32)->TypeId
{
    let info  = program.function(program.owners[function])
    var index = program.module.functions[function].hasNewResult ? 1_u32 : 0
    for i in info.paramCount
    {
        let type = program.params[info.firstParam + i].type
        if index == wanted
        {
            return type
        }

        index += TypeTable.isPair(program.types.storageKind(type)) ? 2_u32 : 1
    }

    return Native.Invalid
}

// Returns whether a function always leaves with an error.
private func alwaysFails(code: *const IrFunction, failures: [..] const u32)->bool
{
    if failures.count == 0
    {
        return false
    }

    for ref inst, i in code.code where inst.op == .Return and not Slice.contains(failures, cast(u32, i))
    {
        return false
    }

    return true
}

func reportReleases(program: *Program, findings: *const ReleaseFindings)
{
    let function = findings.function
    if isStrictCode(program, function)
    {
        return
    }

    for ref finding in findings.items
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

        let id = finding.id
        if id == .SanityWarnPossibleUseAfterFree
        {
            let level = levelOf(finding.levels, id)
            if level != .Disable
            {
                program.reportToken(place.unit, id, place.token)
                if level == .Error
                {
                    program.units[place.unit].diagnostics().promoteLast()
                    program.errors += 1
                }
            }

            continue
        }

        let name = nameOfSlot(program, function, finding.slot)
        program.reportToken(place.unit, finding.id, place.token, {"sym", name.text})
        if finding.released != NoValue
        {
            noteAt(program, .SanityNotePointerReleasedHere, finding.released)
        }

        if name.position != NoValue
        {
            noteAt(program, .SemaNoteBorrowSourceDeclaredHere, name.position, name.text)
        }
    }
}

private func noteAt(program: *Program, id: DiagnosticId, position: u32, name = "")
{
    let place = stopPlace(program, position)
    if place.token != NoToken
    {
        program.reportToken(place.unit, id, place.token, {"sym", name})
    }
}

// Returns the name of a stack variable, and where the source gives it.
private func nameOfSlot(program: *Program, function, slot: u32)->struct {text: string, position: u32}
{
    let marks = program.marksOf(function)
    for ref inst in program.module.functions[function].code where slot != NoValue and inst.op == .SlotAddress and inst.a == slot
    {
        for ref mark in marks.places where mark.value == inst.dst and mark.name != 0
        {
            return {program.names.get(mark.name), mark.position}
        }
    }

    return {"", NoValue}
}
