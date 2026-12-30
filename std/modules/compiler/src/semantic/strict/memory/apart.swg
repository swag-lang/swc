#global internal
#global namespace Semantic

using Core

// The clauses `apart from`: what a function ends in one of its parameters is not shown by the others that the clause names.
//
// The body keeps the views that it took from these parameters. Each call proves that they cannot lead to what ends, by the views that the
// caller knows and by the types of the others.
//
// A private function without a clause says it by its body: when it has errors, it is judged a second time as if its parameters were apart from
// each other. When this removes errors, its callers have to prove what the second time relied on.
//
// A function that ends the storage of a list and keeps there a value whose type is an argument, as `Array.add` does, needs no clause: the views
// of the value do not show this storage. The place of the value itself can be in it, and an object that leads to the list too.

// Tells what a call has to prove of an argument about what the function ends.
private enum ApartNeed: u8
{
    None
    All         // Nothing of the argument leads to what ends, nor to an object that has it
    Views       // The views of the value do not lead to what ends
    Address     // The same, and the argument is such a view
}

// Tells whether a function can join two places that a clause keeps apart.
enum Joining: u8
{
    Unknown
    No
    Yes
}

// Holds the place of a clause `apart from` in the body of the function that says it.
struct ApartPlace
{
    place:   MemoryPlace
    params:  u64      // The parameters named, one bit for each
    isViews: bool     // Only the views of these values are apart, and not the values
}

impl MemoryChecker
{
    // Judges a private function a second time, when its errors can come from what its parameters show of each other.
    private mtd judgeApart(function: *const StrictFunction)
        where .code keeps function
        where .marks keeps function
    {
        let findings = unwrap .findings
        let info     = unwrap .info
        let count    = findings.count
        if not .canAssume or
           .graph.isOver() or
           not .canSayApart() or
           info.paramCount < 2 or
           info.isLambda or
           info.isClosure or
           not hasSharedError(findings.toSlice()[.firstFinding until count])
        {
            return
        }

        findings.resize(.firstFinding)
        .silentFindings.resize(.firstSilent)
        .tied.forget(.index)
        .isAssuming = true
        .judge(function)
        .isAssuming = false

        // The second time can only find fewer errors.
        if .graph.isOver() or findings.count == count
        {
            return
        }

        for pair in .assumed
        {
            let ended = cast(u32, pair >> 32)
            let shown = cast(u32, pair & 0xFFFFFFFF)
            .addFound(StrictFact{kind: .Apart, place: {root: .Param, index: ended, type: .paramPlace[ended].type}, source: {root: .Param, index: shown, type: .paramPlace[shown].type}})
        }
    }

    // Returns the clause that would keep the views of a region after an event, or nothing. A private function needs none.
    private mtd apartText(region: u32, event: *const MemoryEvent)->String
    {
        var result: String
        let info = unwrap .info
        if .isInferred() or
           info.paramCount < 2 or
           info.isLambda or
           info.isClosure or
           event.kind == .Class or
           event.isHidden or
           event.place.region == NoValue
        {
            return result
        }

        let count = .assumed.count
        if .isAssumedApart(region, event)
        {
            let program = unwrap .program
            let ended   = .paramAround(ref event.place)
            result.append(program.names.get(program.params[info.firstParam + ended].name))
            for param, i in .fromParams
            {
                result.append(i == 0 ? " apart from " : ", ")
                result.append(program.names.get(program.params[info.firstParam + param].name))
            }
        }

        .assumed.resize(count)
        return result
    }

    // Returns whether the callers can learn what the second time relies on: from the body of a private function, or from a clause that
    // `fix --clauses` writes in a strict source.
    private mtd const canSayApart()->bool
    {
        let program = unwrap .program
        return program.checksClauses ? program.units[.info!.unit].isStrict and isCalledOutside(program, .info) :
                                       .signatures!.of(.index).isInferred
    }

    // Finds the places that the clauses of the function keep apart.
    private mtd readApart()
    {
        .assumed.clear()
        .joiningOf.clear()
        .canAssume = false
        .hasLost   = false
        .canSay    = not .isAssuming and .info!.paramCount > 1 and .canSayApart()
        .apart.clear()
        .joining = .Unknown
        defer .readOneApart()
        for ref clause in .signatures!.of(.index).clauses where clause.kind == .Apart
        {
            let place = placeOfEnd(unwrap .program, unwrap .info, ref clause.subject)
            let found = .resolve(ref place, .paramPlace.toSlice())
            if found.region != NoValue
            {
                .addApartPlace({found, namedParams(.program, clause), false})
            }
        }

        // The values that go in a list.
        let info = unwrap .info
        if info.paramCount < 2 or info.bindings == 0 and info.receiver == Native.Invalid
        {
            return
        }

        let signatures = .signatures
        for ref clause in signatures.of(.index).clauses where clause.kind == .Ends
        {
            for ref ended in rangeOf(ref .program!.clausePlaces, clause.firstPlace, clause.placeCount) where ended.root == .Param
            {
                let params = keptValues(.program, info, signatures.of(.index).clauses, ended)
                if params == 0
                {
                    continue
                }

                let place = placeOfEnd(.program, info, ended)
                let found = .resolve(ref place, .paramPlace.toSlice())
                if found.region != NoValue
                {
                    .addApartPlace({found, params, true})
                }
            }
        }
    }

    // Adds a place, or the parameters of another clause about the same one.
    private mtd addApartPlace(place: ApartPlace)
    {
        for ref known in .apart where known.isViews == place.isViews and
                                      known.place.region == place.place.region and
                                      known.place.first == place.place.first and
                                      known.place.size == place.place.size
        {
            known.params |= place.params
            return
        }

        .apart.add(place)
    }

    // Finds whether these places are all in one object and apart from the same parameters. A view that is put in this object then says nothing
    // new to these parameters.
    private mtd readOneApart()
    {
        .isOneApart = true
        for ref item in .apart
        {
            let first = ref .apart[0]
            if item.place.region != first.place.region or item.params != first.params or item.isViews != first.isViews
            {
                .isOneApart = false
            }
        }
    }

    // ------------------------------------------------------------------------------------------------
    // The body

    // Returns whether a clause of the function says that a region shows nothing of what an event ends.
    private mtd isSaidApart(region: u32, event: *const MemoryEvent)->bool
    {
        if event.kind == .Class or event.isHidden or event.place.region == NoValue
        {
            return false
        }

        if .isAssuming and .isAssumedApart(region, event)
        {
            return true
        }

        if not .apart.isEmpty()
        {
            let goal = .graph.find(event.place.region)
            .listPath(.program!.types.plainOf(.graph.regions[goal].type), event.place.first)
        }

        for ref item in .apart where .isInPlace(ref event.place, ref item.place) and .isFrom(region, item.params, item.isViews)
        {
            if .joining == .Unknown
            {
                .joining = .joinsPlaces(.graph.find(item.place.region), item.params) ? .Yes : .No
            }

            return .joining == .No
        }

        return false
    }

    // Returns whether the function can rely on its callers for the same thing, and remembers what it relied on.
    private mtd isAssumedApart(region: u32, event: *const MemoryEvent)->bool
    {
        let ended = .paramAround(ref event.place)
        if ended == NoValue or not .isFrom(region, .paramsBut(ended), false)
        {
            return false
        }

        var joining = .joiningOf.find(ended)
        if joining == Swag.U64.Max
        {
            // The search takes the lists that have the parameters found.
            var names: Array!{u32}
            names.add(.fromParams.toSlice())
            joining = .joinsPlaces(.graph.find(.paramPlace[ended].region), .paramsBut(ended)) ? 1_u64 : 0
            .joiningOf.set(ended, joining)
            .fromParams.opSet(names.toSlice())
        }

        for param in .fromParams where joining == 0
        {
            let pair = cast(u64, ended) << 32 | param
            if not Slice.contains(.assumed.toSlice(), pair)
            {
                .assumed.add(pair)
            }
        }

        return joining == 0
    }

    // Returns the parameter whose object has a place, or `NoValue`. There is only one way up.
    private mtd paramAround(place: *const MemoryPlace)->u32
    {
        const MaxDepth = 8
        var at = .graph.find(place.region)
        for _ in MaxDepth
        {
            let item = ref .graph.regions[at]
            if item.flags != .Zero or item.isLost or item.isMixed or item.isLoose
            {
                let isParam = item.flags & .Param and item.firstAlias == NoValue and not item.isMixed and item.root < .paramPlace.count and item.root < .info!.paramCount
                return isParam ? item.root : NoValue
            }

            let link = item.firstLink != NoValue ? .graph.links[item.firstLink] : RegionLink{}
            if item.firstLink == NoValue or link.kind != .Inside or link.next != NoValue
            {
                return NoValue
            }

            at = .graph.find(link.region)
        }

        return NoValue
    }

    // Returns whether a place is a part of another one, or of what this one owns. There is only one way up.
    private mtd isInPlace(place, whole: *const MemoryPlace)->bool
    {
        const MaxDepth = 8
        let goal = .graph.find(whole.region)
        var at    = .graph.find(place.region)
        var first = place.first
        var size  = place.size
        for _ in MaxDepth
        {
            if at == goal
            {
                return whole.first == 0 and whole.size == WholeSize or
                       first != AnyOffset and
                       size != WholeSize and
                       whole.first != AnyOffset and
                       first >= whole.first and
                       (whole.size == WholeSize or first + size <= whole.first + whole.size)
            }

            let item = ref .graph.regions[at]
            if item.isLost or item.isMixed or item.isLoose or item.flags != .Zero
            {
                return false
            }

            var next = NoValue
            var link = item.firstLink
            while link != NoValue
            {
                let part = ref .graph.links[link]
                link = part.next
                if part.kind != .Inside or next != NoValue
                {
                    return false
                }

                next  = .graph.find(part.region)
                first = part.first
                size  = part.size
            }

            if next == NoValue
            {
                return false
            }

            at = next
        }

        return false
    }

    // Returns whether each way to a region starts from a parameter that a clause `apart from` names. A region that is one of several things has
    // the ways to each of them, unless one has none. With `isViews`, the region is what a view of such a parameter shows, and nothing further.
    private mtd isFrom(region: u32, params: u64, isViews: bool)->bool
    {
        if isViews
        {
            let whole = .ownerApart(region)
            if .graph.regions[whole].flags != .Zero
            {
                return .isShownValue(whole, params)
            }

            if whole != region
            {
                return .isFrom(whole, params, true)
            }
        }

        .fromParams.clear()
        .fromSeen.start(.graph.regions.count)
        discard .fromSeen.add(region)
        .fromList.clear()
        .fromList.add(region)
        var isKnown: bool
        var k = 0_u64
        while k < .fromList.count
        {
            let item = ref .graph.regions[.fromList[k]]
            if item.isMixed and
               item.flags != .Zero or
               item.isAdrift or
               item.isOutline or
               item.firstAlias != NoValue or
               .isCaptured(.fromList[k]) or
               item.flags != .Zero and
               not (item.flags & .Param and hasParam(params, item.root))
            {
                return false
            }

            if item.flags != .Zero
            {
                .fromParams.add(item.root)
            }

            k       += 1
            isKnown =  isKnown or item.flags != .Zero
            var at     = item.flags == .Zero ? item.firstLink : NoValue
            var hasWay = at == NoValue and item.flags != .Zero
            while at != NoValue
            {
                let link = .graph.links[at]
                at            = link.next
                .graph.steps += 1
                if link.kind == .Same
                {
                    return false
                }

                if link.kind != .Inside and link.kind != .Shown
                {
                    continue
                }

                // A variable of the function tells nothing: what it shows came from elsewhere.
                let holder = .graph.find(link.region)
                let shows  = ref .graph.regions[holder]
                if link.kind == .Shown and shows.flags == .Local and shows.firstAlias == NoValue
                {
                    continue
                }

                // A view of the value, then only what has this view.
                if isViews and (link.kind == .Shown) != (k == 1)
                {
                    return false
                }

                hasWay = true
                if .fromSeen.add(holder)
                {
                    .fromList.add(holder)
                }
            }

            if not hasWay
            {
                return false
            }
        }

        return isKnown
    }

    // Returns the object that owns a region, or this region: the storage of an object that cannot be around what ends is apart with it.
    private mtd ownerApart(region: u32)->u32
    {
        const MaxDepth = 6
        var at = region
        for _ in MaxDepth where .hasOnePlace(at)
        {
            let next = .graph.find(.graph.links[.graph.regions[at].firstLink].region)
            let type = .graph.regions[next].type
            if next == at or
               type == Native.Invalid or
               .isAroundEnded(type) or
               .pathEnded.isEmpty() or
               .types.ownsInside(type, .pathEnded[0])
            {
                break
            }

            at = next
        }

        return at
    }

    // Returns whether a region is what a parameter shows, when the value given to the function is this very address.
    private mtd isShownValue(region: u32, params: u64)->bool
    {
        let item = ref .graph.regions[region]
        if item.flags != .Param or
           item.firstAlias != NoValue or
           item.isMixed or
           item.isAdrift or
           not hasParam(params, item.root) or
           not isAddressValue(unwrap .program, unwrap .info, item.root)
        {
            return false
        }

        .fromParams.clear()
        .fromParams.add(item.root)
        return true
    }

    // Returns whether the value that a parameter shows can have a view.
    private mtd hasViews(callee, param: u32)->bool
    {
        let types = ref .program!.types
        let type  = types.plainOf(.program.params[.program.functions[callee].firstParam + param].type)
        var words: Array!{AddressWord}
        .types.addWords(TypeTable.isAggregate(types.storageKind(type)) ? type : .types.targetOf(type), 0, ref words)
        return not words.isEmpty()
    }

    // Returns whether a value is a closure, or the address of one.
    private mtd const isClosureOf(type: TypeId)->bool
    {
        let types = ref .program!.types
        let kind  = types.kindOf(types.plainOf(type))
        return kind == .Closure or kind == .Pointer and types.kindOf(types.plainOf(types.get(types.plainOf(type)).element)) == .Closure
    }

    // Returns the parameters of the function, without one of them.
    private mtd const paramsBut(param: u32)->u64
    {
        let count = Math.min(.info!.paramCount, 64)
        let all   = count == 64 ? Swag.U64.Max : (1_u64 << count) - 1
        return param < 64 ? all & ~(1_u64 << param) : all
    }

    // Returns whether the function stores a view where the named parameters can find it: what is read there later says nothing of its origin.
    //
    // The object that has what ends is out of their reach, and what they show can go anywhere.
    private mtd joinsPlaces(owner: u32, params: u64)->bool
    {
        for ref store in .stores where store.source != NoValue and store.target.region != NoValue
        {
            let target = .graph.find(store.target.region)
            if .isKeptIn(target) or .isOneApart and target == owner
            {
                continue
            }

            if .leadsOut(.graph.find(store.source), params)
            {
                return true
            }
        }

        return false
    }

    // Returns whether only the function can reach a region, until its end.
    private mtd isKeptIn(region: u32)->bool => .outside[region] == OnlyLocal and
                                               not Slice.contains(.lentOut.toSlice(), region) and
                                               (.madeOut.isEmpty() or .madeOut[region].level == OnlyLocal)

    // Returns whether a region is, or leads to, something of the callers that the parameters of a clause do not have.
    private mtd leadsOut(region: u32, params: u64)->bool
    {
        .outList.clear()
        .outSeen.start(.graph.regions.count)
        discard .outSeen.add(region)
        .outList.add(region)
        var at = 0_u64
        while at < .outList.count
        {
            let item = .outList[at]
            at += 1
            if .outside[item] != OnlyLocal and (not .isOneApart or not .isFrom(item, params, false)) or .graph.regions[item].isLost
            {
                return true
            }

            var word = .graph.regions[item].firstWord
            while word != NoValue
            {
                let next = .graph.find(.graph.words[word].target)
                if .graph.words[word].use != .None and .outSeen.add(next)
                {
                    .outList.add(next)
                }

                word          = .graph.words[word].next
                .graph.steps += 1
            }
        }

        return false
    }

    // ------------------------------------------------------------------------------------------------
    // The call

    // Returns whether the function that an event comes from says that a parameter is apart from what ends.
    private mtd const needsApart(event: *const MemoryEvent, param: u32)->ApartNeed
    {
        if event.kind == .Class or event.callee == NoValue
        {
            return .None
        }

        let signature = .signatures!.of(event.callee)
        for ref fact in signature.found where fact.kind == .Apart and fact.place.index == event.param and fact.source.index == param
        {
            return .All
        }

        for ref clause in signature.clauses where clause.kind == .Apart and namesParam(unwrap .program, clause, param)
        {
            let subject = ref clause.subject
            if subject.root == .Param ? subject.index == event.param : .isOfGlobal(event, subject.index)
            {
                return .All
            }
        }

        let info = ref .program!.functions[event.callee]
        for ref clause in signature.clauses where clause.kind == .Ends
        {
            for ref ended in rangeOf(ref .program.clausePlaces, clause.firstPlace, clause.placeCount) where ended.root == .Param and ended.index == event.param
            {
                if hasParam(keptValues(.program, info, signature.clauses, ended), param)
                {
                    // A closure that stays captures no view of what can end before it, which its author proves.
                    let type = .program.types.plainOf(.program.params[info.firstParam + param].type)
                    return isAddressValue(.program, info, param) ? .Address : .isClosureOf(type) ? .None : .Views
                }
            }
        }

        return .None
    }

    private mtd const isOfGlobal(event: *const MemoryEvent, symbol: SymbolId)->bool
    {
        if event.place.region == NoValue
        {
            return false
        }

        let item = ref .graph.regions[.graph.find(event.place.region)]
        return item.flags & .Global and item.root == symbol
    }

    // Returns whether something that the last search reached can be a part of what an event ends, or lead there by a view that the function did
    // not read.
    //
    // The function knows all that its own variables show. `first` and `size` are the part of the first region that the search started from.
    private mtd canLeadToEnded(event: *const MemoryEvent, first, size: u64, need: ApartNeed, param: u32)->bool
    {
        let goal = .graph.find(event.place.region)
        if need == .Views and not .hasViews(event.callee, param)
        {
            return false
        }

        for way in .reached where way % 2 != 0 and (way / 2 == goal or .endedSeen.contains(way / 2))
        {
            // A closure takes what its owner has at each call, and can give it to the function.
            return true
        }

        if .isKeptIn(goal)
        {
            return false
        }

        let types = ref .program!.types
        let owner = types.plainOf(.graph.regions[goal].type)
        let held  = event.drops != Native.Invalid ? event.drops : event.place.type
        if owner == Native.Invalid or held == Native.Invalid
        {
            // The object of an interface has no type here: only a clause, or storage that the function alone has, tells an argument apart.
            for way in .reached
            {
                let region = way / 2
                if not .isKeptIn(region) and .graph.regions[region].flags != .Fixed and not .isSaidApart(region, event)
                {
                    return true
                }
            }

            return false
        }

        .listPath(owner, event.place.first)
        if need == .Address
        {
            return .isValueEnded(event, held, param)
        }

        for way, i in .reached
        {
            let region = way / 2
            let item   = ref .graph.regions[region]
            if .isKeptIn(region) or item.flags == .Fixed or .isSaidApart(region, event)
            {
                continue
            }

            var type = types.plainOf(item.type)
            if need == .Views
            {
                if .isClosureOf(type)
                {
                    continue
                }
                // Where the value is does not count, nor the owner of the list.
                let start = .graph.find(.reached[0] / 2)
                let known = type != Native.Invalid ? type : .typeSeen(start, region)
                if known != Native.Invalid and .isClosureOf(known)
                {
                    continue
                }

                if known != Native.Invalid and .isAroundEnded(known) and not .types.ownsInside(held, known)
                {
                    continue
                }

                if region != start and
                   not .isHolderOf(start, region) and
                   not .areTwo(region, goal) and
                   not .isOtherPart(region, event) and
                   (.types.isOpaque(known) or .types.ownsInside(held, known))
                {
                    return true
                }

                // The bytes of numbers show nothing.
                if type == Native.Invalid and known != Native.Invalid
                {
                    continue
                }
            }
            else if not .areTwo(region, goal) and not .isOtherPart(region, event) and (type == Native.Invalid or .types.isOpaque(type) or .isPartOfEnded(type, held))
            {
                return true
            }

            if type == Native.Invalid
            {
                return true
            }

            var words: Array!{AddressWord}
            .types.addWords(type, 0, ref words)
            .graph.steps += words.count
            for word in words where word.use == .View and
                                (need == .All or not .isClosureOf(word.type)) and
                                (i != 0 or meets(word.offset, word.size, first, size)) and
                                not .hasWord(region, word.offset)
            {
                if .canShow(word, held, need == .All) or .leadsToContent(word.target, held, need == .All)
                {
                    return true
                }
            }
        }

        return false
    }

    // Returns whether the address that an argument is can show what ends. The function believes nothing of what is behind it.
    private mtd isValueEnded(event: *const MemoryEvent, held: TypeId, param: u32)->bool
    {
        let types  = ref .program!.types
        let start  = .reached[0] / 2
        let type   = types.plainOf(.program.params[.program.functions[event.callee].firstParam + param].type)
        let target = .types.targetOf(type)

        // The elements of a list of pointers stay when it grows, even when it owns them.
        let place  = types.plainOf(event.place.type)
        let isList = types.kindOf(place) == .BlockPointer and types.plainOf(types.get(place).element) == type
        if isList and not .endsItems(event) ? types.plainOf(target) != type and not .types.isOpaque(target) : not .canShow({type: type, target: target, use: .View}, held, false)
        {
            return false
        }

        return .graph.regions[start].flags != .Fixed and
               not .isKeptIn(start) and
               not .isSaidApart(start, event) and
               not .areTwo(start, .graph.find(event.place.region)) and
               not .isOtherPart(start, event)
    }

    // Returns the type that the views of a value say of a region without one, or `Invalid`. A strict source reads it as this type.
    private mtd typeSeen(holder, region: u32)->TypeId
    {
        let type = .graph.regions[holder].type
        var result = Native.Invalid
        var at     = .graph.regions[holder].firstWord
        while at != NoValue
        {
            let word = ref .graph.words[at]
            at            = word.next
            .graph.steps += 1
            if word.use != .View or .graph.find(word.target) != region
            {
                continue
            }

            let seen = .types.wordAt(type, word.offset)
            let item = .isClosureOf(seen.type) ? seen.type : .program!.types.plainOf(seen.target)
            if item == Native.Invalid or result != Native.Invalid and item != result
            {
                return Native.Invalid
            }

            result = item
        }

        return result
    }

    // Returns whether two regions are two variables or parameters, which the callers keep apart.
    private mtd const areTwo(left, right: u32)->bool
    {
        let first  = ref .graph.regions[left]
        let second = ref .graph.regions[right]
        return left != right and
               first.flags != .Zero and
               second.flags != .Zero and
               not (first.flags & .Global) and
               not (second.flags & .Global) and
               first.firstAlias == NoValue and
               second.firstAlias == NoValue and
               not first.isMixed and
               not second.isMixed
    }

    // Returns whether a region is in another part of an object than the one that ends, or in what this other part owns: storage has one owner.
    private mtd const isOtherPart(region: u32, event: *const MemoryEvent)->bool
    {
        const MaxDepth = 8
        var parts: [MaxDepth] RegionLink
        var count = 1_u64
        var at    = .graph.find(event.place.region)
        parts[0] = {region: at, first: event.place.first, size: event.place.size}
        while count < MaxDepth and .hasOnePlace(at)
        {
            parts[count] =  .graph.links[.graph.regions[at].firstLink]
            at           =  .graph.find(parts[count].region)
            count        += 1
        }

        at = region
        for _ in MaxDepth
        {
            if not .hasOnePlace(at)
            {
                return false
            }

            let link = .graph.links[.graph.regions[at].firstLink]
            at = .graph.find(link.region)
            for i in count where .graph.find(parts[i].region) == at
            {
                return not .graph.regions[at].isMixed and
                       not .graph.regions[at].isVaried and
                       .graph.regions[at].firstAlias == NoValue and
                       not meets(link.first, link.size, parts[i].first, parts[i].size)
            }
        }

        return false
    }

    // Returns whether a region is only in one part of another one, or in what this part owns.
    private mtd const hasOnePlace(region: u32)->bool
    {
        let item = ref .graph.regions[region]
        return item.flags == .Zero and
               item.firstAlias == NoValue and
               not item.isLost and
               not item.isMixed and
               not item.isLoose and
               not item.isAdrift and
               not item.isVaried and
               not item.isOutline and
               item.firstLink != NoValue and
               .graph.links[item.firstLink].kind == .Inside and
               .graph.links[item.firstLink].next == NoValue
    }

    // Returns whether an object of a type can be what ends, a part of it, or an object that has it.
    private mtd isPartOfEnded(type, held: TypeId)->bool => .types.ownsInside(held, type) or
                                                           Slice.contains(.pathEnded.toSlice(), type) or
                                                           .types.holds(type, .pathEnded[0]) or
                                                           .types.holds(.pathEnded[0], type) or
                                                           .types.ownsInside(type, .pathEnded[0])

    private mtd const hasWord(region: u32, offset: u64)->bool
    {
        var at = .graph.regions[region].firstWord
        while at != NoValue
        {
            if .graph.words[at].offset == offset and .graph.words[at].use != .None
            {
                return true
            }

            at = .graph.words[at].next
        }

        return false
    }

    // Returns whether an address can show what a value of the type `held` owns, or an object that has this value inside.
    //
    // Storage has one owner, so another object that owns values of the same type does not lead to it. `pathEnded` has the types around the
    // place, and starts with the one of the whole region, which can be a part of a larger object.
    // With `isOwner`, the ones of these objects count too.
    private mtd canShow(word: AddressWord, held: TypeId, isOwner: bool)->bool
    {
        let types    = ref .program!.types
        let goal     = .types.goalOf(word.type, word.target)
        let isSlice  = goal != TextBytes and types.kindOf(types.plainOf(word.type)) == .Slice
        let isInside = word.use != .Owned and (isSlice ? .types.ownsBlock(held, goal) : .types.ownsInside(held, goal))
        return isInside or
               .types.isOpaque(word.target) or
               isOwner and .isAroundEnded(word.target)
    }

    private mtd isAroundEnded(type: TypeId)->bool => Slice.contains(.pathEnded.toSlice(), .program!.types.plainOf(type)) or
                                                     not .pathEnded.isEmpty() and .types.holds(type, .pathEnded[0])

    // Lists the types of the objects that have the place of an event inside, from the one of the region.
    private mtd listPath(type: TypeId, offset: u64)
    {
        let types = ref .program!.types
        var item  = types.plainOf(type)
        var place = offset
        .pathEnded.clear()
        while item != Native.Invalid
        {
            .pathEnded.add(item)
            let record = types.get(item)
            if record.kind == .Array
            {
                let size = types.sizeOf(record.element)
                item  = types.plainOf(record.element)
                place = size != 0 and place != AnyOffset ? place % size : place
                continue
            }

            if record.kind != .Struct and record.kind != .Record
            {
                break
            }

            let layout = types.structOf(item)
            var next   = Native.Invalid
            for i in layout.firstField until layout.firstField + layout.fieldCount
            {
                let field = ref types.fields[i]
                if place != AnyOffset and place >= field.offset and place < field.offset + types.sizeOf(field.type)
                {
                    next  = types.plainOf(field.type)
                    place -= field.offset
                    break
                }
            }

            item = next
        }
    }

    // Returns whether the addresses of a type lead to something that a value of the type `held` owns, at the place of `pathEnded`.
    private mtd leadsToContent(type, held: TypeId, isOwner: bool)->bool
    {
        // Who has the list knows its storage after the end.
        if not isOwner and .isAroundEnded(type)
        {
            return false
        }

        var key = mixed(mixed(type, held), isOwner ? 1_u64 : 0)
        for item in .pathEnded
        {
            key = mixed(key, item)
        }

        let known = .contentLed.find(key)
        if known != Swag.U64.Max
        {
            return known != 0
        }

        var types:  Array!{TypeId}
        var result: bool
        types.add(type)
        var at = 0_u64
        while at < types.count and not result
        {
            if .types.isOpaque(types[at])
            {
                result = true
                break
            }

            var words: Array!{AddressWord}
            .types.addWords(types[at], 0, ref words)
            .graph.steps += words.count
            at += 1
            for word in words
            {
                if word.use == .Owned ? .types.isOpaque(word.target) : .canShow(word, held, isOwner)
                {
                    result = true
                    break
                }

                if not Slice.contains(types.toSlice(), word.target) and (isOwner or not .isAroundEnded(word.target))
                {
                    types.add(word.target)
                }
            }
        }

        .contentLed.set(key, result ? 1_u64 : 0)
        return result
    }
}

// Returns whether one of some errors is about a view, or an argument, that shows what ended.
private func hasSharedError(findings: [..] const StrictFinding)->bool
{
    for ref finding in findings where finding.id == .StrictErrEndedView or finding.id == .StrictErrSharedArgument
    {
        return true
    }

    return false
}

private func hasParam(params: u64, param: u32)->bool => param < 64 and params >> param & 1 != 0

// Returns the parameters that a clause names, one bit for each.
private func namedParams(program: *const Program, clause: *const Clause)->u64
{
    var result: u64
    for ref place in rangeOf(ref program.clausePlaces, clause.firstPlace, clause.placeCount) where place.root == .Param and place.index < 64
    {
        result |= 1_u64 << place.index
    }

    return result
}

// Returns the parameters whose type is an argument of the function, or an address of it, among the ones that a function keeps in a place that it
// ends, around it or in it: one bit for each.
private func keptValues(program: *const Program, info: *const FunctionInfo, clauses: [..] const Clause, ended: *const ClausePlace)->u64
{
    let place = placeOf(program, info, ended)
    var result: u64
    for ref clause in clauses where clause.kind == .Keeps and clause.subject.root == .Param and clause.subject.index == ended.index
    {
        let keeper = placeOf(program, info, ref clause.subject)
        if areNested(ref place, ref keeper)
        {
            result |= namedParams(program, clause)
        }
    }

    for i in cast(u32, 64) where hasParam(result, i)
    {
        let type  = i < info.paramCount ? program.types.plainOf(program.params[info.firstParam + i].type) : Native.Invalid
        let kind  = type != Native.Invalid ? program.types.kindOf(type) : TypeKind.Void
        let isOne = kind == .Pointer or kind == .Slice
        if type == Native.Invalid or
           not isArgument(program, info, type) and
           not (isOne and isArgument(program, info, program.types.plainOf(program.types.get(type).element)))
        {
            result &= ~(1_u64 << i)
        }
    }

    return result
}

private func areNested(left, right: *const StrictPlace)->bool
{
    for i in Math.min(left.count, right.count) where not meets(left.steps[i].first, left.steps[i].size, right.steps[i].first, right.steps[i].size)
    {
        return false
    }

    return true
}

// Returns whether the value of a generic parameter is itself an address, and not a struct that has some.
private func isAddressValue(program: *const Program, info: *const FunctionInfo, param: u32)->bool
{
    let type = program.types.plainOf(program.params[info.firstParam + param].type)
    return not TypeTable.isAggregate(program.types.storageKind(type)) and isArgument(program, info, type)
}

// Returns whether a clause `apart from` names a parameter.
func namesParam(program: *const Program, clause: *const Clause, param: u32)->bool
{
    for ref place in rangeOf(ref program.clausePlaces, clause.firstPlace, clause.placeCount) where place.index == param
    {
        return true
    }

    return false
}
