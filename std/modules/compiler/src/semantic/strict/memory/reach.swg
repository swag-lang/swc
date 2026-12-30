#global internal
#global namespace Semantic

using Core

// Which closures the code can find from a place. Two addresses can show the same storage without the same region: a choice between two
// variables, a part that a function gave, an element of a list. What was put behind one of them is found behind the others too.

// Holds a part of a region where a search looks for closures.
struct CodeStep
{
    region: u32
    first:  u64
    size:   u64
}

// Tells how something leads to a region.
enum CodeBackKind: u8
{
    Part     // The other region is a part of it
    Kept     // Calls put there a closure, by its index in `kept`
}

// Holds something that leads to a region.
struct CodeBack
{
    region: u32     // The other one
    kind:   CodeBackKind
    first:  u64
    size:   u64
}

// Holds a place that a call receives, with the closures that it can then run.
struct CodeRun
{
    at:          u32
    given:       u32     // Its parameter, or `NoValue`
    region:      u32
    first:       u64
    size:        u64
    isParamCall: bool    // An unresolved call reads this closure field itself
}

// Holds a known closure copied into a field of an object that a parameter shows.
struct ParamCodeWrite
{
    at:       u32
    function: u32
    target:   MemoryClosure
    source:   MemoryClosure
}

// Source of a capture of a closure whose code comes from a result.
struct ReturnedCapture
{
    code:   u32
    at:     u32
    source: MemoryPlace
}

// Holds what a search found.
struct CodeFound
{
    first: u32
    count: u32
}

// Searches the closures of places. What it reads of the graph is kept as long as this does not change.
struct CodeSearch
{
    steps:     Array!{CodeStep}
    seen:      MarkTable     // The parts that were already looked at
    backs:     Array!{CodeBack}
    backStart: Array!{u32}     // By region: where its own ones start in `backs`
    next:      Array!{u32}
    state:     u64     // Grows with the graph: what it was when `backs` was read, or 0
    runs:      Array!{CodeRun}
    paramWrites: Array!{ParamCodeWrite}
    returnedCaptures: Array!{ReturnedCapture}
    writeOnlySlots: MarkTable     // By stack slot: all uses are whole writes, or zero
    madeAt:    MarkTable     // By function: the first instruction that makes a closure of it
    lists:     HashTable!{u64, CodeFound}     // By place: what the last searches found, as long as `backs` holds
    listed:    Array!{MemoryClosure}
    loops:     Array!{u32}     // By instruction: the end of the loops that it is in, or 0
}

// Tells that what a value owned goes to another one, with its closures.
struct ClosureList
{
    into: u32
    from: u32
}

// Tells that a closure goes where the types do not say that something is shown.
struct HiddenCode
{
    at:    u32
    place: MemoryPlace     // Where it comes from
    goal:  MemoryPlace     // Where it goes, when this is known
    isAny: bool            // Any place is meant, and it matters only when others can reach it
}

// Returns whether addresses are the ones of a value that has a closure.
func hasClosureWord(words: [..] const AddressWord)->bool
{
    for word in words where word.use == .View and word.type == Native.Invalid
    {
        return true
    }

    return false
}

impl MemoryChecker
{
    // Lists the closures that a part of a region has, or leads to.
    private mtd findClosures(start: u32, first, size: u64, found: *Array!{MemoryClosure})
    {
        let search = ref .codeSearch
        .readBacks()
        search.steps.clear()
        search.seen.clear()
        .addCodeStep({.graph.find(start), first, size})
        var at = 0_u64
        while at < search.steps.count and not .graph.isOver()
        {
            let step = search.steps[at]
            at += 1
            .graph.steps += 1
            .readCodeWords(ref step, found)
            .followCodeLinks(ref step, found)
        }
    }

    // Reads the addresses of a place: the closures are found, and the others can lead to one.
    private mtd readCodeWords(step: *const CodeStep, found: *Array!{MemoryClosure})
    {
        for word in .graph.wordsOf(step.region)
        {
            let item   = .graph.words[word]
            let target = .graph.find(item.target)
            if not meets(item.offset, 8, step.first, step.size)
            {
                continue
            }

            if .graph.regions[target].firstCode != NoValue
            {
                if not .areKept(step.region, item.offset, target) or
                   (not .codeSearch.returnedCaptures.isEmpty() and .graph.hasUnknownCode(target))
                {
                    addClosure(found, {step.region, item.offset})
                }
            }
            else if item.use != .None
            {
                .addCodeStep({target, 0, WholeSize})
            }
        }
    }

    // Returns whether calls put there each closure that a code can be. Those captured something of their own, and the place has it mixed.
    private mtd areKept(region: u32, offset: u64, code: u32)->bool
    {
        for function in .functionsOf(code)
        {
            var isKept: bool
            for ref kept in .kept where .graph.find(kept.shown) == region and kept.first == offset
            {
                let word = .codeAt(kept.closure.region, kept.closure.first)
                isKept = isKept or word != NoValue and Slice.contains(.functionsOf(.graph.find(.graph.words[word].target)).toSlice(), function)
            }

            if not isKept
            {
                return false
            }
        }

        return true
    }

    // Follows what ties a place to the other regions that can be the same storage.
    private mtd followCodeLinks(step: *const CodeStep, found: *Array!{MemoryClosure})
    {
        // An address without a type can be the code of a closure: who has the same one has this closure.
        let isCode = .graph.regions[step.region].type == Native.Invalid
        for at in .graph.linksOf(step.region)
        {
            let link = .graph.links[at]
            if link.kind == .Inside or link.kind == .Shown and isCode
            {
                .addCodeStep({.graph.find(link.region), link.first, link.size})
            }
        }

        let search = ref .codeSearch
        if step.region + 1 >= search.backStart.count
        {
            return
        }

        for i in search.backStart[step.region] until search.backStart[step.region + 1]
        {
            let back = search.backs[i]
            switch back.kind
            {
            case .Part where meets(back.first, back.size, step.first, step.size): .addCodeStep({back.region, 0, WholeSize})
            case .Kept: addClosure(found, .kept[back.region].closure)
            default:    break
            }
        }
    }

    // Adds a place to the search, once. A part has nothing to add to its whole region.
    private mtd addCodeStep(step: CodeStep)
    {
        let search = ref .codeSearch
        if step.size != WholeSize and search.seen.contains(mixed(mixed(step.region, 0), WholeSize))
        {
            return
        }

        if search.seen.add(mixed(mixed(step.region, step.first), step.size), 1)
        {
            search.steps.add(step)
        }
    }

    // Lists by region what leads to it, when the graph changed.
    private mtd readBacks()
    {
        let search = ref .codeSearch
        let state  = .graph.links.count + .graph.words.count + .graph.unions + .kept.count
        if search.state == state
        {
            return
        }

        search.state = state
        search.lists.clear()
        search.listed.clear()
        .graph.steps += .graph.links.count + .graph.regions.count
        let count = .graph.regions.count
        reset(ref search.backStart, count + 1, 0_u32)
        for isAdding in [false, true]
        {
            for ref region, i in .graph.regions where .graph.ups[i] == i
            {
                for at in .graph.linksFrom(region.firstLink)
                {
                    let link = .graph.links[at]
                    if link.kind == .Inside
                    {
                        search.addBack(.graph.find(link.region), {cast(u32, i), .Part, link.first, link.size}, isAdding)
                    }
                }
            }

            for ref kept, i in .kept
            {
                search.addBack(.graph.find(kept.shown), {cast(u32, i), .Kept, kept.first, 8}, isAdding)
            }

            if not isAdding
            {
                for i in count
                {
                    search.backStart[i + 1] += search.backStart[i]
                }

                search.next.opSet(search.backStart.toSlice())
                search.backs.resize(search.backStart[count])
            }
        }
    }
}

impl MemoryChecker
{
    // Returns what a place has or leads to, as in [[findClosures]]: the calls of a function often receive the same objects.
    private mtd closuresOf(region: u32, first, size: u64)->CodeFound
    {
        if .graph.codes.isEmpty() and .kept.isEmpty()
        {
            // The function has no closure whose code it knows.
            return {}
        }

        .readBacks()
        let search = ref .codeSearch
        let key    = mixed(mixed(.graph.find(region), first), size)
        if let known = search.lists.tryFind(key)
        {
            return known.value
        }

        var found: Array!{MemoryClosure}
        .findClosures(region, first, size, ref found)
        let result = CodeFound{cast(u32, search.listed.count), cast(u32, found.count)}
        search.listed.add(found.toSlice())
        search.lists.add(key, result)
        return result
    }

    // Reads what the calls do with the closures that they can reach. Only the whole code tells where each closure can be.
    private mtd runClosures()
    {
        let search = ref .codeSearch
        if .graph.codes.isEmpty() or search.runs.isEmpty()
        {
            return
        }

        .readLoops()

        // Each search ends before the first closure runs: this adds events, and the places stay the same.
        var lists: Array!{MemoryClosure}
        var ends:  Array!{u64}
        for ref run in search.runs
        {
            if not run.isParamCall
            {
                let found = .closuresOf(run.region, run.first, run.size)
                lists.add(rangeOf(ref search.listed, found.first, found.count))
            }

            ends.add(lists.count)
        }

        let writes = search.paramWrites.count
        var at: u64
        for i in search.runs.count
        {
            let run = search.runs[i]
            if run.isParamCall
            {
                .runParamAliases(ref run, writes)
            }

            while at < ends[i]
            {
                .runAt(ref run, lists[at])
                at += 1
            }
        }
    }

    // Two pointer parameters of the same type can show one object. Include the effects of earlier writes to this field, without
    // identifying the code of the indirect call or using the result of a possible callee.
    private mtd runParamAliases(run: *const CodeRun, writes: u64)
    {
        let start = .graph.find(run.region)
        if not .isParameterClosure(start, run.first)
        {
            return
        }

        let type = .graph.regions[start].type
        for i in writes where not .graph.isOver()
        {
            .graph.steps += 1
            let written = .codeSearch.paramWrites[i]
            let other   = .graph.find(written.target.region)
            let origin  = .graph.find(written.source.region)
            if other != start and .graph.regions[other].type == type and written.target.first == run.first and
               .canFollow(written.at, run.at) and .isParameterClosure(other, run.first) and
               .graph.regions[origin].flags == .Local and .graph.isOne(origin)
            {
                .current = run.at
                .runClosure(run.at, written.function, ref written.source, NoValue)
            }
        }
    }

    // Reads what a closure that a call can reach does there.
    private mtd runAt(run: *const CodeRun, closure: MemoryClosure)
    {
        let target = .codeOf(ref closure)
        if target == NoValue or not .graph.isKnownCode(target)
        {
            .endCaptured(run.at, MemoryPlace{region: closure.region, first: closure.first, size: ClosureSize}, hasLoops: true)
        }

        if target == NoValue
        {
            return
        }

        .current = run.at
        for function in .functionsOf(target) where .isMadeBefore(function, run.at)
        {
            .runClosure(run.at, function, closure, run.given)
        }
    }

    // Returns whether a closure of a function can be there when an instruction runs.
    private mtd const isMadeBefore(function, at: u32)->bool
    {
        let made = .codeSearch.madeAt.find(function)
        return made == Swag.U64.Max or made <= at or made < .codeSearch.loops[at]
    }

    // Finds the end of what the code can do after each instruction by going back.
    private mtd readLoops()
    {
        let code  = unwrap .code
        let loops = ref .codeSearch.loops
        reset(loops, code.code.count, 0_u32)
        for ref block, b in code.blocks
        {
            let last = block.first + block.count - 1
            for goal in successorsOf(ref code.code[last]) where goal <= b
            {
                let start = code.blocks[goal].first
                loops[start] = Math.max(loops[start], cast(u32, last + 1))
            }
        }

        // Two loops that have an instruction in common are one.
        var first: u64
        while first < loops.count
        {
            var last = cast(u64, loops[first])
            var i    = first
            while i < last
            {
                last = Math.max(last, cast(u64, loops[i]))
                i    += 1
            }

            for k in first until last
            {
                loops[k] = cast(u32, last)
            }

            first = Math.max(first + 1, last)
        }
    }
}

impl CodeSearch
{
    // Forgets the last function.
    mtd start()
    {
        .state = 0
        .runs.clear()
        .paramWrites.clear()
        .returnedCaptures.clear()
        .writeOnlySlots.clear()
        .madeAt.clear()
    }

    // Counts what leads to a region, then puts it at its place.
    private mtd addBack(goal: u32, back: CodeBack, isAdding: bool)
    {
        if not isAdding
        {
            .backStart[goal + 1] += 1
            return
        }

        .backs[.next[goal]] = back
        .next[goal]         += 1
    }
}

// Adds a closure that is not in the list yet.
private func addClosure(found: *Array!{MemoryClosure}, closure: MemoryClosure)
{
    for ref item in found where item.region == closure.region and item.first == closure.first
    {
        return
    }

    found.add(closure)
}
