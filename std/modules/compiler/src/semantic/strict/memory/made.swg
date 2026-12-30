#global internal
#global namespace Semantic

using Core

// What `result keeps y` says of the function that has the clause: its result is an object that the function made, which shows `y` itself, or
// another object that it made.
//
// The regions cannot tell it: once the new object is in a list of `y`, it is one region with the objects that this list had. So this part
// follows the values: from the result to the calls that made it, then from each address that goes in a new object to a place that a clause
// names. What cannot be followed is judged by its region, as a view that no clause names.

// Tells how a value was read from a parameter: by one load for each offset.
private struct ValuePath
{
    param:   u32 = NoValue
    count:   u32
    offsets: [4] u64
    isVague: bool     // A call found it in the parameter
}

private impl ValuePath
{
    // Adds the loads of a place read from the value, which is at `shift` in its object. There must be room for them.
    mtd follow(place: *const StrictPlace, shift: u64)
    {
        for k in place.count
        {
            .offsets[.count] = k == 0 ? shifted(shift, place.steps[k].first) : place.steps[k].first
            .count += 1
        }
    }
}

// Objects of a list that went to another one with it.
struct MovedObjects
{
    into: u32     // Region that has the other list
    from: u32     // Region of the objects
}

impl MemoryChecker
{
    // Finds the last instruction that writes each value, once for the function.
    private mtd findWriters()
    {
        if .hasWriters
        {
            return
        }

        .hasWriters = true
        let code = unwrap .code
        reset(ref .writers, code.values.count, NoValue)
        for ref inst, i in code.code where inst.op != .Branch and inst.dst != NoValue
        {
            .writers[inst.dst] = cast(u32, i)
        }
    }

    // Returns whether a value only leads to an object that the function made, for the check of the clauses. No caller had a view of it,
    // even when it is one of the objects of a list that the function received.
    private mtd isNewObject(value: IrValue)->bool
    {
        if not .program!.checksClauses or value == NoValue or not .isAddress(value)
        {
            return false
        }

        .findWriters()
        return .isInNew(value, 0)
    }

    // Returns whether a clause `result keeps` says all of an address that the result has, for the check of the clauses. It is judged as in a
    // strict source: what the callers find by the place that it names has no clause.
    private mtd isMadeAsSaid(store: *const MemoryStore)->bool
    {
        let known  = .findings!.count
        let isOpen = .followsResult(store)
        if .findings.count == known
        {
            if isOpen
            {
                return false
            }

            // The callers read what the function does, and not its clauses.
            var places: Array!{MemoryPlace}
            var said:   Array!{StrictPlace}
            .addResultPlaces(ref places, ref said, true)
            for place in said
            {
                .addShown(StrictFact{kind: .Result, place: place, isMade: true})
            }

            return true
        }

        // What is missing is found by the regions.
        .findings.resize(known)
        .madeAt = NoValue
        return false
    }

    // Judges an address that the result has, in a function that says `result keeps`. Returns whether its regions are still to be judged.
    private mtd followsResult(store: *const MemoryStore)->bool
    {
        if store.behind != .Nothing
        {
            return store.at != .madeAt
        }

        .madeAt = NoValue
        if store.base == NoValue or store.callee != NoValue
        {
            return true
        }

        .findWriters()
        .madeCalls.clear()
        .madeValues.clear()
        .shownCalls.clear()
        var isLost: bool
        if not .followValue(.sourceValue(store.base), store.at, true, ref isLost) or isLost
        {
            // An error is enough for the result.
            .madeAt = isLost ? NoValue : store.at
            return isLost
        }

        .madeAt = store.at
        if .madeCalls.isEmpty()
        {
            return false
        }

        // The callers look for the object in the places that the clauses name only.
        var places: Array!{MemoryPlace}
        var said:   Array!{StrictPlace}
        .addResultPlaces(ref places, ref said, false)
        .addResultPlaces(ref places, ref said, true)
        .climbResult(store.source, store.first, store.size, places.toSlice(), #move said)
        if not .judgeClimbed(store.at, false)
        {
            return false
        }

        .judgeMadeObjects(store.at)
        return false
    }

    // Judges what each new object shows. `madeCalls` grows with those that it owns, and `shownCalls` with those that it only shows.
    private mtd judgeMadeObjects(at: u32)
    {
        .namedParts.clear()
        var places: Array!{MemoryPlace}
        var said:   Array!{StrictPlace}
        .addResultPlaces(ref places, ref said, true)
        for place in places
        {
            .addNamed(place, true, ref .namedParts)
        }

        .showsNamed = true
        .addGivenToNew()
        var call = 0_u64
        while call < .madeCalls.count and not .graph.isOver()
        {
            if not .judgeMade(.madeCalls[call], at)
            {
                return
            }

            call += 1
        }

        // The callers look at what the views of the new object show, and no further.
        .showsNamed = false
        call        = 0
        while call < .shownCalls.count and not .graph.isOver()
        {
            let shown = .shownCalls[call]
            call += 1
            if .isGivenAway(shown)
            {
                .report(.StrictErrWrongResult, at, {"what", nameOfCallee(unwrap .program, .callees[shown])})
                return
            }

            if not .madeCalls.contains(shown)
            {
                .madeValues.clear()
                if not .judgeMade(shown, at)
                {
                    return
                }
            }
        }
    }

    // Adds the calls whose objects go in a list of a new object, or in one of its fields that own.
    private mtd addGivenToNew()
    {
        for i in .items.count
        {
            let item = .items[i]
            if item.value == NoValue or not .isGift(ref item)
            {
                continue
            }

            .origins.clear()
            discard .findOrigins(item.value, 0)
            for origin in .origins where not .madeCalls.contains(origin) and .isMaker(origin)
            {
                let type = .graph.regions[.graph.find(.regionOf[.code!.code[origin].dst])].type
                if not .isOwnedElsewhere(item.at, type, item.value)
                {
                    .madeCalls.add(origin)
                }
            }
        }
    }

    // Judges what one new object shows, by itself or in what it owns.
    private mtd judgeMade(made, at: u32)->bool
    {
        var regions: Array!{u32}
        if not .judgeMaker(made, at)
        {
            return false
        }

        .addObject(.graph.find(.regionOf[.code!.code[made].dst]), ref regions)
        for i in .items.count
        {
            let item = .items[i]
            if not .isGift(ref item) or not .goesInto(ref item, regions.toSlice())
            {
                continue
            }

            // What goes in an object that is only shown is too far.
            if not .showsNamed
            {
                .report(.StrictErrWrongResult, at, {"what", nameOfCallee(unwrap .program, .callees[made])})
                return false
            }

            if item.value != NoValue and
               .types.hasView(.graph.regions[.graph.find(.regionOf[item.value])].type) and
               not .isAllMade(item.value) and
               not .judgeShown(.regionOf[item.value], .shiftOf[item.value], WholeSize, item.value, at, false)
            {
                return false
            }
        }

        for moved in .movedObjects where regions.contains(.graph.find(moved.into)) and .types.hasView(.graph.regions[.graph.find(moved.from)].type)
        {
            // The list came with its objects, and nothing says what these show.
            .madeType = Native.Invalid
            if not .judgeShown(moved.from, 0, WholeSize, NoValue, at, false)
            {
                return false
            }
        }

        for i in .stores.count
        {
            let store = .stores[i]
            .graph.steps += 1
            if regions.contains(.graph.find(store.target.region)) and not .judgeMadeStore(ref store, at)
            {
                return false
            }
        }

        return true
    }

    // Returns whether an object goes in a list of one of these regions.
    private mtd goesInto(item: *const MemoryItem, regions: [..] const u32)->bool
    {
        for value in .addressesOf(item.at)
        {
            if Slice.contains(regions, .graph.find(.regionOf[value])) and .sourceValue(value) != item.value
            {
                return true
            }
        }

        return false
    }

    // Returns whether a value can only be an object that a call made, which is judged by itself.
    private mtd isAllMade(value: IrValue)->bool
    {
        .origins.clear()
        if not .findOrigins(value, 0)
        {
            return false
        }

        for origin in .origins where not .madeCalls.contains(origin)
        {
            return false
        }

        return true
    }

    // Returns whether a view of the type that is followed can show what a clause names. The callers read these types too.
    private mtd canShowNamed()->bool
    {
        for part in .namedParts
        {
            if .canShowPart(.madeType, part)
            {
                return true
            }
        }

        return false
    }

    // Returns whether a list that the function received can own an object that a view of a new object shows. The callers do not look for it
    // there: they would keep the view after the end of the list.
    private mtd isGivenAway(call: u32)->bool
    {
        let code = unwrap .code
        let type = .graph.regions[.graph.find(.regionOf[code.code[call].dst])].type
        if .signatures!.of(.callees[call]).makesResult and .isOwnedElsewhere(call, type, NoValue)
        {
            return true
        }

        for i in .items.count
        {
            let item = .items[i]
            if not .isGift(ref item)
            {
                continue
            }

            if item.value != NoValue
            {
                .origins.clear()
                discard .findOrigins(item.value, 0)
                if not .origins.contains(call)
                {
                    continue
                }
            }

            if .isOwnedElsewhere(item.at, type, item.value)
            {
                return true
            }
        }

        return false
    }

    // Lists the addresses that an instruction writes to, or gives to a function.
    private mtd addressesOf(at: u32)->Array!{u32}
    {
        let code = unwrap .code
        let inst = ref code.code[at]
        var result: Array!{u32}
        if inst.op == .Store or inst.op == .MemCopy
        {
            if .isAddress(inst.a)
            {
                result.add(inst.a)
            }

            return result
        }

        for value in rangeOf(ref code.arguments, inst.b, inst.imm) where .isAddress(value)
        {
            result.add(value)
        }

        return result
    }

    // Returns whether an instruction has the address of something that the function did not make, and that can own an object of a type. The
    // value `given` is this object.
    private mtd isOwnedElsewhere(at: u32, type: TypeId, given: IrValue)->bool
    {
        for value in .addressesOf(at) where .sourceValue(value) != given
        {
            let owner = .graph.regions[.graph.find(.regionOf[value])].type
            if (owner == Native.Invalid or type == Native.Invalid or .types.ownsInside(owner, type)) and not .isInNew(value, 0)
            {
                return true
            }
        }

        return false
    }

    // Returns whether an address is one of an object that a call made, or of what it owns.
    private mtd isInNew(value: IrValue, depth: u32)->bool
    {
        const MaxDepth = 8_u32
        if depth > MaxDepth or not .isAddress(value)
        {
            return false
        }

        let code = unwrap .code
        let base = .sourceValue(value)
        let at   = .writers[base]
        if .writes[base] != 1 or at == NoValue
        {
            return false
        }

        let inst = ref code.code[at]
        if inst.op == .Call
        {
            return .isMaker(at) and not .isAlsoOld(.callees[at]) or .program!.checksClauses and .onlyMakes(.callees[at])
        }

        if inst.op != .Load or not .isAddress(inst.a)
        {
            return false
        }

        let place  = .placeAt(inst.a, inst.imm, 8)
        let region = .graph.find(place.region)
        if not .isLocalPlace(inst)
        {
            // What it shows is not its own.
            let word = .graph.wordOf(region, place.first)
            return word != NoValue and .graph.words[word].use == .Owned and .isInNew(inst.a, depth + 1)
        }

        // A variable that only had new objects.
        if .isCallWritten(inst)
        {
            return false
        }

        for ref store in .stores where .graph.find(store.target.region) == region and meets(store.target.first, store.target.size, place.first, 8)
        {
            if store.callee != NoValue or store.base == NoValue or not .isInNew(store.base, depth + 1)
            {
                return false
            }
        }

        return true
    }

    // Lists the regions of an object and of what it owns, with those that can be the same place.
    private mtd addObject(region: u32, regions: *Array!{u32})
    {
        var k = regions.count
        if regions.contains(region)
        {
            return
        }

        regions.add(region)
        while k < regions.count
        {
            let current = regions[k]
            k += 1
            var at = .graph.regions[current].firstWord
            while at != NoValue
            {
                let word = ref .graph.words[at]
                let next = .graph.find(word.target)
                at = word.next
                .graph.steps += 1
                if word.use == .Owned and not regions.contains(next)
                {
                    regions.add(next)
                }
            }

            at = .graph.regions[current].firstLink
            while at != NoValue
            {
                let link = .graph.links[at]
                let next = .graph.find(link.region)
                at = link.next
                .graph.steps += 1
                if link.kind != .Shown and
                   .graph.regions[next].flags == .Zero and
                   not regions.contains(next)
                {
                    regions.add(next)
                }
            }

            // Where a call can have found the object.
            .graph.steps += .graph.regions.count / 4
            for i in .graph.regions.count where .graph.ups[i] == i and .graph.regions[i].flags == .Zero
            {
                at = .graph.regions[i].firstLink
                while at != NoValue
                {
                    let link = ref .graph.links[at]
                    at = link.next
                    if link.kind != .Shown and
                       .graph.find(link.region) == current and
                       not regions.contains(cast(u32, i))
                    {
                        regions.add(cast(u32, i))
                    }
                }
            }
        }
    }

    // Judges what a call gives to the object that it made. Returns whether nothing is wrong.
    private mtd judgeMaker(at, result: u32)->bool
    {
        .madeType = Native.Invalid
        let program = unwrap .program
        let callee  = .callees[at]
        let info    = ref program.functions[callee]
        let args    = .argumentsOf(at)
        var params: Array!{MemoryPlace}
        .readArguments(args, info, ref params)
        for ref clause in .signatures!.of(callee).clauses where clause.kind == .Result and clause.isNew
        {
            for ref written in rangeOf(ref program.clausePlaces, clause.firstPlace, clause.placeCount)
            {
                let place  = placeOf(program, info, written)
                let value  = place.root == .Param ? .argumentOf(args, info, place.index) : NoValue
                let isHeld = place.root == .Param and params[place.index].isHeld
                var path   = value == NoValue or isHeld ? ValuePath{} : .pathOf(value, 0)
                var isLost: bool
                if place.count == 0 and value != NoValue and not isHeld
                {
                    if not .followValue(.sourceValue(value), result, false, ref isLost)
                    {
                        return false
                    }

                    continue
                }

                // The place of the callee, seen from this function.
                if path.param != NoValue and path.count + place.count <= path.offsets.count
                {
                    path.follow(ref place, .shiftOf[value])
                    if .showsNamed and .isNamedPath(ref path, 0)
                    {
                        continue
                    }
                }

                let named = .resolve(ref place, params.toSlice())
                if named.region == NoValue
                {
                    continue
                }

                var parts: Array!{ShownPart}
                .addNamed(ref named, place.count != 0, ref parts)
                for part in parts
                {
                    if not (.showsNamed and .isNamedAgain(part)) and
                       not .judgeShown(part.region, part.first, part.size, NoValue, result, false)
                    {
                        return false
                    }
                }
            }
        }

        return true
    }

    // Returns the arguments of a call to a function that is known, without the place of its result.
    private mtd argumentsOf(at: u32)->[..] const IrValue
    {
        let code    = unwrap .code
        let program = unwrap .program
        let args    = rangeOf(ref code.arguments, code.code[at].b, code.code[at].imm)
        return returnsInMemory(program, program.functions[.callees[at]].returnType) ? args[1 until args.count] : args
    }

    // Returns the value that a call gives to a parameter whose argument is one address, or `NoValue`.
    private mtd argumentOf(args: [..] const IrValue, info: *const FunctionInfo, index: u32)->IrValue
    {
        let types = ref .program!.types
        var at    = 0_u64
        for i in info.paramCount
        {
            let type = types.plainOf(.program.params[info.firstParam + i].type)
            let next = at + (TypeTable.isPair(types.storageKind(type)) ? 2_u64 : 1)
            if cast(u32, i) == index
            {
                return at < args.count ? args[at] : NoValue
            }

            at = next
        }

        return NoValue
    }

    // Judges an address that goes in a new object. Returns whether nothing is wrong.
    private mtd judgeMadeStore(store: *const MemoryStore, at: u32)->bool
    {
        var isLost: bool
        .madeType = store.type
        if store.callee == NoValue
        {
            if store.base != NoValue
            {
                return .followValue(.sourceValue(store.base), at, false, ref isLost)
            }
        }
        else if store.named <= Swag.U32.Max and store.type != Native.Invalid
        {
            // What the callee keeps of this object can be in what it owns, unless only the object itself has this type.
            let value = cast(u32, store.named)
            let type  = .graph.regions[.graph.find(.regionOf[value])].type
            if type != Native.Invalid and not .types.ownsInside(type, store.type)
            {
                return .followValue(.sourceValue(value), at, false, ref isLost)
            }
        }

        return .showsNamed and .isNamedRegion(store.source) and .canShowNamed() or .judgeShown(store.source, store.first, store.size, NoValue, at, false)
    }

    // Judges a region that the result, or a new object, shows. Returns whether nothing is wrong.
    private mtd judgeShown(region: u32, first, size: u64, base: IrValue, at: u32, isResult: bool)->bool
    {
        var places: Array!{MemoryPlace}
        var said:   Array!{StrictPlace}
        if isResult
        {
            .addResultPlaces(ref places, ref said, false)
        }

        .climbResult(region, first, size, places.toSlice(), #move said, base)
        return .judgeClimbed(at, isResult)
    }

    // Reports the first place that the last search found. Returns whether there is none. The check of the clauses adds each of them to
    // what the function does instead. `isResult` tells that it can be the result itself, and not only what a new object shows.
    private mtd judgeClimbed(at: u32, isResult: bool)->bool
    {
        // What the function just stored in a new object is also behind the other objects that this one is in: a name that starts from a
        // parameter without clause is the one that is missing.
        var hasOther: bool
        if .isInferred()
        {
            for ref root in .climbed where root.flags & .Param and not .isResultParam(.givenBy(root))
            {
                hasOther = true
                break
            }
        }

        for ref root in .climbed where root.flags & .Param and not (root.flags & .Given and root.shown == NoValue) or root.flags == .Global and root.index != 0
        {
            if .isInferred()
            {
                if hasOther and root.flags & .Param and .isResultParam(.givenBy(root))
                {
                    continue
                }

                .addShown(StrictFact{kind: .Result, place: .givenBy(root), isView: root.shown != NoValue, isMade: not isResult})
                continue
            }

            .reportShownResult(at, .shownText(root), not isResult)
            return false
        }

        return true
    }

    // Returns whether a clause about the result names something of the parameter that a place starts from.
    private mtd isResultParam(place: StrictPlace)->bool
    {
        let program = unwrap .program
        for ref clause in .signatures!.of(.index).clauses where clause.kind == .Result
        {
            for ref written in rangeOf(ref program.clausePlaces, clause.firstPlace, clause.placeCount)
            {
                let known = placeOf(program, unwrap .info, written)
                if known.root == .Param and place.root == .Param and known.index == place.index
                {
                    return true
                }
            }
        }

        return false
    }

    // Says that the result shows something that the signature does not name. No clause can name every value of a type for a result.
    // What only a new object shows is not a part of what it comes from: 'result from' does not say it.
    private mtd reportShownResult(at: u32, text: String, isNewObject = false)
    {
        if text.startsWith("any ")
        {
            .report(.StrictErrWrongResult, at, {"type", text})
        }
        else if isNewObject
        {
            .report(.StrictErrWrongResult, at, {"name", text})
        }
        else
        {
            .report(.StrictErrWrongResult, at, {"value", text})
        }
    }

    // Names what a clause has to say: what a value shows has the name of the value.
    private mtd shownText(root: *const MemoryRoot)->String
    {
        let info = unwrap .info
        if not (root.flags & .Given) or root.index >= info.paramCount
        {
            return .placeText(root)
        }

        let param = ref .program!.params[info.firstParam + root.index]
        return String.from(param.isMe ? "me" : .program.names.get(param.name))
    }

    // Lists the places of the clauses of the result: those of `result keeps` or the others. `said` has them as the clauses say them.
    private mtd addResultPlaces(places: *Array!{MemoryPlace}, said: *Array!{StrictPlace}, isNew: bool)
    {
        for ref clause in .signatures!.of(.index).clauses where clause.kind == .Result and clause.isNew == isNew
        {
            for ref written in rangeOf(ref .program!.clausePlaces, clause.firstPlace, clause.placeCount)
            {
                let known = placeOf(.program, unwrap .info, written)
                let place = .typedPlace(ref known)
                if place.region != NoValue
                {
                    places.add(place)
                    said.add(known)
                }
            }
        }
    }

    // Follows a value to the calls that made it, which go in `madeCalls`, and to the places that the clauses name. Returns whether nothing is
    // wrong. `isResult` tells that it is the result itself: it is new, or what `result from` names. `isLost` tells that a new object can be
    // there which is not followed.
    private mtd followValue(value: IrValue, at: u32, isResult: bool, isLost: *bool)->bool
    {
        let asked = mixed(2 * cast(u64, value) + (isResult ? 1_u64 : 0), isResult ? 0_u64 : .madeType)
        if .madeValues.contains(asked)
        {
            return true
        }

        .madeValues.add(asked)
        let path = .pathOf(value, 0)
        if path.param != NoValue
        {
            if not isResult and
               .showsNamed and
               (.isNamedPath(ref path, .shiftOf[value]) or path.isVague and .isNamedRegion(.regionOf[value])) and
               .canShowNamed()
            {
                return true
            }

            return .judgeShown(.regionOf[value], .shiftOf[value], WholeSize, value, at, isResult)
        }

        let code = unwrap .code
        var isFound: bool
        for i in code.code.count where code.code[i].dst == value and code.code[i].op != .Branch
        {
            let inst = code.code[i]
            isFound      = true
            .graph.steps += 1
            switch inst.op
            {
            case .Const:
                break

            case .Copy:
                if not .followValue(.sourceValue(inst.a), at, isResult, isLost)
                {
                    return false
                }

            case .Select:
                if not .followValue(.sourceValue(inst.a), at, isResult, isLost) or not .followValue(.sourceValue(inst.b), at, isResult, isLost)
                {
                    return false
                }

            case .Call where .isMaker(cast(u32, i)):
                let calls = isResult ? ref .madeCalls : ref .shownCalls
                if not calls.contains(cast(u32, i))
                {
                    calls.add(cast(u32, i))
                }

                // It can be one that the callee had too.
                if .isAlsoOld(.callees[i]) and not .judgeOld(cast(u32, i), at, isResult)
                {
                    return false
                }

            case .Load where .isLocalPlace(ref inst) and not .isCallWritten(ref inst):
                if not .followStored(ref inst, at, isResult, isLost)
                {
                    return false
                }

            default:
                deref isLost = deref isLost or isResult
                if .isAddress(value) and not isResult
                {
                    return .judgeShown(.regionOf[value], .shiftOf[value], WholeSize, value, at, false)
                }
            }
        }

        if not isFound
        {
            deref isLost = deref isLost or isResult
            return isResult or
                   not .isAddress(value) or
                   .judgeShown(.regionOf[value], .shiftOf[value], WholeSize, value, at, false)
        }

        return true
    }

    // Returns whether an instruction reads a variable whose address nothing else has.
    private mtd isLocalPlace(inst: *const IrInst)->bool
    {
        if inst.type != .I64 or not .isAddress(inst.a)
        {
            return false
        }

        let place  = .placeAt(inst.a, inst.imm, 8)
        let region = .graph.find(place.region)
        return place.first != AnyOffset and
               .graph.regions[region].flags == .Local and
               .graph.isOne(region) and
               .outside[region] == OnlyLocal
    }

    // Returns whether a variable can have something that no store says: a call received its address, or nothing gives it a value.
    private mtd isCallWritten(read: *const IrInst)->bool
    {
        let code   = unwrap .code
        let place  = .placeAt(read.a, read.imm, 8)
        let region = .graph.find(place.region)
        for ref inst in code.code where inst.op == .Call or inst.op == .CallHost or inst.op == .CallIndirect
        {
            .graph.steps += 1
            for value in rangeOf(ref code.arguments, inst.b, inst.imm) where value != NoValue and .isAddress(value)
            {
                if .graph.find(.regionOf[value]) == region
                {
                    return true
                }
            }
        }

        for ref store in .stores where .graph.find(store.target.region) == region and meets(store.target.first, store.target.size, place.first, 8)
        {
            return false
        }

        return true
    }

    // Follows each value that a variable had.
    private mtd followStored(inst: *const IrInst, at: u32, isResult: bool, isLost: *bool)->bool
    {
        let place  = .placeAt(inst.a, inst.imm, 8)
        let region = .graph.find(place.region)
        for i in .stores.count
        {
            let store = .stores[i]
            .graph.steps += 1
            if .graph.find(store.target.region) != region or not meets(store.target.first, store.target.size, place.first, 8)
            {
                continue
            }

            if store.callee == NoValue and store.base != NoValue
            {
                if not .followValue(.sourceValue(store.base), at, isResult, isLost)
                {
                    return false
                }
            }
            else if isResult
            {
                deref isLost = true
            }
            else if not .judgeShown(store.source, store.first, store.size, NoValue, at, false)
            {
                return false
            }
        }

        return true
    }

    // Returns whether a call gives an object that it made, as its signature says.
    private mtd isMaker(at: u32)->bool
    {
        let callee = .callees[at]
        if callee == NoValue or not .isAddress(.code!.code[at].dst)
        {
            return false
        }

        let signature = .signatures!.of(callee)
        if signature.makesResult
        {
            return true
        }

        if signature.needsResult or .givesElement(callee)
        {
            return false
        }

        if signature.isInferred
        {
            for ref fact in signature.found where fact.kind == .Result
            {
                return false
            }

            return .gives.contains(at)
        }

        return signature.result == 0 and not .isAlsoOld(callee) and .gives.contains(at)
    }

    // Returns whether a private function without clause gives nothing else than an object that it made.
    private mtd onlyMakes(callee: u32)->bool
    {
        var isMade: bool
        let signatures = unwrap .signatures
        if callee == NoValue or not signatures.of(callee).isInferred
        {
            return false
        }

        for ref fact in signatures.of(callee).found where fact.kind == .Result
        {
            if not fact.isMade and not fact.isNew
            {
                return false
            }

            isMade = true
        }

        return isMade
    }

    // Returns whether the clauses of a function say that its result can be something that was there before.
    private mtd isAlsoOld(callee: u32)->bool
    {
        for ref clause in .signatures!.of(callee).clauses where clause.kind == .Result and not clause.isNew
        {
            for ref place in rangeOf(ref .program!.clausePlaces, clause.firstPlace, clause.placeCount) where place.root != .Nothing
            {
                return true
            }
        }

        return false
    }

    // Judges the object that a call can have received and gives back.
    private mtd judgeOld(call, at: u32, isResult: bool)->bool
    {
        let program = unwrap .program
        let callee  = .callees[call]
        let info    = ref program.functions[callee]
        var params: Array!{MemoryPlace}
        .readArguments(.argumentsOf(call), info, ref params)
        for ref clause in .signatures!.of(callee).clauses where clause.kind == .Result and not clause.isNew
        {
            for ref written in rangeOf(ref program.clausePlaces, clause.firstPlace, clause.placeCount)
            {
                let known = placeOf(program, info, written)
                let place = .resolve(ref known, params.toSlice())
                if place.region != NoValue and not .judgeShown(place.region, place.first, place.size, NoValue, at, isResult)
                {
                    return false
                }
            }
        }

        return true
    }

    // Returns the parameter that the result of a call was found in, when each place that it can come from is in one.
    private mtd pathOfCall(at: u32, depth: u32)->ValuePath
    {
        let program = unwrap .program
        let code    = unwrap .code
        if at == NoValue or code.code[at].op != .Call or .callees[at] == NoValue
        {
            return {}
        }

        let callee    = .callees[at]
        let signature = .signatures!.of(callee)
        if signature.isInferred or signature.makesResult
        {
            return {}
        }

        let info   = ref program.functions[callee]
        let args   = .argumentsOf(at)
        var result = ValuePath{isVague: true}
        for i in Math.min(info.paramCount, 63) where signature.result & 1_u64 << i
        {
            let given = .argumentOf(args, info, cast(u32, i))
            let path  = given == NoValue ? ValuePath{} : .pathOf(given, depth + 1)
            if path.param == NoValue
            {
                return {}
            }

            result.param = path.param
        }

        if result.param == NoValue
        {
            return result
        }

        // One clause can name the object itself, by its type.
        var known: ValuePath
        var count = 0_u32
        for ref clause in signature.clauses where clause.kind == .Result
        {
            for ref written in rangeOf(ref program.clausePlaces, clause.firstPlace, clause.placeCount)
            {
                count += 1
                known = .pathInCall(written, info, args, depth)
            }
        }

        return count == 1 and known.param != NoValue ? known : result
    }

    // Returns the way to the object that a place names, when the result of a call can only be this object and nothing that it owns.
    private mtd pathInCall(written: *const ClausePlace, info: *const FunctionInfo, args: [..] const IrValue, depth: u32)->ValuePath
    {
        let program = unwrap .program
        let place   = placeOf(program, info, written)
        let given   = place.root == .Param ? .argumentOf(args, info, place.index) : NoValue
        let goal    = .types.targetOf(info.returnType)
        if given == NoValue or goal == Native.Invalid
        {
            return {}
        }

        // The address that shows the object.
        let shown = place.count != 0 ? place.type : program.params[info.firstParam + place.index].type
        let kind  = program.types.storageKind(shown)
        if shown == Native.Invalid or not (TypeTable.isAddress(kind) or TypeTable.isPair(kind))
        {
            return {}
        }

        let target = .types.targetOf(shown)
        var path   = .pathOf(given, depth + 1)
        if target == Native.Invalid or
           .types.ownsInside(target, goal) or
           path.isVague or
           path.param == NoValue or
           path.count + place.count > path.offsets.count
        {
            return {}
        }

        path.follow(ref place, .shiftOf[given])
        return path
    }

    // Returns the call that gives a variable all that it has, as a value that is returned in memory, or `NoValue`.
    private mtd onlyWriter(read: *const IrInst)->u32
    {
        let code   = unwrap .code
        let region = .graph.find(.placeAt(read.a, read.imm, 8).region)
        for ref store in .stores where .graph.find(store.target.region) == region
        {
            return NoValue
        }

        var result = NoValue
        for ref inst, i in code.code where inst.op == .Call or inst.op == .CallHost or inst.op == .CallIndirect
        {
            for value, k in rangeOf(ref code.arguments, inst.b, inst.imm) where .isAddress(value) and .graph.find(.regionOf[value]) == region
            {
                let callee = .callees[i]
                if result != NoValue or
                   k != 0 or
                   callee == NoValue or
                   not returnsInMemory(unwrap .program, .program.functions[callee].returnType)
                {
                    return NoValue
                }

                result = cast(u32, i)
            }
        }

        return result
    }

    // Returns the value that an address was made from, through the variables that only had this one.
    private mtd sourceValue(value: IrValue)->IrValue
    {
        let code   = unwrap .code
        var result = .baseOf[value]
        while .writes[result] == 1 and .writers[result] != NoValue
        {
            let inst = ref code.code[.writers[result]]
            if inst.op != .Copy and (inst.op != .Add or not .isAddress(inst.a)) or .baseOf[inst.a] == result
            {
                break
            }

            result = .baseOf[inst.a]
        }

        return result
    }

    // Finds the way from a parameter to a value, or one without a parameter.
    private mtd pathOf(value: IrValue, depth: u32)->ValuePath
    {
        const MaxDepth = 8_u32
        if depth > MaxDepth or not .isAddress(value)
        {
            return {}
        }

        let base  = .sourceValue(value)
        let param = .paramOf(.sourceOf(base), 0)
        if param != NoValue
        {
            return {param: param}
        }

        if .loads[base] == NoValue
        {
            return .pathOfCall(.writes[base] == 1 ? .writers[base] : NoValue, depth)
        }

        let inst = ref .code!.code[.loads[base]]
        if .isLocalPlace(inst)
        {
            return .pathOfCall(.isCallWritten(inst) ? .onlyWriter(inst) : NoValue, depth)
        }

        var path = .pathOf(inst.a, depth + 1)
        if path.param == NoValue or path.count == path.offsets.count
        {
            return {}
        }

        if not path.isVague
        {
            path.offsets[path.count] = shifted(.shiftOf[inst.a], inst.imm)
            path.count += 1
        }

        return path
    }

    // Returns whether the objects of a region can only be in what a clause names. The callers put the view in the same places.
    private mtd isNamedRegion(shown: u32)->bool
    {
        let region = .graph.find(shown)
        let item   = ref .graph.regions[region]
        if item.firstAlias != NoValue or item.isMixed or item.isLost
        {
            return false
        }

        if .isNamedPart(region, 0, WholeSize)
        {
            return not item.isLoose
        }

        if item.flags != .Zero
        {
            return false
        }

        var isKnown: bool
        var at = item.firstLink
        while at != NoValue
        {
            let link = ref .graph.links[at]
            at = link.next
            if link.kind == .Shown
            {
                // What has the view does not tell where it leads.
                continue
            }

            if link.kind != .Inside or
               link.size == WholeSize or
               not .isNamedPart(.graph.find(link.region), link.first, link.size)
            {
                return false
            }

            isKnown = true
        }

        return isKnown
    }

    // Returns whether what the clause of another function names is what a clause of this one does.
    private mtd isNamedAgain(part: ShownPart)->bool =>
        part.first == 0 and part.size == WholeSize ? .isNamedRegion(part.region) : .isNamedPart(.graph.find(part.region), part.first, part.size)

    // Returns whether a clause names exactly a part of a region: the view can be in what the part owns, which the clause names only when it
    // names a field.
    private mtd isNamedPart(region: u32, first, size: u64)->bool
    {
        for ref part in .namedParts where .graph.find(part.region) == region and part.first == first and part.size == size
        {
            return true
        }

        return false
    }

    // Returns whether a place of a `result keeps` clause names the object that a way leads to, or a part of it at `shift`.
    private mtd isNamedPath(path: *const ValuePath, shift: u64)->bool
    {
        if path.isVague
        {
            return false
        }

        let isHeld = .paramPlace[path.param].isHeld
        for ref clause in .signatures!.of(.index).clauses where clause.kind == .Result and clause.isNew
        {
            for ref written in rangeOf(ref .program!.clausePlaces, clause.firstPlace, clause.placeCount)
            {
                let place = placeOf(.program, unwrap .info, written)
                if place.root != .Param or place.index != path.param
                {
                    continue
                }

                // A value has no address of its own that a view can show: its addresses are what the clause names.
                if place.count == 0
                {
                    if path.count == (isHeld ? 1_u32 : 0_u32)
                    {
                        return true
                    }

                    continue
                }

                let isInside = path.count + 1 == place.count and not (isHeld and path.count == 0)
                if path.count != place.count and not isInside
                {
                    continue
                }

                var isSame = true
                for k in place.count
                {
                    let offset = k < path.count ? path.offsets[k] : shift
                    isSame = isSame and
                             offset != AnyOffset and
                             offset >= place.steps[k].first and
                             offset - place.steps[k].first < place.steps[k].size
                }

                if isSame
                {
                    return true
                }
            }
        }

        return false
    }
}
