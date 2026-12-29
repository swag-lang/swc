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
    place:  MemoryPlace
    clause: Clause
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
        for ref clause in .signatures!.of(.index).clauses where clause.kind == .Apart
        {
            let place = placeOfEnd(unwrap .program, unwrap .info, ref clause.subject)
            let found = .resolve(ref place, .paramPlace.toSlice())
            if found.region != NoValue
            {
                .apart.add({found, clause})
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

        if .isAssuming
        {
            return .isAssumedApart(region, event)
        }

        for ref item in .apart where .isInPlace(ref event.place, ref item.place) and .isFrom(region, ref item.clause, NoValue)
        {
            if .joining == .Unknown
            {
                .joining = .joinsPlaces(.graph.find(item.place.region), ref item.clause, NoValue) ? .Yes : .No
            }

            return .joining == .No
        }

        return false
    }

    // Returns whether the function can rely on its callers for the same thing, and remembers what it relied on.
    private mtd isAssumedApart(region: u32, event: *const MemoryEvent)->bool
    {
        let ended = .paramAround(ref event.place)
        if ended == NoValue or not .isFrom(region, null, ended)
        {
            return false
        }

        var joining = .joiningOf.find(ended)
        if joining == Swag.U64.Max
        {
            // The search takes the lists that have the parameters found.
            var names: Array!{u32}
            names.add(.fromParams.toSlice())
            joining = .joinsPlaces(.graph.find(.paramPlace[ended].region), null, ended) ? 1_u64 : 0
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
    // the ways to each of them, unless one has none. Without a clause, each parameter counts but `except`.
    private mtd isFrom(region: u32, clause: maybe *const Clause, except: u32)->bool
    {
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
               not (item.flags & .Param and .isApartParam(clause, item.root, except))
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

    private mtd const isApartParam(clause: maybe *const Clause, param, except: u32)->bool
    {
        return clause ? namesParam(unwrap .program, clause, param) : param != except and param < .info!.paramCount
    }

    // Returns whether the function stores a view where the named parameters can find it: what is read there later says nothing of its origin.
    //
    // The object that has what ends is out of their reach, and what they show can go anywhere.
    private mtd joinsPlaces(owner: u32, clause: maybe *const Clause, except: u32)->bool
    {
        for ref store in .stores where store.source != NoValue and store.target.region != NoValue
        {
            let target = .graph.find(store.target.region)
            if .isKeptIn(target) or .apart.count <= 1 and target == owner
            {
                continue
            }

            if .leadsOut(.graph.find(store.source), clause, except)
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
    private mtd leadsOut(region: u32, clause: maybe *const Clause, except: u32)->bool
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
            if .outside[item] != OnlyLocal and (.apart.count > 1 or not .isFrom(item, clause, except)) or .graph.regions[item].isLost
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
    private mtd const needsApart(event: *const MemoryEvent, param: u32)->bool
    {
        if event.kind == .Class or event.callee == NoValue
        {
            return false
        }

        let signature = .signatures!.of(event.callee)
        for ref fact in signature.found where fact.kind == .Apart and fact.place.index == event.param and fact.source.index == param
        {
            return true
        }

        for ref clause in signature.clauses where clause.kind == .Apart and namesParam(unwrap .program, clause, param)
        {
            let subject = ref clause.subject
            if subject.root == .Param ? subject.index == event.param : .isOfGlobal(event, subject.index)
            {
                return true
            }
        }

        return false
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
    private mtd canLeadToEnded(event: *const MemoryEvent, first, size: u64)->bool
    {
        let goal = .graph.find(event.place.region)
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
        for way, i in .reached
        {
            let region = way / 2
            let item   = ref .graph.regions[region]
            if .isKeptIn(region) or item.flags == .Fixed or .isSaidApart(region, event)
            {
                continue
            }

            let type = types.plainOf(item.type)
            if not .areTwo(region, goal) and not .isOtherPart(region, event) and (type == Native.Invalid or .types.isOpaque(type) or .isPartOfEnded(type, held))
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
                                (i != 0 or meets(word.offset, word.size, first, size)) and
                                not .hasWord(region, word.offset)
            {
                if .canShow(word, held) or .leadsToContent(word.target, held)
                {
                    return true
                }
            }
        }

        return false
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
    private mtd canShow(word: AddressWord, held: TypeId)->bool
    {
        let types    = ref .program!.types
        let goal     = .types.goalOf(word.type, word.target)
        let isSlice  = goal != TextBytes and types.kindOf(types.plainOf(word.type)) == .Slice
        let isInside = word.use != .Owned and (isSlice ? .types.ownsBlock(held, goal) : .types.ownsInside(held, goal))
        return isInside or
               .types.isOpaque(word.target) or
               Slice.contains(.pathEnded.toSlice(), types.plainOf(word.target)) or
               not .pathEnded.isEmpty() and .types.holds(word.target, .pathEnded[0])
    }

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
    private mtd leadsToContent(type, held: TypeId)->bool
    {
        var key = mixed(type, held)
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
                if word.use == .Owned ? .types.isOpaque(word.target) : .canShow(word, held)
                {
                    result = true
                    break
                }

                if not Slice.contains(types.toSlice(), word.target)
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

// Returns whether a clause `apart from` names a parameter.
func namesParam(program: *const Program, clause: *const Clause, param: u32)->bool
{
    for ref place in rangeOf(ref program.clausePlaces, clause.firstPlace, clause.placeCount) where place.index == param
    {
        return true
    }

    return false
}
