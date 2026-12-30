#global internal
#global namespace Semantic

using Core

// Which fields can show a part of the object that has them, as the cursor of a buffer does.
//
// This is a fact of the type. Only the source that declares a type gives such a view to a field of it, and the checker refuses it
// elsewhere. A field that never receives one shows something else than its object, so that what ends in the object leaves it alone.
//
// Each function is first judged as if no field had such a view. What the functions store is then known, and the functions that relied on a
// field that has one are judged again.

// Tells what an address in a type can show.
private enum SelfFact: u8
{
    Unknown       // Anything
    Elsewhere     // Never a part of the object that has the address
    Itself        // A part of this object too
}

// Holds the place of an address in a type.
struct SelfPlace
{
    type:   TypeId     // Struct that has the address, by itself or in a field
    offset: u64
}

// Tells that a function gives a field a view that can show the object itself.
struct SelfStore
{
    place:   SelfPlace
    from:    SelfPlace         // Field of the same object that had this view, or no type
    isApart: bool              // The function is not in the source of the type
    finding: StrictFinding     // What to say then
}

// Stands for no place at all.
private const NoEntry = Swag.U64.Max - 1

// Holds the fields that show a part of their object, for all the functions.
struct SelfViews
{
    private places: MarkTable
}

impl SelfViews
{
    mtd clear()
    {
        .places.clear()
    }

    // Adds what the functions store, until nothing changes: a field can receive what another one shows. What a function of another source
    // stores is refused, and changes nothing.
    mtd add(types: *const TypeTable, stores: *const Array!{SelfStore})
        where ends .places
    {
        var isDone: bool
        while not isDone
        {
            isDone = true
            for ref store in stores where not store.isApart and (store.from.type == Native.Invalid or .has(types, ref store.from))
            {
                let key = keyOf(types, ref store.place)
                if not .places.contains(key)
                {
                    .places.set(key, 1)
                    isDone = false
                }
            }
        }
    }

    // Returns whether one of these addresses can show the object that has it.
    mtd const hasAny(types: *const TypeTable, places: [..] const SelfPlace)->bool
    {
        for ref place in places where .has(types, place)
        {
            return true
        }

        return false
    }

    // Returns whether an address can show the object that has it, or one of the fields around it.
    mtd const has(types: *const TypeTable, place: *const SelfPlace)->bool
    {
        var step = deref place
        for
        {
            if .places.contains(keyOf(types, ref step))
            {
                return true
            }

            if not enterField(types, ref step)
            {
                return false
            }
        }

        return false
    }
}

func keyOf(types: *const TypeTable, place: *const SelfPlace)->u64 => cast(u64, types.plainOf(place.type)) << 32 | (place.offset & 0xFFFFFFFF)

// Goes to the struct in the field that has the address. Returns false when the field is the address itself.
func enterField(types: *const TypeTable, place: *SelfPlace)->bool
{
    let index = fieldAt(types, place)
    if index == NoValue
    {
        return false
    }

    let field = ref types.fields[index]
    var item  = types.plainOf(field.type)
    var rest  = place.offset - field.offset
    while types.kindOf(item) == .Array
    {
        item = types.plainOf(types.get(item).element)
        let size = types.sizeOf(item)
        rest = size == 0 ? 0_u64 : rest % size
    }

    let kind = types.kindOf(item)
    if kind != .Struct and kind != .Record
    {
        return false
    }

    deref place = SelfPlace{item, rest}
    return true
}

// Returns the only field of a struct that has an offset, or `NoValue`.
func fieldAt(types: *const TypeTable, place: *const SelfPlace)->u32
{
    let layout = types.structOf(types.plainOf(place.type))
    var found  = NoValue
    for i in layout.firstField until layout.firstField + layout.fieldCount
    {
        let field = ref types.fields[i]
        if field.offset <= place.offset and place.offset < field.offset + types.sizeOf(field.type)
        {
            if found != NoValue
            {
                return NoValue
            }

            found = i
        }
    }

    return found
}

// Returns the first place of a parameter, in what it shows when it is an address.
private func placeOfParam(program: *const Program, info: *const FunctionInfo, place: *const StrictPlace)->SelfPlace
{
    let types = ref program.types
    let param = types.plainOf(program.params[info.firstParam + place.index].type)
    return {TypeTable.isAddress(types.kindOf(param)) ? types.plainOf(types.get(param).element) : param, place.steps[0].first}
}

// Moves a place of a struct into the field that holds it, and returns this field, or null when there is none.
private func nextField(types: *const TypeTable, place: *SelfPlace)->maybe *const Field
{
    let index = fieldAt(types, place)
    if index == NoValue
    {
        return null
    }

    let field = ref types.fields[index]
    deref place = {types.plainOf(field.type), place.offset - field.offset}
    return field
}

// Returns whether a place of a parameter goes through a field that no other module can name.
//
// The functions of its module can move a view from one such field to another without a clause: nobody outside can write one of them, so a caller
// never thinks that a view left it. In return, a clause that names one stands for the whole object there: see [[MemoryChecker.seenPlace]].
private func isHiddenPlace(program: *const Program, info: *const FunctionInfo, place: *const StrictPlace)->bool
{
    let types = ref program.types
    if place.root != .Param or place.count == 0 or place.index >= info.paramCount
    {
        return false
    }

    var at = placeOfParam(program, info, place)
    while types.kindOf(at.type) == .Struct
    {
        let field = nextField(types, ref at)
        if field == null
        {
            return false
        }

        if not field.isPublic
        {
            return true
        }
    }

    return false
}

// Returns whether only hidden fields of a parameter can have the views of a place. A place that is not known is one of all its fields.
//
// `other` is the other end of the move: a visible field that cannot lead to what goes from one to the other has no part in it.
private func isHiddenPart(program: *const Program, types: *MemoryTypes, info: *const FunctionInfo, place, other: *const StrictPlace)->bool
    where ends types
{
    if place.count != 0
    {
        return isHiddenPlace(program, info, place)
    }

    let table = ref program.types
    let param = table.plainOf(program.params[info.firstParam + place.index].type)
    let item  = TypeTable.isAddress(table.kindOf(param)) ? table.plainOf(table.get(param).element) : param
    if table.kindOf(item) != .Struct
    {
        return false
    }

    var goals: Array!{TypeId}
    if other.count != 0 and not types.isOpaque(other.type)
    {
        goals.add(types.targetsOf(other.type))
    }

    let layout = table.structOf(item)
    for i in layout.firstField until layout.firstField + layout.fieldCount
    {
        let field = ref table.fields[i]
        if not field.isPublic or not types.hasView(field.type)
        {
            continue
        }

        if goals.isEmpty() or types.leadsToUnknown(field.type)
        {
            return false
        }

        for goal in goals
        {
            if types.isOpaque(goal) or types.leadsTo(field.type, goal)
            {
                return false
            }
        }
    }

    return true
}

// Returns whether two places of one parameter are what the same block has: its address is in a field `[*] T`.
private func isSameBlock(program: *const Program, info: *const FunctionInfo, place, source: *const StrictPlace)->bool
{
    if place.count == 0 or source.count == 0 or place.steps[0].first != source.steps[0].first
    {
        return false
    }

    let types = ref program.types
    var at    = placeOfParam(program, info, place)
    while types.kindOf(at.type) == .Struct
    {
        if nextField(types, ref at) == null
        {
            return false
        }
    }

    return at.offset == 0 and types.kindOf(at.type) == .BlockPointer
}

// Returns whether the callers know without a clause that a view can go from a place of a parameter to another one of the same parameter.
//
// The elements of a block can change places in each call that can write there. What no other module can name is one place
// for them, so that only strict code of the module needs the clause.
func isMoveKnown(program: *const Program, types: *MemoryTypes, info: *const FunctionInfo, signature: *const StrictSignature, place, source: *const StrictPlace)->bool
    where ends types
{
    if place.root != .Param or source.root != .Param or place.index != source.index or place.index >= info.paramCount
    {
        return false
    }

    return isSameBlock(program, info, place, source) or
           not signature.isAsked and
           isHiddenPart(program, types, info, place, source) and
           isHiddenPart(program, types, info, source, place)
}

impl MemoryChecker
{
    // Returns the place that a clause names, as its caller sees it: the whole object, for a hidden field of another module.
    private mtd const seenPlace(info: *const FunctionInfo, place: *const StrictPlace)->StrictPlace
    {
        let program = unwrap .program
        if program.units[info.unit].module == program.units[.info!.unit].module or not isHiddenPlace(program, info, place)
        {
            return deref place
        }

        return {root: .Param, index: place.index}
    }

    // Forgets what the functions of another source did.
    mtd startUnit()
    {
        .selfStores.clear()
        .relied.clear()
        .reliedKnown.clear()
        .selfTypes.clear()
        .selfFacts.clear()
        .tied.graphs.clear()
        .hiddenRelied.clear()
        .hiddenKnown.clear()
        .silentFindings.clear()
        .silentHiders.clear()
        .hiddenHeld.clear()
        .heldCallees.clear()
        .heldParts.clear()
        .heldGoals.clear()
    }

    // Starts to judge again, in another checker than the one of the first time.
    mtd startAgain(program: *const Program, signatures: *StrictSignatures)
        where .program keeps program
        where .signatures keeps signatures
        where .types keeps program
    {
        .program    = program
        .signatures = signatures
        .types.start(program, ref signatures.structs)
        .types.view(NoModule)
    }

    // Forgets what the last function relied on: each one says all that it needs.
    mtd startFunction()
    {
        .reliedKnown.clear()
        .selfTypes.clear()
        .selfFacts.clear()
        .hiddenKnown.clear()
    }

    // Tells whether an address of a type can show a part of an object of this type. The function relies on what is not known yet.
    //
    // What a closure or an interface captured is not known at all, nor what a source that is not strict does.
    private mtd factOf(type: TypeId, offset: u64)->SelfFact
    {
        if offset > Swag.U32.Max
        {
            return .Unknown
        }

        let key   = cast(u64, type) << 32 | offset
        let known = .selfFacts.find(key)
        if known != Swag.U64.Max
        {
            return known == 0 ? SelfFact.Unknown : known == 1 ? .Elsewhere : .Itself
        }

        let result = .readFact(type, offset)
        .selfFacts.set(key, cast(u64, cast(u8, result)))
        return result
    }

    private mtd readFact(type: TypeId, offset: u64)->SelfFact
    {
        let types = ref .program!.types
        let start = types.plainOf(type)
        if types.kindOf(start) != .Struct or
           offset == AnyOffset or
           offset > Swag.U32.Max or
           .types.wordAt(start, offset).use != .View
        {
            return .Unknown
        }

        let word = types.kindOf(types.plainOf(.types.wordAt(start, offset).type))
        if word != .Pointer and
           word != .BlockPointer and
           word != .Slice and
           word != .String and
           word != .CString
        {
            return .Unknown
        }

        let size  = types.sizeOf(start)
        let place = SelfPlace{start, size == 0 ? 0_u64 : offset % size}
        var step  = place
        for
        {
            let symbol = types.structOf(step.type).symbol
            if types.kindOf(step.type) != .Struct or
               symbol == 0 or
               not .program.units[.program.symbols[symbol].unit].isStrict
            {
                return .Unknown
            }

            if .hidesStores(.program.symbols[symbol].unit)
            {
                return .Itself
            }

            if not enterField(types, ref step)
            {
                break
            }
        }

        if .signatures!.selves.has(types, ref place)
        {
            return .Itself
        }

        let key = keyOf(types, ref place)
        if not .reliedKnown.contains(key)
        {
            .reliedKnown.set(key, 1)
            .relied.add(place)
        }

        return .Elsewhere
    }

    // Returns whether an object of a type can have a view of itself that a call gave it.
    private mtd canHaveOwnView(type: TypeId)->bool
    {
        let types = ref .program!.types
        if types.kindOf(types.plainOf(type)) != .Struct
        {
            return false
        }

        let known = .selfTypes.find(type)
        if known != Swag.U64.Max
        {
            return known == 1
        }

        var words: Array!{AddressWord}
        .listWords(type, 0, ref words)
        var result: bool
        for ref word in words where word.use == .View and .canOwn(type, word.target)
        {
            if .factOf(type, word.offset) == .Itself
            {
                result = true
                break
            }
        }

        .selfTypes.set(type, result ? 1_u64 : 0)
        return result
    }

    // Lists in `heldTypes` the types of the objects that a region stands for. Returns false when one of them is not known.
    private mtd listTypes(region: u32)->bool
    {
        .heldTypes.clear()
        let item = ref .graph.regions[region]
        if not item.isVaried
        {
            .heldTypes.add(item.type)
            return true
        }

        var isKnown = item.firstType != NoValue
        var at      = item.firstType
        while at != NoValue
        {
            let known = .graph.regionTypes[at]
            at = known.next
            if known.type == Native.Invalid
            {
                isKnown = false
                continue
            }

            .heldTypes.add(known.type)
        }

        return isKnown
    }

    // Returns whether one of the objects that a region stands for can have a view of itself that a call gave it.
    private mtd canHaveOwnViews(region: u32)->bool
    {
        if not .listTypes(region)
        {
            return true
        }

        for type in .heldTypes where .canHaveOwnView(type)
        {
            return true
        }

        return false
    }

    // Returns whether an object of a type can own what an address shows.
    private mtd canOwn(type, target: TypeId)->bool => .types.isOpaque(target) or .types.ownsInside(type, target)

    // Ends the views that an object of the function has of itself, when a call can have given them to it.
    private mtd pushOwnViews(region: u32)
    {
        .visits.start(.graph.regions.count)
        discard .visits.add(region)
        .chain.clear()
        .chain.add(region)
        var k = 0_u64
        while k < .chain.count
        {
            let holder = .chain[k]
            k += 1
            var at = .graph.regions[holder].firstLink
            while at != NoValue
            {
                let link = .graph.links[at]
                let next = .graph.find(link.region)
                at = link.next
                if link.kind == .Inside and .visits.add(next)
                {
                    .chain.add(next)
                }
            }

            var word    = .canHaveOwnViews(holder) ? .graph.regions[holder].firstWord : NoValue
            let isKnown = .listTypes(holder)
            while word != NoValue
            {
                let item = .graph.words[word]
                word         = item.next
                .graph.steps += 1
                let shown = .graph.regions[.graph.find(item.target)].type
                var isOwn = not isKnown
                for type in .heldTypes where not isOwn
                {
                    isOwn = .canOwn(type, shown) and .factOf(type, item.offset) == .Itself
                }

                if item.use == .View and isOwn
                {
                    .push(item.target)
                }
            }
        }
    }

    // Returns whether the functions of a source can store what the checker does not see, for the function that is judged.
    //
    // An imported module that is compiled from its sources has here each of its functions that can run. Each one is judged and
    // says what it stores, as those of the module of the judged function do. The program has no body of a module in a
    // library. A generic of an imported module takes nothing for granted of a type of the module that is compiled.
    private mtd const hidesStores(unit: u32)->bool
    {
        let source = ref .program!.units[unit]
        return source.module != .program.units[.info!.unit].module and
               (not source.isLazy or source.module == NoModule or .program.modules[source.module].isLibrary)
    }

    // ------------------------------------------------------------------------------------------------
    // What an object shows that is not in it

    // Lists the regions that a region is a part of, as long as there is one way only, itself first.
    private mtd listHolders(region: u32)
    {
        .chain.clear()
        var at = region
        for
        {
            .chain.add(at)
            let item = ref .graph.regions[at]
            if item.isLost or item.isMixed or item.isLoose
            {
                .chain.clear()
                return
            }

            var next = NoValue
            var link = item.firstLink
            while link != NoValue
            {
                let part = ref .graph.links[link]
                link = part.next
                if part.kind != .Inside and part.kind != .Same
                {
                    continue
                }

                if next != NoValue or part.kind == .Same
                {
                    .chain.clear()
                    return
                }

                next = .graph.find(part.region)
            }

            if next == NoValue or .chain.contains(next)
            {
                return
            }

            at = next
        }
    }

    // Returns whether a region is no part of the objects in `chain`: only fields of these that show something else lead to it.
    private mtd isApart(region, depth: u32, event: *const MemoryEvent)->bool
    {
        const MaxDepth = 6_u32
        let item = ref .graph.regions[region]
        if .chain.isEmpty() or
           depth == MaxDepth or
           item.isMixed or
           item.isOutline or
           item.firstAlias != NoValue or
           item.flags & .Global or
           .isCaptured(region) or
           .chain.contains(region)
        {
            return false
        }

        if item.flags != .Zero
        {
            // The caller keeps the parameters apart.
            return true
        }

        var isKnown: bool
        var isShown: bool     // One of the objects has it in a field, which tells what it is
        var isPart:  bool     // It is in another object, which tells where it is
        var at = item.firstLink
        while at != NoValue
        {
            let link   = .graph.links[at]
            let holder = .graph.find(link.region)
            at = link.next
            .graph.steps += 1
            switch link.kind
            {
            case .Inside:
                isKnown = true
                isPart  = true
                if not .isApart(holder, depth + 1, event)
                {
                    return false
                }

            case .Shown:
                isKnown = true
                let shows = ref .graph.regions[holder]
                let isIts = .chain.contains(holder) and .factOf(shows.type, link.first) == .Elsewhere
                if not isIts and (shows.flags != .Local or shows.firstAlias != NoValue)
                {
                    return false
                }

                isShown = isShown or isIts

            case .Same:
                return false

            default:
                continue
            }
        }

        if not isPart and .reachAt(region, event) > .outside[region] and .canBeInChain(item.type)
        {
            // The function stored it where others can reach it.
            return false
        }

        return isKnown and (isShown or not item.isLost)
    }

    // Returns whether an object of a type can be one of those in `chain`, or a part of one. A variable or a parameter is no object that the function
    // made.
    private mtd canBeInChain(type: TypeId)->bool
    {
        for region in .chain where .graph.regions[region].flags == .Zero
        {
            let known = .graph.regions[region].type
            if type == Native.Invalid or
               known == Native.Invalid or
               known == type or
               .types.ownsInside(known, type)
            {
                return true
            }
        }

        return false
    }

    // ------------------------------------------------------------------------------------------------
    // What the functions store

    // Finds the views of an object that the function gives to a field of the same object.
    private mtd findSelfStores()
    {
        .selfKnown.clear()
        .selfAccepted.clear()
        for i in .stores.count where not .graph.isOver()
        {
            let store = .stores[i]
            if store.target.region == NoValue or store.source == NoValue
            {
                continue
            }

            let holder = .graph.find(store.target.region)
            let source = .graph.find(store.source)
            if .graph.isFixed(source) or .graph.isFixed(holder)
            {
                continue
            }

            let known = selfKeyOf(ref store, holder, source)
            if .selfKnown.contains(known)
            {
                continue
            }

            .selfKnown.set(known, 1)
            discard .listTypes(holder)
            for k in .heldTypes.count
            {
                let type = .program!.types.plainOf(.heldTypes[k])
                let kind = .program.types.kindOf(type)
                if kind == .Struct or kind == .Record
                {
                    .readSelfStore(ref store, holder, source, type)
                }
            }
        }
    }

    private mtd readSelfStore(store: *const MemoryStore, holder, source: u32, type: TypeId)
    {
        let types = ref .program!.types
        let shown = .graph.regions[source].type
        if shown != Native.Invalid and
           not .types.ownsInside(type, shown) and
           not .types.holds(type, shown)
        {
            return
        }

        // What a parameter shows was there before the function made any object, and the caller keeps it apart from the other parameters.
        let value = store.callee != NoValue ? store.given : store.base
        let given = value != NoValue ? .paramOf(.sourceOf(value), 0) : NoValue
        if given != NoValue and not (.paramsOf(holder) & 1_u64 << Math.min(given, 63))
        {
            return
        }

        let size  = types.sizeOf(type)
        let first = store.target.first == AnyOffset or size == 0 ? AnyOffset : store.target.first % size
        let entry = .entryOf(holder, source)
        .listSources(source)
        var words: Array!{AddressWord}
        .listWords(type, 0, ref words)
        for ref word in words where word.use == .View and
                                    word.offset != AnyOffset and
                                    meets(word.offset, word.size, first, store.target.size) and
                                    .receives(holder, word.offset)
        {
            if entry != NoEntry
            {
                // An object that moves takes along what it has on the heap, and not a view of its own fields.
                // A sealed interface is taken to show nothing that its holder owns, which no source can then change.
                if .addSelfStore(store, type, word, entry) and .isOnHeap(holder, source) and not .types.isSealed(word.type)
                {
                    .selfAccepted.set(selfKeyOf(store, holder, source), 1)
                }
            }
            else if .graph.regions[holder].flags != .Local
            {
                let isOwn = .paramsOf(holder)
                if .listFields(holder, source, isOwn)
                {
                    for from in .shownBy where from != word.offset
                    {
                        .addForEach(store, type, word, shown, from)
                    }
                }
                else if .canShowHolder(store, holder, source, word, isOwn, type)
                {
                    .addForEach(store, type, word, shown, NoEntry)
                }
            }
        }
    }

    // Adds the same view for each object around the field that can own what is shown: which one has it is not known.
    private mtd addForEach(store: *const MemoryStore, type: TypeId, word: *const AddressWord, shown: TypeId, from: u64)
    {
        let types = ref .program!.types
        var step  = SelfPlace{type, word.offset}
        var other = SelfPlace{from != NoEntry ? type : 0_u32, from}
        for
        {
            let source = other.type != Native.Invalid ? other.offset : NoEntry
            if .canOwn(step.type, shown)
            {
                var part = deref word
                part.offset = step.offset
                discard .addSelfStore(store, step.type, ref part, AnyOffset, source)
            }

            // The other field can be in the same part of the object.
            let isBeside = other.type == Native.Invalid or
                           fieldAt(types, ref step) != fieldAt(types, ref other) or
                           not enterField(types, ref other)
            if isBeside
            {
                other.type = Native.Invalid
            }

            if not enterField(types, ref step)
            {
                return
            }
        }
    }

    // Returns whether an object owns a region behind an address, however many owners are between them.
    private mtd isOnHeap(holder, source: u32)->bool
    {
        .visits.start(.graph.regions.count)
        discard .visits.add(holder)
        .queue.clear()
        .queue.add(holder)
        var k = 0_u64
        while k < .queue.count
        {
            var word = .graph.regions[.queue[k]].firstWord
            k += 1
            while word != NoValue
            {
                let item = .graph.words[word]
                let next = .graph.find(item.target)
                word         = item.next
                .graph.steps += 1
                if item.use != .Owned or .graph.regions[next].isLoose or not .visits.add(next)
                {
                    continue
                }

                if next == source
                {
                    return true
                }

                .queue.add(next)
            }
        }

        return false
    }

    // Returns whether an address of a region is one that shows one of `sources`.
    private mtd receives(holder: u32, offset: u64)->bool
    {
        let word = .graph.wordOf(holder, offset)
        return word == NoValue or .sources.contains(.graph.find(.graph.words[word].target))
    }

    // Lists in `sources` a region, and those that can be a part of it.
    private mtd listSources(source: u32)
    {
        .sources.start(.graph.regions.count)
        discard .sources.add(source)
        for ref link in rangeOf(ref .backLinks, .backStart[source], .backStart[source + 1] - .backStart[source]) where link.kind == .Inside
        {
            discard .sources.add(link.region)
        }
    }

    // Returns where a region is in one that has it, or `NoEntry` when it is not a part of it.
    private mtd entryOf(holder, source: u32)->u64
    {
        if holder == source
        {
            return 0
        }

        .visits.start(.graph.regions.count)
        discard .visits.add(source)
        .queue.clear()
        .queue.add(source)
        var result = NoEntry
        var k      = 0_u64
        while k < .queue.count
        {
            var at = .graph.regions[.queue[k]].firstLink
            k += 1
            while at != NoValue
            {
                let link = .graph.links[at]
                let next = .graph.find(link.region)
                at = link.next
                .graph.steps += 1
                if link.kind != .Inside and link.kind != .Same
                {
                    continue
                }

                if next == holder
                {
                    let first = link.kind == .Same ? AnyOffset : link.first
                    result = result == NoEntry or result == first ? first : AnyOffset
                }
                else if .visits.add(next)
                {
                    .queue.add(next)
                }
            }
        }

        return result
    }

    // Lists in `shownBy` the fields of an object that alone show a region, or something that this region can be, beside what the caller keeps
    // apart. Returns false when something else leads to it.
    private mtd listFields(holder, source: u32, isOwn: u64)->bool
    {
        .shownBy.clear()
        .visits.start(.graph.regions.count)
        discard .visits.add(source)
        .queue.clear()
        .queue.add(source)
        var k = 0_u64
        while k < .queue.count
        {
            let item = deref ref .graph.regions[.queue[k]]
            k += 1
            if item.flags != .Zero
            {
                let isApart = item.firstAlias == NoValue and
                              not (item.flags & .Global) and
                              (not (item.flags & .Param) or not (isOwn & 1_u64 << Math.min(item.root, 63)))
                if not isApart
                {
                    return false
                }

                continue
            }

            var at      = item.firstLink
            var isKnown = false
            var isShown = false
            while at != NoValue
            {
                let link = .graph.links[at]
                let next = .graph.find(link.region)
                at = link.next
                .graph.steps += 1
                switch link.kind
                {
                case .Inside:
                    isKnown = true
                    if .visits.add(next)
                    {
                        .queue.add(next)
                    }

                case .Shown:
                    isKnown = true
                    if next == holder and link.first != AnyOffset
                    {
                        isShown = true
                        if not .shownBy.contains(link.first)
                        {
                            .shownBy.add(link.first)
                        }
                    }
                    else if .graph.regions[next].flags != .Local
                    {
                        return false
                    }

                case .Same:
                    return false

                default:
                    continue
                }
            }

            if not isKnown or item.isMixed or item.isLost and not isShown
            {
                return false
            }
        }

        return true
    }

    // Returns the parameters that lead to a region, one bit for each.
    private mtd paramsOf(region: u32)->u64
    {
        var result: u64
        .climb(region, 0, WholeSize, [])
        for ref root in .climbed where root.flags & .Param
        {
            result |= 1_u64 << Math.min(root.index, 63)
        }

        return result
    }

    // Returns whether a view from elsewhere can show the object that receives it, by a way that the caller of the function does not judge:
    // from a global, or from something that the same parameter leads to.
    private mtd canShowHolder(store: *const MemoryStore, holder, source: u32, word: *const AddressWord, isOwn: u64, type: TypeId)->bool
    {
        // An object that is copied as a whole gives each field what the same field had.
        let size    = .program!.types.sizeOf(type)
        let isWhole = store.target.size != WholeSize and store.target.size >= size and size != 0
        if isWhole
        {
            return false
        }

        let own = .graph.wordOf(holder, word.offset)
        if own != NoValue and .graph.find(.graph.words[own].target) == source
        {
            return false
        }

        .climb(source, store.first, store.size, [], store.base)
        if .climbed.isEmpty()
        {
            return true
        }

        for ref root in .climbed
        {
            let isGlobal = root.flags & .Global and
                           (root.shown != NoValue or .types.holds(.graph.regions[root.region].type, type))
            if isGlobal or root.flags & .Param and isOwn & 1_u64 << Math.min(root.index, 63)
            {
                return true
            }
        }

        return false
    }

    // Tells that an address of a type receives a view of what the same object has at `entry`, or anywhere.
    // With `from`, this is what this field of the object shows. Returns whether the function is in the source of the type.
    private mtd addSelfStore(store: *const MemoryStore, type: TypeId, word: *const AddressWord, entry: u64, from = NoEntry)->bool
    {
        let types = ref .program!.types
        var place = SelfPlace{type, word.offset}
        if entry != AnyOffset
        {
            // The smallest object that has both.
            var rest = entry
            for
            {
                let index = fieldAt(types, ref place)
                if index == NoValue
                {
                    break
                }

                let field = ref types.fields[index]
                let isIn  = field.offset <= rest and rest < field.offset + types.sizeOf(field.type)
                let item  = types.plainOf(field.type)
                if not isIn or types.kindOf(item) != .Struct and types.kindOf(item) != .Record
                {
                    break
                }

                rest  -= field.offset
                place = {item, place.offset - field.offset}
            }
        }

        let symbol = types.kindOf(place.type) == .Struct ? types.structOf(place.type).symbol : 0_u32
        let unit   = symbol != 0 ? .program.symbols[symbol].unit : NoValue
        var item   = SelfStore{place: place, from: {from != NoEntry ? type : 0_u32, from != NoEntry ? from : 0_u64}}
        let isOwn  = unit == NoValue or unit == .info!.unit
        item.isApart = not isOwn and .program.units[unit].isStrict
        if item.isApart
        {
            let count = .findings!.count
            .report(.StrictErrEscapingView, store.at, {"field", .fieldText(place.type, place.offset, word.size)}, {"type", String.from(.program.typeName(place.type))})
            if .findings.count != count
            {
                item.finding = #move .findings.back()
                .findings.resize(count)
            }
        }

        .selfStores.add(#move item)
        return isOwn
    }
}

// Tells which view goes to which place of an object.
func selfKeyOf(store: *const MemoryStore, holder, source: u32)->u64 => mixed(mixed(mixed(holder, source), store.target.first), store.target.size)
