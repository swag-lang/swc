#global internal
#global namespace Semantic

using Core

// Tells which parameters each region can come from, all regions at once. Most of what a function writes breaks no clause: this says so
// without a search for each write.

// Parameters past this one share its bit.
const LastParam = 60_u32
const GlobalBit = 1_u64 << 61     // A global variable, whose view a result has to say
const MadeBit   = 1_u64 << 62     // An object that the function made
const OwnBit    = 1_u64 << 63     // A variable of the function, or a parameter that belongs to it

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
            .rootsOf[2 * i] = rootBitOf(region.flags, region.root) | (region.isMade ? MadeBit : 0_u64)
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
            .graph.steps   += .leadingStart[region + 1] - .leadingStart[region]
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
            let bits = .rootsOf[2 * region + isShown] & ~(OwnBit | MadeBit | GlobalBit)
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

    // Returns whether an object can be one that the function made, or be in one.
    private mtd isMade(region: u32)->bool
    {
        if not .hasRoots
        {
            .readRoots()
        }

        return .rootsOf[2 * region] & MadeBit != 0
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
            // The callers know that the value goes in a place, and not that it goes behind an object.
            if store.behind == .Nothing
            {
                return .Right
            }
        }

        var isHidden: bool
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
                let known = placeOf(.program, info, written)
                if store.behind == .Nothing or place.count == 1 and .isTied(store, place.type, [.typedPlace(ref known)])
                {
                    return .Right
                }

                isHidden = true
            }
        }

        return isHidden and store.behind == .Several ? .Escapes : .Missing
    }

    // Returns whether the callers know what a place of a type keeps, when a store puts it behind an object that the function made.
    //
    // They read the clause without this function: the objects that the place shows have the views that the place cannot have itself, and
    // nothing says more. It is what [[Compiler.Semantic.MemoryChecker.keepBehind]] does.
    private mtd isTied(store: *const MemoryStore, type: TypeId, places: [..] const MemoryPlace)->bool
    {
        if store.behind == .Nothing
        {
            return true
        }

        if store.behind == .Several or store.type == Native.Invalid or type == Native.Invalid
        {
            return false
        }

        let types = ref .program!.types
        if TypeTable.isAddress(types.storageKind(type)) and types.plainOf(.types.targetOf(type)) == types.plainOf(store.maker)
        {
            // The clause names the address of the object.
            return true
        }

        var shown: Array!{TypeId}
        .listShown(type, ref shown, 0)
        for item in shown where types.plainOf(item) == types.plainOf(store.maker)
        {
            return not .canShowOne(shown.toSlice(), places)
        }

        return false
    }

    // Returns whether an address of an object of these types can show one of these places, or what they show.
    private mtd canShowOne(shown: [..] const TypeId, places: [..] const MemoryPlace)->bool
    {
        for ref place in places
        {
            if place.type == Native.Invalid or place.bytes != Native.Invalid
            {
                return true
            }

            for item in shown where item != Native.Invalid
            {
                if .types.holds(place.type, item) or .types.leadsTo(place.type, item)
                {
                    return true
                }
            }
        }

        return false
    }

    // Finds a place that a clause of the function names, with its type.
    private mtd typedPlace(place: *const StrictPlace)->MemoryPlace
    {
        var result = .resolveKnown(place)
        if place.count != 0
        {
            result.type = place.type
        }
        else if place.root == .Global
        {
            result.type = .program!.symbols[place.index].type
        }

        return result
    }

    // Lists what the views of a value show, with those of what it owns.
    private mtd listShown(type: TypeId, shown: *Array!{TypeId}, depth: u32)
    {
        var words: Array!{AddressWord}
        .listWords(type, 0, ref words)
        for word in words
        {
            if word.use != .Owned
            {
                shown.add(word.target)
            }
            else if word.target != Native.Invalid and depth < MaxDepth and .types.hasView(word.target)
            {
                .listShown(word.target, shown, depth + 1)
            }
        }
    }

    // Returns whether the callers know that the result shows what a store puts behind an object that the function made: none of the places
    // that the signature gives can have such an object.
    private mtd isTiedByResult(store: *const MemoryStore, places: [..] const MemoryPlace)->bool
    {
        if store.behind == .Several or store.type == Native.Invalid
        {
            return false
        }

        return not .canShowOne([store.maker], places)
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
    if flags == .Global and root != 0
    {
        result |= GlobalBit
    }

    if flags & .Param
    {
        result |= 1_u64 << Math.min(root, LastParam)
    }

    return result
}
