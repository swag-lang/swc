#global internal
#global namespace Semantic

using Core

// Tells which parameters each region can come from, all regions at once. Most of what a function writes breaks no clause: this says so
// without a search for each write.

// Parameters past this one share its bit.
private const LastParam = 62_u32
private const OwnBit    = 1_u64 << 63     // A variable of the function, or a parameter that belongs to it

// Tells what a clause says of a view that a function keeps.
enum KeepAnswer: u8
{
    Right
    Escapes     // The place is a part of the same parameter
    Missing     // It needs a clause
}

impl MemoryChecker
{
    // Finds the parameters that each region leads to: alone, and behind something that shows what comes before.
    //
    // It goes back from each parameter, through the same links as [[Compiler.Semantic.MemoryChecker.climb]].
    private mtd readRoots()
    {
        .hasRoots = true
        if not .hasLeading
        {
            .readLeading()
        }

        let count = .graph.regions.count
        reset(ref .rootsOf, 2 * count, 0_u64)
        for ref region, i in .graph.regions where .graph.ups[i] == i
        {
            .rootsOf[2 * i] = rootBitOf(region.flags, region.root)
            var other = region.firstAlias
            while other != NoValue
            {
                let named = ref .graph.aliases[other]
                .rootsOf[2 * i] |= rootBitOf(named.flags, named.root)
                other = named.next
            }
        }

        .queue.clear()
        reset(ref .isQueued, 2 * count, false)
        for i in 2 * count where .rootsOf[i] != 0
        {
            .isQueued[i] = true
            .queue.add(cast(u32, i))
        }

        while not .queue.isEmpty()
        {
            let way     = .queue.popBack()
            let region  = way / 2
            let isShown = way % 2
            let bits    = .rootsOf[way]
            .isQueued[way] = false
            .graph.steps += .leadingStart[region + 1] - .leadingStart[region]
            for i in .leadingStart[region] until .leadingStart[region + 1]
            {
                let back = .leading[i] | isShown
                if bits & ~.rootsOf[back] == 0
                {
                    continue
                }

                .rootsOf[back] |= bits
                if not .isQueued[back]
                {
                    .isQueued[back] = true
                    .queue.add(back)
                }
            }
        }
    }

    // Returns whether the value that a store writes is a parameter, whatever region it has: the search has the answer at once then.
    private mtd isOfParam(store: *const MemoryStore)->bool => store.base != NoValue and .paramOf(.sourceOf(store.base), 0) != NoValue

    // Returns whether a store may show a variable of the function, that nothing else shows on the way.
    private mtd canBeOwn(store: *const MemoryStore)->bool
    {
        if not .hasRoots
        {
            .readRoots()
        }

        return .isOfParam(store) or .rootsOf[2 * .graph.find(store.source)] & OwnBit != 0
    }

    // Returns whether a store may put something wrong in a parameter, a global or an error. When not, no search has to tell what it is.
    private mtd canBeWrong(store: *const MemoryStore, goal: *const MemoryRoot)->bool
    {
        if .isOfParam(store)
        {
            return true
        }

        let region = .graph.find(store.source)
        for isShown in 2_u32
        {
            let bits = .rootsOf[2 * region + isShown] & ~OwnBit
            if bits >> LastParam != 0
            {
                return true
            }

            for index in LastParam where bits & 1_u64 << index != 0
            {
                if goal.flags == .Result
                {
                    if not .isHandedOver(index)
                    {
                        return true
                    }

                    continue
                }

                let answer = .answerOf(store, goal, index, isShown != 0)
                if answer != .Right and not .toldStores.contains(keyOfAnswer(store, goal, index, answer))
                {
                    return true
                }
            }
        }

        return false
    }

    // Returns whether a value that a parameter received was handed over: it goes with what it shows.
    private mtd isHandedOver(index: u32)->bool
    {
        let info = unwrap .info
        if index >= info.paramCount
        {
            return false
        }

        let param = ref .program!.params[info.firstParam + index]
        return param.isMove or param.isForward
    }

    // Tells whether the function can keep what a parameter shows at a place.
    private mtd answerOf(store: *const MemoryStore, goal: *const MemoryRoot, index: u32, isShown: bool)->KeepAnswer
    {
        let signature = .signatures!.of(.index)
        let info      = unwrap .info
        if info.isClosure and (goal.flags & .Param and goal.index == info.paramCount or index == info.paramCount)
        {
            // Two captures are two things, as two parameters are.
            return .Right
        }

        if goal.flags & .Param and goal.index == index
        {
            return isShown or .selfAccepted.contains(selfKeyOf(store, .graph.find(store.target.region), .graph.find(store.source))) ? .Right : .Escapes
        }

        if .isHandedOver(index)
        {
            return .Right
        }

        for ref clause in signature.clauses where clause.kind == .Keeps
        {
            let subject = ref clause.subject
            let place   = placeOf(unwrap .program, info, subject)
            let isGoal  = place.root == .Param and goal.flags & .Param and place.index == goal.index or place.root == .Global and goal.flags == .Global and place.index == goal.index
            if not isGoal or
               place.count == 0 and
               goal.shown != NoValue and
               place.root == .Param or
               place.count != 0 and
               (goal.first == AnyOffset or
                goal.first < place.steps[0].first or
                goal.size == WholeSize or
                goal.first + goal.size > place.steps[0].first + place.steps[0].size)
            {
                continue
            }

            for ref written in rangeOf(ref .program.clausePlaces, clause.firstPlace, clause.placeCount) where written.root == .Param and written.index == index
            {
                return .Right
            }
        }

        return .Missing
    }
}

// Names a mistake of a store: the other ones of the same instruction that make it need no search.
func keyOfAnswer(store: *const MemoryStore, goal: *const MemoryRoot, index: u32, answer: KeepAnswer)->u64
{
    return mixed(mixed(cast(u64, store.at) << 32 | goal.index, cast(u64, index) << 32 | cast(u8, goal.flags)), cast(u8, answer))
}

private func rootBitOf(flags: RegionFlags, root: u32)->u64
{
    var result = flags & .Local or flags & .Given ? OwnBit : 0_u64
    if flags & .Param
    {
        result |= 1_u64 << Math.min(root, LastParam)
    }

    return result
}
