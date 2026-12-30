#global internal
#global namespace Semantic

using Core

// The lists of raw pointers that own their objects, as a field `Array!{*Item}` with `Swag.Owns`.
//
// Such a list has each object once, and an object that ends is no longer in it. `ends .items` is about the list, which grows without
// a change of its objects, and with `drops Item` about its objects too. A pointer goes in the list from a call that gives it to its
// caller: one that makes an object, or that takes one out of such a list. Only such a pointer can be deleted.

impl MemoryChecker
{
    // Returns whether a call releases the object of a type that it receives.
    private mtd deletes(callee: u32, type: TypeId)->bool
    {
        for ref clause in .signatures!.of(callee).clauses where clause.kind == .Drops
        {
            if .program!.types.plainOf(.program.clausePlaces[clause.firstPlace].type) == .program.types.plainOf(type)
            {
                return true
            }
        }

        return false
    }

    // Returns the interface whose object a call to one of its methods releases, as `drops` of this interface says, or `Invalid`.
    private mtd releases(method: u32, isMe: bool)->TypeId
    {
        let types = ref .program!.types
        for ref clause in .signatures!.of(method).clauses where isMe and clause.kind == .Drops
        {
            let type   = types.plainOf(.program.clausePlaces[clause.firstPlace].type)
            let layout = types.kindOf(type) == .Interface ? types.interfaceOf(type) : null
            if layout != null and
               method >= layout.firstMethod and
               method < layout.firstMethod + layout.methodCount
            {
                return type
            }
        }

        return Native.Invalid
    }

    // Returns whether a function gives an element that it takes out of its list: what it shows is what the element did.
    private mtd givesElement(callee: u32)->bool
    {
        let program   = unwrap .program
        let types     = ref program.types
        let info      = ref program.functions[callee]
        let signature = .signatures!.of(callee)
        if not signature.hasResult or
           .hasResultPlace(callee) or
           info.paramCount == 0 or
           types.kindOf(info.receiver) != .Struct
        {
            return false
        }

        let layout = types.structOf(info.receiver)
        for ref field in types.fieldsOf(layout)
        {
            let type = types.plainOf(field.type)
            if types.kindOf(type) == .BlockPointer and types.plainOf(types.get(type).element) == types.plainOf(info.returnType)
            {
                return true
            }
        }

        return false
    }

    private mtd const hasResultPlace(function: u32)->bool
    {
        for ref clause in .signatures!.of(function).clauses where clause.kind == .Result
        {
            for ref place in .program!.placesOf(clause) where place.root == .Param or place.root == .Global
            {
                return true
            }
        }

        return false
    }

    // Returns whether an address of a value leads to a list that owns its objects, which are of a type.
    private mtd isListOf(word: *const AddressWord, type: TypeId)->bool
    {
        let types  = ref .program!.types
        let object = word.isList ? .types.targetOf(types.plainOf(word.target)) : word.target
        return (word.isList or word.isItem) and object != Native.Invalid and .types.endsWith(type, object)
    }

    // Returns whether a place is a list that owns its objects.
    private mtd isOwnedList(place: *const MemoryPlace)->bool
    {
        var words: Array!{AddressWord}
        if place.region == NoValue
        {
            return false
        }

        .listWords(place.type, 0, ref words)
        for ref word in words where word.use == .Owned
        {
            let index = .graph.wordAt(place.region, shifted(place.first, word.offset), ref .types)
            if .graph.regions[.graph.find(.graph.words[index].target)].isOwner
            {
                return true
            }
        }

        return false
    }

    // Returns whether a call gives a list that owns its objects the pointers of another list. The `opPostCopy` of the owner itself makes
    // its own objects.
    private mtd copiesOwnedList(info: *const FunctionInfo, params: [..] const MemoryPlace)->bool
    {
        let program = unwrap .program
        if params.count == 0 or
           info.symbol == 0 or
           program.simpleName(info.symbol) != "opPostCopy"
        {
            return false
        }

        var words: Array!{AddressWord}
        .listWords(params[0].type, 0, ref words)
        for ref word in words where word.isList
        {
            return false
        }

        return .isOwnedList(ref params[0])
    }

    // Gives a region to an object that a call made, so that its end is followed.
    private mtd nameNew(at: u32, inst: *const IrInst, info: *const FunctionInfo)
    {
        let types = ref .program!.types
        let type  = types.plainOf(info.returnType)
        let goal  = types.kindOf(type) == .Pointer ? .types.targetOf(type) : Native.Invalid
        if returnsInMemory(.program, info.returnType)
        {
            // What the variable that receives it has comes from this call.
            .gives.add(at)
            return
        }

        if inst.dst == NoValue or
           inst.type != .I64 or
           not TypeTable.isAddress(types.kindOf(type)) or
           types.get(type).flags & .Const
        {
            return
        }

        .gives.add(at)
        if types.kindOf(goal) != .Struct
        {
            return
        }

        let region = .graph.add(.Zero, 0, goal)
        .graph.regions[region].isMade = true
        .hasMade = true
        .bind(inst.dst, region, 0)
    }

    // Returns whether an event ends the objects of the lists that it ends.
    private mtd endsItems(event: *const MemoryEvent)->bool
    {
        if event.kind == .Ends
        {
            return event.hasItems
        }

        return event.kind == .Class or event.isWholeList
    }

    // Returns whether a place is a list alone, whose own end says nothing of the objects, and not the value that has the mark.
    private mtd isListAlone(place: *const MemoryPlace)->bool
    {
        let type = .graph.regions[.graph.find(place.region)].type
        if place.first == AnyOffset or .types.isOpaque(type) or .types.isOpaque(place.type)
        {
            return false
        }

        var words: Array!{AddressWord}
        .listWords(place.type, 0, ref words)
        for ref word in words where word.offset != AnyOffset and not word.isList and not word.isItem
        {
            let known = .types.wordAt(type, shifted(place.first, word.offset))
            if known.isList or known.isItem
            {
                return true
            }
        }

        return false
    }

    // Returns whether a region has an address of an object that a list owns.
    private mtd const hasItem(list: u32)->bool
    {
        for at in .graph.wordsOf(list) where .graph.words[at].isItem
        {
            return true
        }

        return false
    }

    // Returns whether a region is an object of the list whose storage is another one.
    private mtd isItemOf(list, region: u32)->bool
    {
        for at in .graph.wordsOf(list)
        {
            let word = ref .graph.words[at]
            if word.isItem and .graph.find(word.target) == region
            {
                return true
            }
        }

        return false
    }

    // Returns whether a list that owns its objects can have a region.
    private mtd isItem(region: u32)->bool
    {
        for at in .graph.linksOf(region)
        {
            let link = .graph.links[at]
            if link.kind == .Inside and .isItemOf(.graph.find(link.region), region)
            {
                return true
            }
        }

        return false
    }

    // Finds a call whose result is the sole object summarized by a list in an untouched local.
    private mtd firstLocalItem(region: u32)->u32
    {
        let item = ref .graph.regions[region]
        if item.flags != .Zero or item.isLoose or item.firstAlias != NoValue or item.isCarved or .outside[region] != OnlyLocal
        {
            return NoValue
        }

        var list = NoValue
        for at in .graph.linksOf(region) where .graph.links[at].kind != .Shown
        {
            let link = .graph.links[at]
            if list != NoValue or link.kind != .Inside or link.size != 8
            {
                return NoValue
            }

            list = .graph.find(link.region)
        }

        if list == NoValue or not .graph.regions[list].isOwner
        {
            return NoValue
        }

        let storage = ref .graph.regions[list]
        if storage.flags != .Zero or storage.isLost or storage.isAdrift or storage.isMixed or storage.isLoose or storage.firstAlias != NoValue or storage.firstLink == NoValue
        {
            return NoValue
        }

        let link  = ref .graph.links[storage.firstLink]
        let local = .graph.find(link.region)
        if link.kind != .Inside or link.next != NoValue or link.size != 8 or
           .graph.regions[local].flags != .Local or not .graph.isOne(local) or .outside[local] != OnlyLocal
        {
            return NoValue
        }

        let word = .graph.wordOf(local, link.first)
        if word == NoValue or .graph.words[word].use != .Owned or .graph.find(.graph.words[word].target) != list
        {
            return NoValue
        }

        let code  = unwrap .code
        let entry = ref code.blocks[0]
        var birth = NoValue
        var made  = NoValue
        .graph.steps += .gives.count / 4
        for at in .gives
        {
            let value = code.code[at].dst
            if not .isAddress(value) or .graph.find(.regionOf[value]) != region
            {
                continue
            }

            if birth != NoValue or at >= entry.first + entry.count or not .isMaker(at) or .isAlsoOld(.callees[at])
            {
                return NoValue
            }

            birth = at
            made  = .regionOf[value]
        }

        if birth == NoValue
        {
            return NoValue
        }

        var listed = NoValue
        for at in .graph.wordsOf(list)
        {
            let field = ref .graph.words[at]
            if field.isItem and .graph.find(field.target) == region
            {
                if listed != NoValue or field.target == made
                {
                    return NoValue
                }

                listed = field.target
            }
        }

        if listed == NoValue
        {
            return NoValue
        }

        // The summary consists of the object and the list's synthetic item slot.
        .graph.steps += .graph.regions.count / 4
        for i in .graph.regions.count where i != made and i != listed and .graph.find(cast(u32, i)) == region
        {
            return NoValue
        }

        .readLoops()
        if .codeSearch.loops[birth] > birth or not .unusedLocalList(local, list, region, birth)
        {
            return NoValue
        }

        return birth
    }

    // Checks that the owning local has its default empty state before the object is made.
    private mtd unusedLocalList(local, list, item, birth: u32)->bool
    {
        let code = unwrap .code
        let slot = .graph.regions[local].root
        let places = [local, list, item]
        var isEmpty: bool
        for i in birth + 1
        {
            let inst = ref code.code[i]
            .graph.steps += 1
            let traits = traitsOf(inst)
            let initializes = inst.op == .MemZero and .isAddress(inst.a) and .graph.find(.regionOf[inst.a]) == local and
                              .shiftOf[inst.a] == 0 and inst.imm >= code.slots[slot].size
            isEmpty = isEmpty or initializes
            if traits & .ReadsA and not initializes and .isLocalListAddress(inst.a, places) or
               traits & .ReadsB and .isLocalListAddress(inst.b, places) or
               traits & .ReadsImm and .isLocalListAddress(cast(u32, inst.imm), places) or
               traits & .ReadsDst and .isLocalListAddress(inst.dst, places)
            {
                return false
            }

            if traits & .ReadsList
            {
                for arg in code.argumentsOf(inst) where .isLocalListAddress(arg, places)
                {
                    return false
                }
            }
        }

        return isEmpty
    }

    private mtd isLocalListAddress(value: u32, places: [..] const u32)->bool
    {
        return .isAddress(value) and Slice.contains(places, .graph.find(.regionOf[value]))
    }

    // Returns whether a region is an object of a list that the function does not say it ends. `ends .items` says nothing of it.
    private mtd isKeptItem(list, region: u32)->bool
    {
        return (.graph.regions[list].isOwner or .signatures!.structs.hasLists) and
               .isItemOf(list, region) and
               not .saysDrops(.graph.regions[region].type)
    }

    // Ends an object of a list, with what others can show of it.
    private mtd pushItem(event: *const MemoryEvent, list, region: u32)
    {
        let type = .graph.regions[region].type
        if event.drops != Native.Invalid and not .types.endsWith(event.drops, type)
        {
            return
        }

        .push(region)
        if .releasedItems.contains(region)
        {
            return
        }

        .releasedItems.add(region)
        if .reachAt(list, event) == OnlyLocal
        {
            return
        }

        .graph.steps += .graph.regions.count / 4
        for i in .graph.regions.count where .graph.ups[i] == i and i != region and not .graph.regions[i].isShowing
        {
            if .reachAt(cast(u32, i), event) + .reachAt(list, event) > 2 and .endsRegion(type, cast(u32, i), true)
            {
                .releasedItems.add(cast(u32, i))
                .push(cast(u32, i))
            }
        }
    }

    // A call puts a pointer in a list that owns its objects. Returns false when what it keeps can only go in these objects.
    private mtd keepItem(at, word: u32, target: TypeId, sources: [..] const MemoryPlace)->bool
    {
        var result: bool
        for source in sources where source.region != NoValue
        {
            let isPointer = source.type == target and source.base != NoValue
            if not isPointer and
               not .types.isOpaque(source.type) and
               not .types.leadsTo(source.type, target)
            {
                continue
            }

            result = true
            if not isPointer and .hasListOf(source.type, target)
            {
                // The whole owner goes there, with its list.
                continue
            }

            .items.add({at: at, value: isPointer ? source.base : NoValue, type: target})
            if isPointer
            {
                .joinWord(word, .graph.words[word].target, source.region, source.first)
            }
        }

        return result
    }

    // A copy puts pointers in a list that owns its objects. A whole value that has the list makes its own objects after it.
    private mtd copyItems(at: u32, place: *const MemoryPlace, from: u32)
    {
        var isMoved: bool
        for ref take in .marks!.takes
        {
            isMoved = isMoved or take.at == at + 1 and not take.isCopied
        }

        var list = deref place
        list.type = place.type != Native.Invalid ? place.type : .typeAt(.graph.regions[.graph.find(place.region)].type, place.first, place.size)
        if not .graph.words[from].isItem or not isMoved and .isListAlone(ref list)
        {
            .items.add({at, NoValue})
        }
    }

    // ------------------------------------------------------------------------------------------------
    // Where a pointer comes from

    private mtd addOrigin(at: u32)
    {
        if not .origins.contains(at)
        {
            .origins.add(at)
        }
    }

    // Finds the calls that gave a pointer, in `origins`. Returns false when it can come from elsewhere.
    private mtd findOrigins(value: IrValue, depth: u32)->bool
    {
        const MaxDepth = 8
        let code = unwrap .code
        if value == NoValue or value < code.paramCount or depth > MaxDepth
        {
            return false
        }

        var isFound: bool
        for i in code.code.count where code.code[i].dst == value and code.code[i].op != .Branch
        {
            let inst = code.code[i]
            isFound = true
            switch inst.op
            {
            case .Const:
                break

            case .Copy:
                if not .findOrigins(inst.a, depth + 1)
                {
                    return false
                }

            case .Select:
                if not .findOrigins(inst.a, depth + 1) or not .findOrigins(inst.b, depth + 1)
                {
                    return false
                }

            case .Call:
                if not .gives.contains(cast(u32, i))
                {
                    return false
                }

                .addOrigin(cast(u32, i))

            case .Load:
                if .ownedWord(cast(u32, i)).region != NoValue
                {
                    .addOrigin(cast(u32, i))

                    break
                }

                if not .isAddress(inst.a) or not .findStored(.graph.find(.regionOf[inst.a]), shifted(.shiftOf[inst.a], inst.imm), depth + 1)
                {
                    return false
                }

            default:
                return false
            }
        }

        return isFound
    }

    // Does the same for what a variable of the function has.
    private mtd findStored(region: u32, offset: u64, depth: u32)->bool
    {
        if .graph.regions[region].flags != .Local or
           not .graph.isOne(region) or
           offset == AnyOffset or
           .outside[region] != OnlyLocal
        {
            return false
        }

        for ref store in .stores where .graph.find(store.target.region) == region and meets(store.target.first, store.target.size, offset, 8)
        {
            if store.callee != NoValue or not .findOrigins(store.base, depth + 1)
            {
                return false
            }
        }

        // A call that returns a whole value writes it there.
        let code    = unwrap .code
        let program = unwrap .program
        for ref inst, i in code.code where isCall(inst.op)
        {
            let args   = code.argumentsOf(inst)
            let callee = .callees[i]
            if args.count == 0 or
               not .isAddress(args[0]) or
               .graph.find(.regionOf[args[0]]) != region or
               callee != NoValue and
               not returnsInMemory(program, program.functions[callee].returnType)
            {
                continue
            }

            if not .gives.contains(cast(u32, i))
            {
                return false
            }

            .addOrigin(cast(u32, i))
        }

        return true
    }

    // Returns whether the code can go from after an instruction to another one, without the one at `stop`.
    //
    // With `word`, the way ends where this field gets another value. Without a goal, it leads to anything that can read the field.
    mtd goesTo(from, goal: u32, stop = NoValue, word: maybe *const OwnedWord = null)->bool
    {
        let code = unwrap .code
        var seen: Array!{u32}
        var next: Array!{u32}
        next.add(from + 1)
        var at = 0_u64
        while at < next.count
        {
            let start = next[at]
            at += 1
            for ref block in code.blocks where start >= block.first and start < block.first + block.count
            {
                var isStopped: bool
                for i in start until block.first + block.count where not isStopped
                {
                    if i == goal or goal == NoValue and word and .readsWord(i, word)
                    {
                        return true
                    }

                    isStopped = word ? .replaces(ref code.code[i], word) : i == stop
                }

                if isStopped
                {
                    break
                }

                for way in successorsOf(code.lastOf(block)) where not seen.contains(way)
                {
                    seen.add(way)
                    next.add(code.blocks[way].first)
                }

                break
            }
        }

        return false
    }

    // Returns whether something put the pointer of `origins` in a list before an instruction.
    private mtd isGiven(at: u32)->bool
    {
        var own: Array!{u32}
        own.add(.origins.toSlice())
        let stop = own.count == 1 ? own[0] : NoValue
        for i in .items.count
        {
            let item = .items[i]
            if item.value == NoValue or not .isGift(ref item)
            {
                continue
            }

            .origins.clear()
            discard .findOrigins(item.value, 0)
            var isSame: bool
            for origin in own
            {
                isSame = isSame or .origins.contains(origin)
            }

            if isSame and .goesTo(item.at, at, stop)
            {
                return true
            }
        }

        return false
    }

    // ------------------------------------------------------------------------------------------------
    // Reports

    // Refuses a pointer that goes in a list and that another place still has.
    private mtd judgeItems()
    {
        for i in .items.count
        {
            let item = .items[i]
            if .isTrusted[item.at] or not .isGift(ref item)
            {
                continue
            }

            if item.value != NoValue and .isAddress(item.value) and .isEnteredContext(.regionOf[item.value])
            {
                .reportContext(item.at)
                continue
            }

            if item.value != NoValue and .isAddress(item.value) and .reportPart(item.at, .regionOf[item.value], .shiftOf[item.value], item.type)
            {
                continue
            }

            .origins.clear()
            if not .findOrigins(item.value, 0) or not .areFree(item.at) or .isGiven(item.at)
            {
                .report(.StrictErrEscapingView, item.at)
            }
        }
    }

    // Refuses to release a part of a larger object, or to give it to an owner, which would release it alone. Returns whether it is one.
    private mtd reportPart(at, start: u32, first: u64, type: TypeId)->bool
    {
        let item = ref .graph.regions[.graph.find(start)]
        if item.isVaried and item.firstType == NoValue
        {
            // It stands for objects of too many types: one of them can be larger.
            .report(.StrictErrEscapingView, at)
            return true
        }

        let whole = .wholeOf(start, first, type)
        if whole == Native.Invalid
        {
            return false
        }

        .report(.StrictErrEscapingView, at, {"whole", String.from(.program!.typeName(whole))})
        return true
    }

    // Returns the type of the larger object that has an object of `type` at an offset, or `Invalid` when nothing tells that there is one.
    private mtd wholeOf(start: u32, first: u64, type: TypeId)->TypeId
    {
        let item = ref .graph.regions[.graph.find(start)]
        if type == Native.Invalid or first == AnyOffset
        {
            return Native.Invalid
        }

        if item.firstType == NoValue
        {
            return .isPartIn(item.type, first, type) ? item.type : Native.Invalid
        }

        for at in chainOf(ref .graph.regionTypes, item.firstType)
        {
            let known = .graph.regionTypes[at]
            if .isPartIn(known.type, first, type)
            {
                return known.type
            }
        }

        return Native.Invalid
    }

    private mtd const isPartIn(whole: TypeId, first: u64, type: TypeId)->bool
    {
        let types = ref .program!.types
        if whole == Native.Invalid or types.kindOf(types.plainOf(whole)) != .Struct
        {
            return false
        }

        if types.kindOf(types.plainOf(type)) == .Interface
        {
            // The method of the interface releases the struct that has the implementation.
            let goal = types.interfaceOf(types.plainOf(type)).type
            return first != 0 or implementerOf(.program, whole, goal, 0).type == Native.Invalid
        }

        return types.sizeOf(whole) > types.sizeOf(type) and
               types.plainOf(.typeAt(whole, first, types.sizeOf(type))) == types.plainOf(type)
    }

    private mtd saysDrops(type: TypeId)->bool
    {
        let types = ref .program!.types
        for ref clause in .signatures!.of(.index).clauses where clause.kind == .Drops
        {
            // The method of an object that releases it says 'drops' of the interface.
            let said      = .program.clausePlaces[clause.firstPlace].type
            let isRelease = types.kindOf(types.plainOf(said)) == .Interface and
                            .info!.paramCount != 0 and
                            types.plainOf(.info!.receiver) == types.plainOf(type)
            if isRelease or .types.endsWith(said, type)
            {
                return true
            }
        }

        return false
    }

    // Returns whether one of the `origins` takes an object out of a list or of a field.
    private mtd hasTaken()->bool
    {
        for origin in .origins where .code!.code[origin].op == .Load or .givesElement(.callees[origin])
        {
            return true
        }

        return false
    }

    // Returns whether an event changes an object that the function made and that nothing else has yet.
    private mtd isStillNew(event: *const MemoryEvent)->bool
    {
        .origins.clear()
        if not .signatures!.structs.hasLists or not .findOrigins(event.place.base, 0) or .hasTaken()
        {
            return false
        }

        var mine: Array!{u32}
        mine.add(.origins.toSlice())
        let stop   = mine.count == 1 ? mine[0] : NoValue
        let object = .graph.find(.regionOf[event.place.base])
        for i in .stores.count
        {
            let store = .stores[i]
            let value = store.base != NoValue ? store.base : store.given
            if value == NoValue and .graph.find(store.source) != object or not .goesTo(store.at, event.at, stop)
            {
                continue
            }

            .origins.clear()
            if value != NoValue
            {
                discard .findOrigins(value, 0)
            }

            for origin in mine where value == NoValue or .origins.contains(origin)
            {
                return false
            }
        }

        .origins.clear()
        .origins.add(mine.toSlice())
        return not .isGiven(event.at)
    }

    // Judges what an event ends of the lists that own their objects. Returns false when nothing else of it has to be judged.
    private mtd judgeItemEnd(event: *const MemoryEvent)->bool
    {
        if not event.isDeleted
        {
            // What the object owns ends with it.
            for i in .events.count
            {
                let other = .events[i]
                if other.isDeleted and
                   other.at == event.at and
                   other.param == event.param and
                   other.callee == event.callee
                {
                    .origins.clear()
                    return not .findOrigins(event.place.base, 0) or .isItem(.graph.find(other.place.region)) and .isGiven(event.at) or .hasTaken()
                }
            }
        }

        if event.isDeleted
        {
            let region = .graph.find(event.place.region)
            let isKept = .isItem(region)
            if not .isTrusted[event.at] and .reportPart(event.at, region, event.place.first, event.released != Native.Invalid ? event.released : event.place.type)
            {
                return false
            }

            .origins.clear()
            let isOurs  = .findOrigins(event.place.base, 0)
            let isTaken = .hasTaken()
            let isAsked = event.place.base < .code!.paramCount and not isKept
            if not .isTrusted[event.at] and
               not isAsked and
               (not isOurs or not .areFree(event.at) or .isGiven(event.at))
            {
                .report(.StrictErrEscapingView, event.at)
                return false
            }

            if isOurs and not isTaken
            {
                return false
            }

            .judgeItemDrop(event, event.released != Native.Invalid ? event.released : .graph.regions[region].type)
            return true
        }

        if not event.isDeleted and event.kind == .Ends and .isStillNew(event)
        {
            return false
        }

        if event.kind == .Ends and event.hasItems and event.drops != Native.Invalid
        {
            .judgeItemDrop(event, event.drops)
        }

        return true
    }

    // The callers of a function know by `drops` that it ends objects of their lists.
    private mtd judgeItemDrop(event: *const MemoryEvent, type: TypeId)
    {
        if .saysDrops(type)
        {
            return
        }

        .climb(event.place.region, event.place.first, event.place.size, [], event.place.base)
        for ref root in .climbed where root.flags & .Param and not (root.flags & .Given and root.shown == NoValue) or root.flags == .Global
        {
            if .isInferred()
            {
                .addFound(StrictFact{kind: .Drops, place: {root: .Class, type: type}})
            }
            else
            {
                .report(.StrictErrMissingClause, event.at, {"value", String.from(.eventName(event))}, {"what", Format.toString("drops %", .program!.typeName(type))})
            }

            return
        }
    }
}
