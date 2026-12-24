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

// Reports the blocks that are used, or released again, after their release.
//
// `groups` holds the functions of the program, each one after those that it calls.
func reportReleases(program: *Program, groups: *const CallGroups, isWrong: *const Array!{bool})
{
    let count = program.module.functions.count
    var follower: ReleaseFollower
    follower.program = program
    follower.isWrong = isWrong
    follower.summaries.resize(count + program.module.hosts.count)
    fixReleases(program, ref follower.summaries)
    follower.lost.resize(count)
    follower.isTried.resize(count)
    for ref code, i in program.module.functions where findsContext(code)
    {
        follower.isTried[i] = true
        follower.summaries[i].isKnown = true
    }

    // The checks of the values that a call uses only look at the addresses that they receive.
    follower.isWatcher.resize(count)
    for function in borrowChecks(program)
    {
        follower.isWatcher[function]         = true
        follower.isTried[function]           = true
        follower.summaries[function].isKnown = true
    }

    for ref symbol in program.symbols where symbol.kind == .Global and symbol.state == .Done and symbol.value.type != Native.Invalid
    {
        follower.uses.variables.add({symbol.value.bits, symbol.value.bits + program.types.sizeOf(symbol.type)})
    }

    follower.analyzer.module = ref program.module
    follower.analyzer.uses   = ref follower.uses
    follower.uses.watchers   = follower.isWatcher
    follower.groups          = groups
    follower.groupOf.resize(count)
    for i in groups.starts.count - 1
    {
        for j in groups.starts[i] until groups.starts[i + 1]
        {
            follower.groupOf[groups.functions[j]] = cast(u32, i)
        }
    }

    for i in groups.starts.count - 1
    {
        follower.follow(groups.functions.toSlice()[groups.starts[i] until groups.starts[i + 1]])
    }
}

// Returns whether a function only looks for the context of the thread, which changes nothing that the program sees.
private func findsContext(function: *const IrFunction)->bool
{
    return function.isOpening or
           function.name == "Swag.__getContext" or
           function.name == "Swag.__contextOf"
}

// What is known of the functions of a program while they are followed, each one after those that it calls.
private struct ReleaseFollower
{
    program:   maybe *Program
    isWrong:   maybe *const Array!{bool}
    summaries: Array!{ReleaseSummary}
    lost:      Array!{bool}     // Functions that always leave with an error
    isTried:   Array!{bool}     // Functions whose code was looked at
    isWatcher: Array!{bool}     // Functions that check the program, and change nothing that it sees
    groups:    maybe *const CallGroups
    groupOf:   Array!{u32}     // Group of each function, by index in `groups`
    analyzer:  ReleaseAnalyzer
    uses:      VariableUses
}

private impl ReleaseFollower
{
    // Follows the functions of a group, when one of them releases something.
    mtd follow(group: [..] const u32)
    {
        for function in group where .mustFollow(function)
        {
            for item in group
            {
                .followSmall(item)
            }

            .judge(group)
            return
        }
    }

    // Returns whether a function releases something that its own code, or the one of its callers, can still use.
    mtd const mustFollow(function: u32)->bool
    {
        let program = unwrap .program
        for ref request in program.marks[function].requests where request.kind == .Release
        {
            return true
        }

        for ref inst in program.module.functions[function].code where inst.op == .Call or inst.op == .CallHost
        {
            let target = inst.op == .CallHost ? program.module.functions.count + inst.a : cast(u64, inst.a)
            if not .summaries[target].releases.isEmpty()
            {
                return true
            }
        }

        return false
    }

    // Looks at the small functions that a function calls, which can only hand over what they receive.
    mtd followSmall(function: u32)
    {
        const MaxSmall = 48
        let program = unwrap .program
        for ref inst in program.module.functions[function].code where inst.op == .Call and not .isTried[inst.a]
        {
            // Those that call each other are only known together.
            let known   = unwrap .groups
            let number  = .groupOf[inst.a]
            let group   = known.functions.toSlice()[known.starts[number] until known.starts[number + 1]]
            var isSmall = true
            for item in group
            {
                let code = ref program.module.functions[item]
                .isTried[item] = true
                .lost[item]    = alwaysFails(code, ref program.marks[item])
                isSmall        = isSmall and code.code.count <= MaxSmall
            }

            if isSmall
            {
                for item in group
                {
                    .followSmall(item)
                }

                .judge(group)
            }
        }
    }

    // Judges the functions of a group. Those that call each other are judged again until nothing changes, and
    // nothing is known of them when that takes too long.
    mtd judge(all: [..] const u32)
    {
        const MaxTurns = 4
        let program = unwrap .program
        var group: Array!{u32}
        for function in all where not .isWatcher[function] and not findsContext(ref program.module.functions[function])
        {
            group.add(function)
        }

        for function in group
        {
            .isTried[function] = true
            if program.module.functions[function].code.isEmpty() or (unwrap .isWrong)[function]
            {
                return
            }
        }

        for function in group
        {
            .summaries[function] = {isKnown: true, isNever: true}
        }

        for MaxTurns
        {
            var isDone = true
            for function in group
            {
                if not .analyzer.analyze(ref program.module.functions[function], ref program.marks[function], ref .summaries, ref .lost)
                {
                    .forget(group.toSlice())
                    return
                }

                var found: ReleaseSummary = .analyzer.summary
                keepShown(program, function, ref found)
                isDone = isDone and found.isLike(ref .summaries[function])
                .summaries[function] = found
                if group.count == 1 and not .callsItself(function)
                {
                    reportFindings(program, function, ref .analyzer.findings)
                    return
                }
            }

            if isDone
            {
                for function in group where .analyzer.analyze(ref program.module.functions[function], ref program.marks[function], ref .summaries, ref .lost)
                {
                    reportFindings(program, function, ref .analyzer.findings)
                }

                return
            }
        }

        .forget(group.toSlice())
    }

    mtd const callsItself(function: u32)->bool
    {
        for ref inst in (unwrap .program).module.functions[function].code where inst.op == .Call and inst.a == function
        {
            return true
        }

        return false
    }

    mtd forget(group: [..] const u32)
    {
        for function in group
        {
            .summaries[function] = {}
        }
    }
}

// Keeps what the callers of a function learn that it releases.
//
// A type that ends its own values can release a field under conditions of its own. Its callers only learn of the
// fields that the program marks with `Swag.Owns`.
private func keepShown(program: *Program, function: u32, summary: *ReleaseSummary)
{
    var count = 0_u64
    for i in summary.releases.count
    {
        var item = summary.releases[i]
        if isShown(program, function, ref item)
        {
            summary.releases[count] = item
            count += 1
        }
    }

    summary.releases.resize(count)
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
private func alwaysFails(code: *const IrFunction, marks: *const KeptMarks)->bool
{
    if marks.failures.count == 0
    {
        return false
    }

    for ref inst, i in code.code where inst.op == .Return and not Slice.contains(marks.failures, cast(u32, i))
    {
        return false
    }

    return true
}

private func reportFindings(program: *Program, function: u32, findings: *const Array!{ReleaseFinding})
{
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
private func nameOfSlot(program: *Program, function, slot: u32)->{text: string, position: u32}
{
    let marks = ref program.marks[function]
    for ref inst in program.module.functions[function].code where slot != NoValue and inst.op == .SlotAddress and inst.a == slot
    {
        for ref mark in marks.places where mark.value == inst.dst and mark.name != 0
        {
            return {program.names.get(mark.name), mark.position}
        }
    }

    return {"", NoValue}
}
