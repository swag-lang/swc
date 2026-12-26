#global internal
#global namespace Semantic

using Core

// What the analyses of the views and of the releases found in the functions of the imported modules, for the programs that
// start from them.
//
// What they find in a function comes from its code, from the functions that it calls, and from the constants that it reads.
// It is the same in every program that did not change one of these.
struct KeptJudgments
{
    private
    {
        summaries: Array!{CallSummary}
        releases:  Array!{ReleaseSummary}     // Those that are known, one after the other
        released:  Array!{u32}     // Place of each function there plus one, or zero
        facts:     Array!{JudgedFunction}
        droppers:  Array!{u32}           // As in [[Compiler.BorrowSummaries]]
        read:      Array!{ReadPlace}     // Those of one function follow each other
        writer:    SummaryWriter         // Holds the lists of the summaries
    }
}

// What must be the same in a program for the result to be the one of a function.
private struct JudgedFunction
{
    code:       u64      // Address of its code
    place:      u32      // Its number in the order of the groups
    groupSize:  u32      // Number of functions of its group
    firstRead:  u32      // Place in the list plus one, or zero when it read nothing
    isWhole:    bool     // No mistake was found, and nothing else than what is here counts
    isLost:     bool     // As in [[Compiler.Semantic.KnownReleases]]
    isFollowed: bool     // The releases of its group are followed
    isSmall:    bool     // Those of a group like this one are, once a function that releases something calls it
}

// What the analysis of a function found besides its code.
private struct ReadPlace
{
    offset: u64     // In the data, the type of a [[Compiler.ViewQuery]], or a function
    value:  u64     // The bytes there, the number that the address leads to, the hash of the answer, or a [[CalleeState]]
    viewer: u32     // The one of the query, the function that is called, or `NoValue`
    kind:   ReadKind
    isLast: bool     // The next one is for another function
}

private enum ReadKind: u8
{
    Number
    Data
    Function
    Variable     // The program can change it
    Answer
    Callee
    Write     // Whether a call can change a variable
}

// What the analysis of a function can use of another one that its code does not call by its name.
private enum CalleeState: u64
{
    Changed     // It comes before, and is to be judged again
    Judged
    Later     // It comes after, and nothing is known of it
}

// What an analysis read, to be kept.
struct JudgmentNotes
{
    read: Array!{NotedPlace}
}

#[Swag.Operators(opEquals, opCompare)]
struct NotedPlace
{
    function: u32     // The one whose analysis read this
    kind:     NoteKind
    viewer:   u32     // As in [[Compiler.Semantic.ReadPlace]]
    offset:   u64
}

private enum NoteKind: u8
{
    Place     // Of the data
    Query
    Callee
    Write
}

impl JudgmentNotes
{
    // Notes what the last analysis of a function used besides its calls.
    mtd add(function: u32, analyzer: *const BorrowAnalyzer)
    {
        for offset in analyzer.table.read
        {
            .read.add({function, .Place, NoValue, offset})
        }

        for query in analyzer.table.queries
        {
            .read.add({function, .Query, query.viewer, query.type})
        }

        for callee in analyzer.table.found
        {
            .read.add({function, .Callee, NoValue, callee})
        }
    }

    // Notes what the last analysis of the releases of a function asked.
    mtd addWrites(function: u32, analyzer: *const ReleaseAnalyzer)
    {
        for ref asked in analyzer.asked
        {
            .read.add({function, .Write, asked.function, asked.offset})
        }
    }
}

impl KeptJudgments
{
    mtd const isEmpty()->bool => .facts.isEmpty()

    // Keeps what is known of the functions of a program, and sorts `notes`.
    mtd keep(program: *Program, order: *const CallGroups, known: *const BorrowSummaries, releases: *KnownReleases, notes: *Array!{NotedPlace})
    {
        let count = program.module.functions.count
        .facts.resize(count)
        .summaries.reserve(count)
        .released.resize(count)
        .droppers.add(known.droppers.toSlice())
        for function in count
        {
            .summaries.add(.writer.copy(ref known.records[function]))
            .facts[function] = {
                code: cast(u64, program.module.functions[function].code.storage()),
                isWhole: not releases.isWrong[function],
                isLost: releases.lost[function],
                isFollowed: releases.isFollowed(known.groupOf[function])}
            if releases.summaries[function].isKnown
            {
                .releases.add(copyOf(ref releases.summaries[function]))
                .released[function] = cast(u32, .releases.count)
            }
        }

        for group in order.starts.count - 1
        {
            let list = order.groupAt(cast(u32, group))
            for function, i in list
            {
                .facts[function].place     = order.starts[group] + cast(u32, i)
                .facts[function].groupSize = cast(u32, list.count)
                .facts[function].isSmall   = hasSmallCode(program, list)
            }
        }

        var answers: Answers
        notes.sort()
        for ref note, i in deref notes
        {
            let isFirst = i == 0 or notes[i - 1].function != note.function
            if not isFirst and notes[i - 1] == note
            {
                continue
            }

            if isFirst
            {
                .facts[note.function].firstRead = cast(u32, .read.count) + 1
                if i != 0
                {
                    .read.backPtr().isLast = true
                }
            }

            switch note.kind
            {
            case .Place:  .read.add(readAt(program, known, note.offset))
            case .Query:  .read.add(answers.find(program, known, {note.viewer, note.offset}))
            case .Callee: .read.add(readCallee(known, note.offset, note.function))
            case .Write:  .read.add(readWrite(program, releases, note.viewer, note.offset))
            }
        }

        if not .read.isEmpty()
        {
            .read.backPtr().isLast = true
        }
    }

    // Returns whether a group of functions of a program gives the same result, provided that those that it calls do.
    mtd const fits(program: *Program, known: *const BorrowSummaries, releases: *KnownReleases, group: [..] const u32, answers: *Answers)->bool
    {
        if group[0] >= .facts.count
        {
            return false
        }

        let first = .facts[group[0]].place
        for function, i in group
        {
            if function >= .facts.count
            {
                return false
            }

            // The functions that call each other are analyzed in their order.
            let fact = ref .facts[function]
            if not fact.isWhole or
               fact.groupSize != group.count or
               fact.place != first + i or
               fact.code != cast(u64, program.module.functions[function].code.storage()) or
               .droppers[function] != known.droppers[function] or
               releases.isWrong[function] or
               not .readsSame(program, known, releases, function, answers)
            {
                return false
            }
        }

        return true
    }

    private mtd const readsSame(program: *Program, known: *const BorrowSummaries, releases: *KnownReleases, function: u32, answers: *Answers)->bool
    {
        let first = .facts[function].firstRead
        if first == 0
        {
            return true
        }

        for i in cast(u64, first) - 1 until .read.count
        {
            let item = ref .read[i]
            let now  = item.kind == .Answer
                       ? answers.find(program, known, {item.viewer, item.offset})
                       : item.kind == .Callee
                       ? readCallee(known, item.offset, function)
                       : item.kind == .Write
                       ? readWrite(program, releases, item.viewer, item.offset)
                       : readAt(program, known, item.offset)
            if now.kind != item.kind or now.value != item.value
            {
                return false
            }

            if item.isLast
            {
                break
            }
        }

        return true
    }

    // Returns whether the results of a group that was just judged are the same as those kept, although its code is not.
    mtd const isSame(program: *const Program, known: *const BorrowSummaries, releases: *const KnownReleases, group: [..] const u32)->bool
    {
        for function in group
        {
            let fact = ref .facts[function]
            if not fact.isWhole or
               fact.groupSize != group.count or
               fact.isLost != releases.lost[function] or
               fact.isSmall != hasSmallCode(program, group) or
               fact.isFollowed and
               not .hasReleases(releases, function) or
               .droppers[function] != known.droppers[function] or
               .summaries[function] != known.records[function]
            {
                return false
            }
        }

        return true
    }

    private mtd const hasReleases(releases: *const KnownReleases, function: u32)->bool
    {
        let place = .released[function]
        return place != 0 and
               releases.summaries[function].isKnown and
               .releases[place - 1].isLike(ref releases.summaries[function])
    }

    // Returns whether the program follows what a function releases as soon as something calls it.
    mtd const isFollowed(function: u32)->bool => .facts[function].isFollowed

    // Returns the number of functions, which are the first ones of the program.
    mtd const count()->u64 => .facts.count

    // Gives the result of a group to the analyses of a program.
    mtd const give(known: *BorrowSummaries, releases: *KnownReleases, group: u32, list: [..] const u32)
    {
        for function in list
        {
            if not known.records[function].isFixed
            {
                known.records[function] = .summaries[function]
            }

            if .released[function] != 0
            {
                releases.summaries[function] = .releases[.released[function] - 1]
            }

            releases.lost[function] = .facts[function].isLost
        }

        known.endGroup(group)
        if .facts[list[0]].isFollowed
        {
            releases.endGroup(group)
        }
    }
}

// Returns what `reader` can use of a function.
private func readCallee(known: *const BorrowSummaries, callee: u64, reader: u32)->ReadPlace
{
    // The functions of one group are judged together: the result of one of them only counts with those of the others.
    let group = known.groupOf[callee]
    let own   = known.groupOf[reader]
    let state = group > own ? CalleeState.Later : group == own or known.isEnded(group) ? CalleeState.Judged : CalleeState.Changed
    return {callee, cast(u64, state), NoValue, .Callee}
}

// Returns whether a call to `callee` can change a variable.
private func readWrite(program: *Program, releases: *KnownReleases, callee: u32, offset: u64)->ReadPlace
{
    return {offset, releases.uses.isLeftBy(ref program.module, callee, offset) ? 0 : 1, callee, .Write}
}

// What a program answers to each [[Compiler.ViewQuery]].
struct Answers
{
    private known: HashTable!{u64, u64}     // The hash of each answer
}

private impl Answers
{
    mtd find(program: *Program, summaries: *const BorrowSummaries, query: ViewQuery)->ReadPlace
    {
        let key    = cast(u64, query.viewer) << 40 | query.type & 0xFF_FFFF_FFFF
        let known  = .known.tryFind(key)
        var result = ReadPlace{query.type, 0, query.viewer, .Answer}
        if known != null
        {
            result.value = known.value
            return result
        }

        var offsets: Array!{u64}
        if query.answer(ref program.module, summaries, ref offsets)
        {
            offsets.add(offsets.count)
            result.value = Hash.xxHash64(cast([..] const u8, offsets.toSlice()))
        }

        .known.add(key, result.value)
        return result
    }
}

// Returns a copy whose lists are in the memory of the context, and not in the one of the lists that are copied.
private func copyOf(summary: *const ReleaseSummary)->ReleaseSummary
{
    var result: #returntype
    result.isKnown = summary.isKnown
    result.isWild  = summary.isWild
    result.isFresh = summary.isFresh
    result.hasPath = summary.hasPath
    result.isNever = summary.isNever
    result.result  = summary.result
    result.after   = summary.after
    result.releases.add(summary.releases.toSlice())
    result.writes.add(summary.writes.toSlice())
    result.exposed.add(summary.exposed.toSlice())
    result.held.add(summary.held.toSlice())
    result.stale.add(summary.stale.toSlice())
    return result
}

// Returns what is at a place of the data for the analyses.
private func readAt(program: *Program, known: *const BorrowSummaries, offset: u64)->ReadPlace
{
    if known.isVariable(offset)
    {
        return {offset, 0, NoValue, .Variable}
    }

    let function = known.functionAt(offset)
    if function != NoValue
    {
        return {offset, function, NoValue, .Function}
    }

    let target = known.targetAt(offset)
    if target != Swag.U64.Max
    {
        return {offset, target, NoValue, .Data}
    }

    let data  = ref program.module.data
    var value = 0_u64
    for i in offset until Math.min(offset + 8, data.count)
    {
        value |= cast(u64, data[i]) << cast(u32, (i - offset) * 8)
    }

    return {offset, value, NoValue, .Number}
}
