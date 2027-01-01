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
            .rootsOf[2 * i] = .bitsAt(cast(u32, i)) | (region.isMade ? MadeBit : 0_u64)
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

        // What a callee put in a variable, and that the caller has no way to, is an object that the function got as if it had made it.
        for ref region, i in .graph.regions where .graph.ups[i] == i and region.flags == .Zero
        {
            if .rootsOf[2 * i] == 0 and .rootsOf[2 * i + 1] & ~OwnBit == 0
            {
                .rootsOf[2 * i] = MadeBit
                .hasMade        = true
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
        // A declared clause says nothing of a sealed object, which keeps nothing of a caller.
        if .isOfParam(store) or .breaksSeal(store, goal)
        {
            return true
        }

        let region = .graph.find(store.source)
        if goal.flags & .Param and (.rootsOf[2 * region] | .rootsOf[2 * region + 1]) & GlobalBit != 0
        {
            return true
        }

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
                    if not .isParamHandedOver(index)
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

    // Returns whether a store in a parameter gives it a view that another part of the same parameter shows. The word that is written can show
    // the same thing again, by itself or by a new object, and the callers know enough then: once the thing ends, they refuse this word.
    //
    // The caller has one place for this word when it is in the parameter itself, or in what one field of it shows. Behind that, one region can
    // stand for several objects.
    private mtd bringsView(store: *const MemoryStore, param: u32)->bool
    {
        if store.isOfGlobal
        {
            return false
        }

        let isInside = store.wordRegion == NoValue
        let written  = .graph.find(isInside ? store.target.region : store.wordRegion)
        let first    = isInside ? store.target.first : store.wordFirst
        let size     = isInside ? store.target.size : 8_u64
        if first == AnyOffset or size == WholeSize or not .isOnePlace(written)
        {
            return true
        }

        .waysSeen.start(2 * .graph.regions.count)
        .waysList.clear()
        let source = .graph.find(store.source)
        discard .waysSeen.add(2 * source)
        .waysList.add(2 * source)
        var k = 0_u64
        while k < .waysList.count
        {
            let way  = .waysList[k]
            let item = ref .graph.regions[way / 2]
            k += 1
            if item.isOutline or
               item.firstAlias != NoValue or
               (item.isMixed or way % 2 != 0) and
               item.flags & .Param and
               item.root == param
            {
                return true
            }

            for at in .graph.linksFrom(item.firstLink)
            {
                let link   = .graph.links[at]
                let holder = .graph.find(link.region)
                .graph.steps += 1
                if link.kind != .Inside and link.kind != .Shown
                {
                    return true
                }

                // The word shows it itself, or by an object that the function made: another object in between was there before, and the callers know this one.
                let isNear = way % 2 == 0 or not item.isMixed and .isMade(way / 2)
                let isSame = link.kind == .Shown and isNear and holder == written and (link.first == first or meets(link.first, link.size, first, size))
                let next   = 2 * holder + (link.kind == .Shown ? 1_u32 : way % 2)
                if not isSame and .waysSeen.add(next)
                {
                    .waysList.add(next)
                }
            }
        }

        return false
    }

    // Returns whether a region is one object for the callers: the one that a parameter shows, or that one field of a parameter shows. The
    // elements of a block are several, and a caller can tell those of a small array apart.
    private mtd const isOnePlace(region: u32)->bool
    {
        let types = ref .program!.types
        let item  = ref .graph.regions[region]
        if item.isMixed or item.isLoose or item.firstAlias != NoValue
        {
            return false
        }

        if item.flags != .Zero
        {
            return item.flags == .Param and
                   item.root < .info!.paramCount and
                   types.kindOf(types.plainOf(.program.params[.info!.firstParam + item.root].type)) == .Pointer
        }

        let link = item.firstLink != NoValue ? .graph.links[item.firstLink] : RegionLink{}
        if item.firstLink == NoValue or link.next != NoValue or link.kind != .Shown
        {
            return false
        }

        let holder = ref .graph.regions[.graph.find(link.region)]
        return holder.flags == .Param and
               .isOnePlace(.graph.find(link.region)) and
               types.kindOf(types.plainOf(.typeAt(holder.type, link.first, link.size))) == .Pointer
    }

    // Returns whether a value that a parameter received was handed over: it goes with what it shows.
    private mtd isParamHandedOver(index: u32)->bool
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

        if goal.flags & .Param and goal.index == index and not isShown
        {
            return .selfAccepted.contains(selfKeyOf(store, .graph.find(store.target.region), .graph.find(store.source))) ? .Right : .Escapes
        }

        if .isParamHandedOver(index)
        {
            // The callers know that the value goes in the result and in the parameters that can have it, and nothing of a global or of what
            // is behind an object.
            let params = ref .program!.params
            let whole  = StrictPlace{root: .Param, index: index}
            if store.behind == .Nothing and
               .isWhatItNames(store, ref whole, isShown) and
               (goal.flags == .Result or goal.flags & .Param and .types.leadsTo(params[info.firstParam + goal.index].type, params[info.firstParam + index].type))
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

            for ref written in .program.placesOf(clause) where written.root == .Param and written.index == index
            {
                let known = placeOf(.program, info, written)
                // A clause that names the parameter itself again is about all that it leads to.
                let isWhole = known.count == 0 and goal.flags & .Param and goal.index == index
                if .isKnownAt(store, goal, ref place, [.typedPlace(ref known)]) and (isWhole or .isWhatItNames(store, ref known, isShown))
                {
                    return .Right
                }

                isHidden = isHidden or store.behind != .Nothing
            }
        }

        return isHidden and store.behind == .Several ? .Escapes : .Missing
    }

    // Returns whether the callers know, from the place that a clause names, that a store puts something there.
    //
    // They look in the place, in what it owns, and in the objects that its views show. Nothing says more, so a store further than these
    // objects is not said, nor one through another way to them.
    private mtd isKnownAt(store: *const MemoryStore, goal: *const MemoryRoot, place: *const StrictPlace, sources: [..] const MemoryPlace)->bool
    {
        if goal.shown == NoValue
        {
            return store.behind == .Nothing or place.count == 1 and .isTied(store, .typeInPlace(place, .graph.find(goal.region)), sources)
        }

        if store.behind != .Nothing or place.count == 0
        {
            return false
        }

        // The way to the place has one object at each step.
        let bit    = place.root == .Global ? GlobalBit : 1_u64 << Math.min(place.index, LastParam)
        var region = .graph.find(place.root == .Global ? .globalRegion(place.index) : .paramPlace[place.index].region)
        var first  = place.root == .Global ? 0_u64 : .paramPlace[place.index].first
        var ways: Array!{MemoryPlace}
        for k in place.count - 1
        {
            let word = .graph.wordOf(region, shifted(first, place.steps[k].first))
            if word == NoValue
            {
                return false
            }

            ways.clear()
            ways.add({region: region, first: shifted(first, place.steps[k].first), size: 8})
            region = .graph.find(.graph.words[word].target)
            first  = .graph.words[word].shift
            if not .isOnlyBehind(region, ref ways, bit)
            {
                return false
            }
        }

        let last   = place.steps[place.count - 1]
        let target = .graph.find(store.target.region)
        first = shifted(first, last.first)
        if target == region
        {
            return place.count > 1 and first != AnyOffset and store.target.first >= first and store.target.first < first + last.size
        }

        ways.clear()
        ways.add({region: region, first: first, size: last.size})
        .addOwnedWays(region, first, last.size, ref ways)
        if not .isOnlyBehind(target, ref ways, bit)
        {
            return false
        }

        var one = deref store
        one.behind = .One
        one.maker  = .graph.regions[target].type
        return .isTied(ref one, .typeInPlace(place, region), sources)
    }

    // Returns the type of what the callers look in, for a place of a region. The storage that a place owns is a part of it: a fact can name the
    // address of this storage alone, where a clause names the list.
    private mtd typeInPlace(place: *const StrictPlace, region: u32)->TypeId
    {
        if not TypeTable.isAddress(.program!.types.storageKind(place.type))
        {
            return place.type
        }

        let word = .graph.wordOf(region, place.steps[place.count - 1].first)
        return word != NoValue and .graph.words[word].use == .Owned ? .types.targetOf(place.type) : place.type
    }

    // Adds what a part of a region owns, with all that this owns.
    private mtd addOwnedWays(region: u32, first, size: u64, ways: *Array!{MemoryPlace})
    {
        for word in .graph.wordsOf(region)
        {
            let item = .graph.words[word]
            let next = .graph.find(item.target)
            .graph.steps += 1
            if item.use != .Owned or not meets(item.offset, item.size, first, size)
            {
                continue
            }

            var isKnown: bool
            for ref way in ways
            {
                isKnown = isKnown or way.region == next
            }

            if not isKnown
            {
                ways.add({region: next, first: 0, size: WholeSize})
                .addOwnedWays(next, 0, WholeSize, ways)
            }
        }
    }

    // Returns whether a region is an object that the views of some places show, and that `bit` leads to by no other way.
    private mtd isOnlyBehind(region: u32, ways: *const Array!{MemoryPlace}, bit: u64)->bool
    {
        if not .hasRoots
        {
            .readRoots()
        }

        if .bitsAt(region) & bit != 0
        {
            return false
        }

        for at in .graph.linksOf(region)
        {
            let link = .graph.links[at]
            let next = .graph.find(link.region)
            .graph.steps += 1
            if (.rootsOf[2 * next] | .rootsOf[2 * next + 1]) & bit == 0
            {
                continue
            }

            var isWay: bool
            for ref way in ways
            {
                isWay = isWay or
                        way.region == next and
                        (way.size == WholeSize or link.first != AnyOffset and link.first >= way.first and link.first < way.first + way.size)
            }

            if not isWay
            {
                return false
            }
        }

        return true
    }

    // Returns the bits of the parameters and globals that a region is.
    private mtd const bitsAt(region: u32)->u64
    {
        let item   = ref .graph.regions[region]
        var result = rootBitOf(item.flags, item.root)
        for other in chainOf(ref .graph.aliases, item.firstAlias)
        {
            let named = ref .graph.aliases[other]
            result |= rootBitOf(named.flags, named.root)
        }

        return result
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

impl MemoryChecker
{
    // Returns whether a store keeps what a clause names. The callers look there first, and only see what is behind when the object that
    // the clause names has nothing of the type that is kept.
    private mtd isWhatItNames(store: *const MemoryStore, place: *const StrictPlace, isShown: bool)->bool
    {
        let info  = unwrap .info
        let types = ref .program!.types
        let param = types.plainOf(.program.params[info.firstParam + place.index].type)
        let value = store.base != NoValue ? cast(u64, store.base) : store.named
        let from  = value <= Swag.U32.Max ? .sourceOf(cast(u32, value)) : value
        if place.count == 0 and (not isShown or from != Swag.U64.Max and .paramOf(from, 0) == place.index)
        {
            return true
        }

        let found = .resolveKnown(place)
        if found.region == NoValue
        {
            return false
        }

        // The objects that the clause names, and the places that have their addresses.
        var starts:  Array!{u32}
        var holders: Array!{u32}
        let known = place.count == 0 ? param : place.type
        let kind  = types.storageKind(known)
        if kind == .Closure and place.count == 1 and store.callee == NoValue and
           store.copiedWord != NoValue and store.copiedBase != NoValue and
           store.copiedBase == .paramPlace[place.index].base and
           .writes[store.copiedBase] == 0 and found.first != AnyOffset
        {
            // A direct field copy keeps precisely the word that this clause names.
            let offset = .graph.words[store.copiedWord].offset
            if offset != AnyOffset and offset >= found.first and offset - found.first < types.sizeOf(known) and
               .graph.wordOf(.graph.find(found.region), offset) == store.copiedWord
            {
                return true
            }
        }

        if isGenericValue(.program, info, place)
        {
            let held = .types.targetOf(known)
            var hasOne: bool
            if not .listHeld(.graph.find(found.region), held, store.type, ref starts, ref holders, ref hasOne, 0)
            {
                return true
            }

            if .hasPart(held, store.type)
            {
                starts.add(.graph.find(found.region))
            }
            else if not hasOne
            {
                return true
            }
        }
        else if place.count == 0 and TypeTable.isAggregate(kind)
        {
            var hasOne: bool
            if known == Native.Invalid or not .listHeld(.graph.find(found.region), known, store.type, ref starts, ref holders, ref hasOne, 0) or not hasOne
            {
                return true
            }
        }
        else if place.count != 0 and (TypeTable.isAddress(kind) or TypeTable.isPair(kind))
        {
            if not .hasPart(.types.targetOf(known), store.type)
            {
                return .isBehindNamed(store, place, ref found, 8)
            }

            let word = .graph.wordOf(.graph.find(found.region), found.first)
            if word == NoValue
            {
                return false
            }

            starts.add(.graph.find(.graph.words[word].target))
            holders.add(.graph.find(found.region))
        }
        else
        {
            if not .hasPart(place.count == 0 ? .types.targetOf(known) : known, store.type)
            {
                return place.count == 0 or .isBehindNamed(store, place, ref found, types.sizeOf(known))
            }

            starts.add(.graph.find(found.region))
        }

        return .isOneOf(ref starts, ref holders, .graph.find(store.source), place.index)
    }

    // Returns whether what a store keeps is behind the addresses of a place that a clause names, and not behind something else that the
    // parameter leads to.
    private mtd isBehindNamed(store: *const MemoryStore, place: *const StrictPlace, found: *const MemoryPlace, size: u64)->bool
    {
        let source = .graph.find(store.source)
        var behind: Array!{u32}
        .behindSeen.start(.graph.regions.count)
        for at in .graph.wordsOf(.graph.find(found.region))
        {
            let word = .graph.words[at]
            if word.use != .None and meets(word.offset, 8, found.first, size) and .behindSeen.add(.graph.find(word.target))
            {
                behind.add(.graph.find(word.target))
            }
        }

        if .behindSeen.contains(source)
        {
            return true
        }

        var k = 0_u64
        while k < behind.count
        {
            let region = behind[k]
            k += 1
            for at in .graph.wordsOf(region)
            {
                let word = .graph.words[at]
                let next = .graph.find(word.target)
                .graph.steps += 1
                if word.use != .None and .behindSeen.add(next)
                {
                    behind.add(next)
                }
            }
        }

        return .isOneOf(ref behind, ref behind, source, place.index)
    }

    // Lists what the addresses of a value show, and those of what it owns. Returns false when it owns objects too deep.
    private mtd listHeld(region: u32, type, goal: TypeId, starts, holders: *Array!{u32}, hasOne: *bool, depth: u32)->bool
    {
        if depth == 4
        {
            return false
        }

        var words: Array!{AddressWord}
        .listWords(type, 0, ref words)
        holders.add(region)
        for word in words
        {
            let isGoal = word.use != .Owned and .hasPart(word.target, goal)
            deref hasOne = deref hasOne or isGoal
            let index = .graph.wordOf(region, word.offset)
            if index == NoValue
            {
                continue
            }

            let next = .graph.find(.graph.words[index].target)
            if isGoal
            {
                starts.add(next)
            }
            else if word.use == .Owned and
                    word.target != Native.Invalid and
                    .types.hasView(word.target) and
                    not .listHeld(next, word.target, goal, starts, holders, hasOne, depth + 1)
            {
                return false
            }
        }

        return true
    }

    // Returns whether a parameter cannot lead to the objects of a region, by their types: a call can say that they are behind it all the same.
    private mtd isOutOf(region, index: u32)->bool
    {
        let item  = .graph.regions[region]
        let whole = StrictPlace{root: .Param, index: index, type: .paramPlace[index].type}
        return item.type != Native.Invalid and
               not item.isVaried and
               not (item.flags & .Param) and
               not .canShowOne([item.type], [.typedPlace(ref whole)])
    }

    // Returns whether a region has numbers only: a call of trusted code can say that something is behind them, and no address is there.
    private mtd showsNothing(region: u32)->bool
    {
        let item = ref .graph.regions[region]
        return not item.isVaried and .areNumbers(item.type)
    }

    // Returns whether a region is one of the places that a clause names, or something that it owns, and cannot be something else that the
    // parameter `index` leads to. `holders` are the places whose addresses the clause names.
    private mtd isOneOf(starts, holders: *const Array!{u32}, region, index: u32)->bool
    {
        if not .hasRoots
        {
            .readRoots()
        }

        let bit = 1_u64 << Math.min(index, LastParam)
        var isFound: bool
        .startsSeen.start(.graph.regions.count)
        for start in starts
        {
            discard .startsSeen.add(start)
        }

        .holdersSeen.start(.graph.regions.count)
        for holder in holders
        {
            discard .holdersSeen.add(holder)
        }

        var seen: Array!{u32}
        .partsSeen.start(.graph.regions.count)
        discard .partsSeen.add(region)
        seen.add(region)
        var k = 0_u64
        while k < seen.count
        {
            // What is inside the place is what the clause names, whatever holds the place. The place can still be something behind it too,
            // when a variable had the one or the other.
            let isStart = .startsSeen.contains(seen[k])
            isFound = isFound or isStart
            if not isStart and .graph.regions[seen[k]].flags & .Param and .graph.regions[seen[k]].root == index
            {
                return false
            }

            for at in .graph.linksOf(seen[k])
            {
                let link = .graph.links[at]
                let next = .graph.find(link.region)
                .graph.steps += 1
                if link.kind != .Inside
                {
                    if not (isStart and .holdersSeen.contains(next)) and
                       (.rootsOf[2 * next] | .rootsOf[2 * next + 1]) & bit != 0 and
                       not .showsNothing(next) and
                       not .isOutOf(next, index)
                    {
                        // An address that the parameter leads to shows it too.
                        return false
                    }
                }
                else if not isStart and .partsSeen.add(next)
                {
                    seen.add(next)
                }
            }

            k += 1
        }

        return isFound
    }
}

// Names a mistake of a store: the other ones of the same instruction that make it need no search.
func keyOfAnswer(store: *const MemoryStore, goal: *const MemoryRoot, index: u32, answer: KeepAnswer)->u64
{
    return mixed(mixed(cast(u64, store.at) << 32 | goal.index, cast(u64, index) << 32 | cast(u8, goal.flags)), cast(u8, answer))
}

func rootBitOf(flags: RegionFlags, root: u32)->u64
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

// Returns whether a clause names an object whose type is an argument of the function: its signature cannot name the fields, so that the clause
// is about the value, and what its addresses show goes with it.
func isGenericValue(program: *const Program, info: *const FunctionInfo, place: *const StrictPlace)->bool
{
    if place.root != .Param or place.count != 0 or place.index >= info.paramCount
    {
        return false
    }

    let types = ref program.types
    let type  = types.plainOf(program.params[info.firstParam + place.index].type)
    return types.storageKind(type) == .Pointer and isArgument(program, info, types.plainOf(types.get(type).element))
}
