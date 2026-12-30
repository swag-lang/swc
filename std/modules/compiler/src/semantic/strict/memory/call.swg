#global internal
#global namespace Semantic

using Core

// What a call does to the places of its caller, as its signature says.

// Tells where a callee keeps something, from the place that is said.
private enum KeptAt: u8
{
    Any        // Nothing says it
    Place      // In the place and what it owns
    Object     // In the objects that the place shows
    Both
}

// Holds the region of the objects that a call without clause made.
struct NewObject
{
    region: u32
    at:     u32     // The call
}

// Holds what a call gave from a place that owns the objects of its type.
struct GivenItem
{
    region: u32     // What the result shows
    item:   u32     // The objects that the place owns
    holder: u32     // Where the place is
}

// Holds a region that a view can show, and which part of it.
struct ShownPart
{
    region:  u32
    first:   u64
    size:    u64
    isExact: bool     // It has the type that the view shows, and nothing else in it has
    told:    u32      // As in [[Compiler.Semantic.RegionLink]]
}

// Holds where an object starts in its region, and the type to read it by.
private struct ObjectStart
{
    first: u64
    type:  TypeId
}

// Holds a part for the types of a group, each one being a bit.
struct GoalPart
{
    region: u32
    first:  u64
    size:   u64
    shown:  u64     // Types that a view of the part can have
    exact:  u64     // Those that it has itself, and that nothing else in it has
}

// Holds what the addresses of a type can show among the places that a call receives.
struct ShownType
{
    type:   TypeId
    region: u32 = NoValue     // One that is any of these parts already
    parts:  Array!{ShownPart}
}

// Holds a value whose addresses are still to read.
struct ShownStep
{
    region: u32
    first:  u64
    size:   u64
    from:   TypeId     // Of the value, or `Invalid`
    depth:  u32
    goals:  u64     // Types of the group that are searched there
}

// Addresses behind addresses that a search follows by their type, and those from which the regions of one type share their words.
// From the first number on, it only follows what the code wrote: an event looks at the type of what else is there. What a call writes goes
// to the last level.
const MaxDepth         = 4_u32
private const MaxPaths = 1_u32

// Holds what a search found behind a place, for the next one that asks the same.
struct ShownList
{
    source:  MemoryPlace
    type:    TypeId
    first:   u32
    count:   u32
    call:    u32     // The last call that knows it to hold, or 0 when it always does
    seen:    u32     // Where what the search read without a type starts in `seen`, for the others
    seenEnd: u32
}

// For a region that a search passed: only what tells how it was read counts.
private const NoWord = Swag.U32.Max - 1

// Holds something that a search read and that no type tells, so that its answer holds as long as this is the same.
struct SeenRegion
{
    region: u32
    word:   u32     // The only address that was read, `NoValue` for all of them, or `NoWord` when the search only passed
    offset: u64     // Of this address
    state:  u64
}

impl MemoryChecker
{
    // Lists the addresses that a value of a type has, which is a part of the work of the function.
    private mtd listWords(type: TypeId, offset: u64, words: *Array!{AddressWord})
    {
        let first = words.count
        .types.addWords(type, offset, words)
        .graph.steps += words.count - first
    }

    mtd readCall(at: u32, inst: *const IrInst)
    {
        let args   = rangeOf(ref .code!.arguments, inst.b, inst.imm)
        let callee = .callees[at]
        if .isEnd[at]
        {
            .readDrop(at, args, callee)
            if callee != NoValue
            {
                .readClosures(at, args, callee)
            }

            return
        }

        if not .threads.isEmpty() and .bindThread(inst)
        {
            return
        }

        if callee == NoValue
        {
            if inst.op != .CallIndirect or not .callClosure(at, inst, args)
            {
                .readUnknownCall(inst, args)
                .readClosures(at, args, NoValue)
            }

            return
        }

        .callFunction(at, inst, args, callee, {})
    }

    // Reads what a call to a function does. For a closure, `captured` is the place of what it captured.
    private mtd callFunction(at: u32, inst: *const IrInst, args: [..] const IrValue, callee: u32, captured: MemoryPlace)
    {
        let program   = unwrap .program
        let info      = ref program.functions[callee]
        let signature = .signatures!.of(callee)
        if info.kind == .View
        {
            .readCast(inst, args, info)
            return
        }

        if signature.context == .Gives
        {
            .bindContext(at, inst)
            return
        }

        if signature.isRuntime
        {
            return
        }

        if callee == .signatures.ownerOf
        {
            .readWhole(at, inst, args)
            return
        }

        let isStored = returnsInMemory(program, info.returnType)
        var params: Array!{MemoryPlace}
        .readArguments(args[isStored and args.count != 0 ? 1_u64 : 0 to], info, ref params)
        if captured.region != NoValue
        {
            params.add(captured)
        }

        // Two values change places that nothing known here tells apart: what is known stays true.
        if signature.isExchange and .isSamePlace(ref params[0], ref params[1])
        {
            return
        }

        if .copiesOwnedList(info, params.toSlice())
        {
            .items.add({at, NoValue})
        }

        // What the result shows.
        var shown: Array!{MemoryPlace}
        if info.returnType != Native.Void and .types.hasView(info.returnType)
        {
            .readShown(callee, params.toSlice(), ref shown)
        }

        // What it ends.
        var isDropping: bool
        for ref clause in signature.clauses
        {
            if clause.kind == .Drops
            {
                let type = program.clausePlaces[clause.firstPlace].type
                isDropping = true
                .drops.add({at, type})
                .addDrops(at, callee, type, params.toSlice())
            }
        }

        for ref fact in signature.found where fact.kind == .Drops
        {
            isDropping = true
            .drops.add({at, fact.place.type})
        }

        for ref clause in signature.clauses where clause.kind == .Ends
        {
            for ref written in rangeOf(ref program.clausePlaces, clause.firstPlace, clause.placeCount)
            {
                let place = placeOfEnd(program, info, written)
                .addEnd(at, callee, ref place, params.toSlice(), isDropping)
            }
        }

        for ref fact in signature.found where fact.kind == .Ends
        {
            .addEnd(at, callee, ref fact.place, params.toSlice(), isDropping)
            if fact.origin.param
            {
                .events.backPtr().origin = fact.origin
            }
        }

        // A function of the module that says what it does shows by itself what is hidden in the places that it receives.
        let unit = ref program.units[info.unit]
        .isTelling = not signature.isInferred and unit.isOfModule() and unit.isStrict
        defer .isTelling = false

        // The elements of an object that it receives can show the blocks of this object.
        for i in params.count where signature.blockViews & 1_u64 << Math.min(i, 63) != 0
        {
            .keepOwnBlocks(at, params[i], callee)
        }

        // What it keeps.
        for ref clause in signature.clauses where clause.kind == .Keeps
        {
            let subject = placeOf(program, info, ref clause.subject)
            if .isViewless(ref subject, info)
            {
                continue
            }

            let target = .resolve(ref subject, params.toSlice())
            for ref written in rangeOf(ref program.clausePlaces, clause.firstPlace, clause.placeCount)
            {
                let known  = placeOf(program, info, written)
                let place  = .seenPlace(info, ref known)
                var source = .resolve(ref place, params.toSlice())
                if source.region != NoValue and target.region != NoValue
                {
                    // The clause names what is kept, and not what this leads to, unless it names the same parameter again.
                    let isSelf = place.count == 0 and place.root == .Param and subject.root == .Param and place.index == subject.index
                    source.isValue = isGenericValue(program, info, ref place)
                    .isNarrow      = not isSelf and place.count == known.count
                    .keepsGlobal   = place.root == .Global
                    .isAtField     = program.checksClauses and
                                     subject.count != 0 and
                                     place.count == 0 and
                                     program.types.storageKind(target.type) == .Pointer
                    // `value keeps value` puts no view of the object in itself: it moves the ones that the object has.
                    var own: Array!{MemoryPlace}
                    if isSelf and subject.count == 0 and .listOwnViews(target, ref own)
                    {
                        if not own.isEmpty()
                        {
                            .keep(at, target, own.toSlice(), callee, KeptAt.Any)
                        }
                    }
                    else
                    {
                        .keep(at, target, [source], callee, subject.count != 0 ? KeptAt.Both : KeptAt.Any)
                    }

                    .keepsGlobal = false
                    .isNarrow    = false
                    .isAtField   = false
                }
            }
        }

        for ref fact, i in signature.found where fact.kind == .Keeps
        {
            if .isInGroup(fact)
            {
                .keepGroup(at, callee, i, params.toSlice())
                continue
            }

            let target = .resolve(ref fact.place, params.toSlice())
            let source = .resolve(ref fact.source, params.toSlice())
            if source.region != NoValue and target.region != NoValue
            {
                .keepsGlobal = fact.source.root == .Global
                .isAtField = program.checksClauses and
                             fact.place.count != 0 and
                             fact.source.count == 0 and
                             program.types.storageKind(target.type) == .Pointer and
                             not fact.isFar and
                             not fact.isMade and
                             not fact.isBehind and
                             not info.isClosure
                .keep(at, target, [source], callee, info.isClosure ? KeptAt.Any : fact.isBehind ? KeptAt.Object : fact.place.count != 0 ? KeptAt.Place : KeptAt.Any)
                .isAtField   = false
                .keepsGlobal = false
                if fact.isMade
                {
                    .madeOf = NoValue
                    .keepMade(at, target, target.region, target.first, target.type, [source], callee, 0)
                }
            }
        }

        if shown.isEmpty() and .givesElement(callee)
        {
            shown.add(params[0])
            if .isOwnedList(ref params[0])
            {
                .gives.add(at)
            }
        }

        .readClosures(at, args, callee)
        let named = shown.count
        .readGiven(at, callee, info, rangeOf(ref params, 0, info.paramCount), ref shown)
        if shown.isEmpty()
        {
            .nameNew(at, inst, info)
            return
        }

        let given = TypeTable.isAddress(program.types.storageKind(info.returnType)) ? .types.targetOf(info.returnType) : info.returnType
        if .types.hidesClosure(given) or .isMovedClosure(given)
        {
            .noteGiven(at, shown.toSlice(), callee, {region: NoValue}, false)
        }

        .namedCount = named
        var isMade = signature.makesResult
        var isOld  = .isAlsoOld(callee)
        for ref fact in signature.found where fact.kind == .Result
        {
            isMade = isMade or fact.isMade
            isOld  = isOld or not fact.isMade
        }

        if isMade and
           not isOld and
           not (program.types.get(program.types.plainOf(info.returnType)).flags & .Const)
        {
            // Nobody else has the new object, whatever it shows.
            .gives.add(at)
        }

        if isStored
        {
            if args.count != 0 and .isAddress(args[0])
            {
                .isOnlyNumbers = unit.isStrict and
                                 (not signature.isInferred or signature.isFound) and
                                 not isMade and
                                 named == shown.count and
                                 .areNumbers(shown.toSlice())
                let region = .regionOf[args[0]]
                let first  = .shiftOf[args[0]]
                let writesResult = .result != NoValue and first == 0 and
                                   .graph.find(region) == .graph.find(.result) and
                                   program.types.plainOf(info.returnType) == program.types.plainOf(.info!.returnType) and
                                   .types.hasUnion(info.returnType, isTagged: false)
                .showIn(region, first, info.returnType, shown.toSlice(), 0, writesResult ? at : NoValue)
                .isOnlyNumbers = false
                if isMade
                {
                    .madeOf = NoValue
                    let place = MemoryPlace{region: .regionOf[args[0]], first: .shiftOf[args[0]], type: info.returnType}
                    .keepMade(at, place, place.region, place.first, place.type, shown.toSlice(), callee, 0)
                }
            }
        }
        else if inst.dst != NoValue and
                inst.type == .I64 and
                TypeTable.isAddress(program.types.storageKind(info.returnType))
        {
            let type   = .types.targetOf(info.returnType)
            let region = .graph.add(.Zero, 0, type)
            .graph.regions[region].isEmpty = true
            .startShown(info.returnType)
            discard .showParts(region, type, .types.goalOf(info.returnType, type), shown.toSlice(), true)
            .showBehind(region, 0, type, shown.toSlice(), 0)
            if isMade or not .canShowOne([type], shown.toSlice()[0 until named])
            {
                // Nothing that the signature names can have it: the callee made it.
                .graph.regions[.graph.find(region)].isMade = true
                .hasMade = true
            }

            if signature.makesResult
            {
                .showNamed(region, type, callee, params.toSlice())
            }
            else if isMade
            {
                .madeOf = NoValue
                .graph.putInside(region, {kind: .Inside, region: .madeBy(shown.toSlice()), first: 0, size: WholeSize})
                .graph.regions[.graph.find(region)].isLoose = true
            }

            .graph.regions[.graph.find(region)].isEmpty = false
            .bind(inst.dst, region, type != Native.Invalid ? 0_u64 : AnyOffset)
        }
    }

    // Returns whether two arguments lead to the same place for all that the checker knows.
    private mtd isSamePlace(left, right: *const MemoryPlace)->bool
    {
        return left.region != NoValue and
               right.region != NoValue and
               .graph.find(left.region) == .graph.find(right.region) and
               left.first == right.first and
               left.size == right.size and
               left.type == right.type
    }

    // Finds what each argument leads to, by the number of its parameter.
    private mtd readArguments(args: [..] const IrValue, info: *const FunctionInfo, params: *Array!{MemoryPlace})
    {
        let types = ref .program!.types
        var at    = 0_u64
        for i in info.paramCount
        {
            let type   = types.plainOf(.program.params[info.firstParam + i].type)
            let kind   = types.storageKind(type)
            let isHeld = TypeTable.isAggregate(kind)
            let target = isHeld ? type : .types.targetOf(type)
            var place  = MemoryPlace{type: target, isHeld: isHeld}
            if at < args.count and .isAddress(args[at]) and kind != .Function
            {
                place.region = .regionOf[args[at]]
                place.first  = .shiftOf[args[at]]
                place.base   = .baseOf[args[at]]
                place.size   = (isHeld or kind == .Pointer) and target != Native.Invalid and target != Native.Void ? types.sizeOf(target) : WholeSize
                if kind == .Pointer and place.first == AnyOffset and place.size != 0 and place.size != WholeSize
                {
                    .readIndexedSpan(ref place, args[at])
                }

                if place.first == 0
                {
                    .graph.hint(place.region, target)
                }
            }

            params.add(place)
            at += TypeTable.isPair(kind) ? 2_u64 : 1
        }
    }

    // Records the span of a fixed-array argument for checking ends clauses. Its individual element is still unknown.
    private mtd readIndexedSpan(place: *MemoryPlace, address: IrValue)
    {
        let first = .indexFrom[address]
        if first == AnyOffset
        {
            return
        }

        let room  = .indexedRoom(address, place.size)
        let width = .types.sizeOf(.graph.regions[.graph.find(place.region)].type)
        if room == 0 or first >= width or place.size > width - first or room - 1 > width - first - place.size
        {
            return
        }

        place.indexedFirst = first
        place.indexedSize  = room - 1 + place.size
    }

    // Finds the mark of a fixed array index, accepting only the displacement of the array field recorded by lowering.
    private mtd indexedRoom(address: IrValue, size: u64)->u64
    {
        const MaxOffsets = 8
        var value  = address
        var offset = 0_u64
        for _ in MaxOffsets
        {
            if .writes[value] != 1
            {
                return 0
            }

            let room = .marks!.roomOf(value, deferredOffset: offset, accessSize: size)
            if room != 0
            {
                return room
            }

            let inst = ref .code!.code[.changedAt[value]]
            if inst.dst != value or not .isAddress(inst.a) or (inst.op != .Copy and inst.op != .Add)
            {
                return 0
            }

            if inst.op == .Add
            {
                let more = .constants[inst.b]
                if more >= AnyOffset - offset
                {
                    return 0
                }

                offset += more
            }

            value = inst.a
        }

        return 0
    }

    // Lists the places that the result of a function can show.
    private mtd readShown(callee: u32, params: [..] const MemoryPlace, shown: *Array!{MemoryPlace})
    {
        let program   = unwrap .program
        let info      = ref program.functions[callee]
        let signature = .signatures!.of(callee)
        if signature.isInferred and signature.isFound
        {
            for ref fact in signature.found where fact.kind == .Result
            {
                var place = .resolve(ref fact.place, params)
                if place.region != NoValue
                {
                    // The body told that the result only has what the place shows.
                    if fact.isView
                    {
                        .takeShown(ref place)
                    }

                    shown.add(place)
                }
            }

            return
        }

        if signature.hasResult
        {
            for ref clause in signature.clauses where clause.kind == .Result
            {
                for ref written in rangeOf(ref program.clausePlaces, clause.firstPlace, clause.placeCount)
                {
                    let known = placeOf(program, info, written)
                    let seen  = .seenPlace(info, ref known)
                    let place = .resolve(ref seen, params)
                    if place.region != NoValue
                    {
                        shown.add(place)
                    }
                }
            }

            return
        }

        for ref place, i in params where signature.result & 1_u64 << Math.min(i, 63) and place.region != NoValue
        {
            shown.add(place)
        }
    }

    // Leaves in a place only what its addresses show. What it owns is a part of it: its storage is nothing that the result has.
    private mtd takeShown(place: *MemoryPlace)
    {
        let types = ref .program!.types
        place.isHeld = true
        for _ in MaxDepth
        {
            if place.type == Native.Invalid or not TypeTable.isAddress(types.storageKind(place.type))
            {
                return
            }

            let word = ref .graph.words[.graph.wordAt(place.region, place.first, ref .types)]
            if word.use != .Owned
            {
                return
            }

            place.region = word.target
            place.first  = word.shift
            place.size   = WholeSize
            place.type   = .types.targetOf(place.type)
        }
    }

    // What a value shows goes with it, to each place of the callee that can have it.
    private mtd readGiven(at, callee: u32, info: *const FunctionInfo, params: [..] const MemoryPlace, shown: *Array!{MemoryPlace})
    {
        let types = ref .program!.types
        for i in info.paramCount
        {
            let param = ref .program.params[info.firstParam + i]
            if not param.isMove and not param.isForward or params[i].region == NoValue
            {
                continue
            }

            if .types.hasView(param.type)
            {
                // What the check found in the body tells where the value went.
                let signature = .signatures!.of(callee)
                let isTold    = .program.checksClauses and signature.isInferred and signature.isFound
                for k in info.paramCount where k != i and not isTold
                {
                    let other = ref .program.params[info.firstParam + k]
                    let kind  = types.kindOf(types.plainOf(other.type))
                    let isSet = (kind == .Pointer or kind == .BlockPointer or kind == .Slice) and
                                not other.isConst and
                                not (types.get(types.get(other.type).element).flags & .Const) and
                                not (types.get(other.type).flags & .Const)
                    if isSet and params[k].region != NoValue and .types.leadsTo(other.type, param.type)
                    {
                        .isNarrow = true
                        .keep(at, params[k], [params[i]], callee)
                        .isNarrow = false
                    }
                }

                if info.returnType != Native.Void and .types.hasView(info.returnType)
                {
                    shown.add(params[i])
                }
            }

            if param.isMove and params[i].isHeld
            {
                .move(at, params[i], callee)
                .events.backPtr().param = i
                .endValue(at, params[i])
                for k in info.paramCount where k != i and params[k].region != NoValue
                {
                    .circles.add({at, params[k], types.plainOf(param.type)})
                }
            }
        }
    }

    // Adds what a call releases of a generic type: what these values own, wherever its arguments have them.
    private mtd addDrops(at, callee: u32, type: TypeId, params: [..] const MemoryPlace)
    {
        let program = unwrap .program
        let types   = ref program.types
        let info    = ref program.functions[callee]
        let known   = program.lifetimes.tryFind(types.plainOf(type))
        let isPlain = known == null or not (known.value & .Drop)
        if isPlain and not .signatures!.structs.hasLists
        {
            return
        }

        for ref place, i in params where i < info.paramCount and place.region != NoValue
        {
            let given = types.plainOf(program.params[info.firstParam + i].type)
            let kind  = types.storageKind(given)
            if given == types.plainOf(type)
            {
                // The value is one of these itself, such as the pointer that a list receives: [[MemoryChecker.isDropSaidIn]] asks for a clause
                // for what it leads to.
                continue
            }

            if not TypeTable.isAddress(kind) and not TypeTable.isPair(kind) or types.get(given).flags & .Const
            {
                continue
            }

            let held = types.plainOf(.types.targetOf(given))
            if held == Native.Invalid or held == Native.Void
            {
                continue
            }

            // Each part that has such values, so that the caller says no more than this.
            var words: Array!{AddressWord}
            .listWords(held, 0, ref words)
            for ref word in words where word.use == .Owned or word.use == .Unknown
            {
                if isPlain and not word.isList and not word.isItem
                {
                    continue
                }

                let isBehind = word.target == Native.Invalid or word.target != Native.Void and (.types.holds(word.target, type) or .types.ownsInside(word.target, type))
                if not isBehind and not .isInside(held, types.plainOf(type), word.offset)
                {
                    continue
                }

                let size = kind == .Pointer ? word.size : WholeSize
                .events.add(MemoryEvent{
                    at: at,
                    kind: .Ends,
                    place: {region: place.region, first: shifted(place.first, word.offset), size: size, type: .typeAt(held, word.offset, word.size), base: place.base},
                    callee: callee,
                    param: cast(u32, i),
                    drops: types.plainOf(type),
                    isList: .isListOf(word, type),
                    hasItems: .signatures!.structs.hasLists})
            }
        }
    }

    // Returns whether a value of type `goal` is at an offset of a type, or around it.
    private mtd isInside(type, goal: TypeId, offset: u64)->bool
    {
        let types = ref .program!.types
        let item  = types.plainOf(type)
        if item == goal or offset == AnyOffset
        {
            return item == goal or .types.holds(item, goal)
        }

        if types.kindOf(item) == .Array
        {
            let element = types.get(item).element
            let width   = types.sizeOf(element)
            return width != 0 and .isInside(element, goal, offset % width)
        }

        if types.kindOf(item) != .Struct and types.kindOf(item) != .Record
        {
            return false
        }

        let layout = types.structOf(item)
        for i in layout.firstField until layout.firstField + layout.fieldCount
        {
            let field = ref types.fields[i]
            if offset >= field.offset and
               offset - field.offset < types.sizeOf(field.type) and
               .isInside(field.type, goal, offset - field.offset)
            {
                return true
            }
        }

        return false
    }

    // Adds what a call ends.
    private mtd addEnd(at, callee: u32, place: *const StrictPlace, params: [..] const MemoryPlace, isDropping: bool)
    {
        if place.root == .Class
        {
            .addClassEnd(at, callee, place)
            return
        }

        var found = .resolve(place, params)
        if found.region == NoValue
        {
            return
        }

        if place.isDeep
        {
            .endReached(at, callee, found)
            return
        }

        let program = unwrap .program
        let ending  = ref program.functions[callee]
        let isPart  = place.root == .Param and place.index < ending.paramCount and .effect == NoValue
        let isWay   = isPart and .isBehindView(place, program.params[ending.firstParam + place.index].type)
        var way     = StrictStep{AnyOffset, 0}
        if isWay
        {
            way = place.steps[0]
        }

        let param  = isWay ? place.index : NoValue
        let holder = isWay ? params[place.index] : MemoryPlace{}

        // The place can only be named again when one field leads to it.
        let wayAt = isWay and place.count == 2 ? shifted(holder.first, way.first) : AnyOffset
        if place.count == 2 and found.type == Native.Invalid
        {
            let shown = ref .graph.regions[.graph.find(found.region)]
            if shown.flags != .Fixed and not shown.isEmpty
            {
                .events.add(MemoryEvent{at: at, kind: .Ends, place: {region: found.region, type: shown.type}, callee: callee, effect: .effect,
                                        param: param, wayFirst: way.first, waySize: way.size, wayBase: holder.base, wayRegion: holder.region, wayAt: wayAt})
            }

            return
        }

        if place.count != 0 and
           program.types.kindOf(found.type) != .Enum and
           (TypeTable.isAddress(program.types.kindOf(found.type)) or TypeTable.isPair(program.types.kindOf(found.type)))
        {
            let word = .graph.words[.graph.wordAt(found.region, found.first, ref .types)]
            if word.use == .View or word.use == .Up
            {
                // What a view shows ends, and not the view.
                let shown = MemoryPlace{region: word.target, type: .types.targetOf(found.type)}
                let kind  = program.types.kindOf(shown.type)
                .events.add(MemoryEvent{at: at, kind: .Ends, place: shown, isStorage: kind != .Struct and kind != .Record, callee: callee, effect: .effect,
                                        param: param, wayFirst: way.first, waySize: way.size, wayBase: holder.base, wayRegion: holder.region, wayAt: wayAt})
                return
            }
        }

        let info    = ref program.functions[callee]
        let kind    = program.types.kindOf(found.type)
        let isWhole = place.root == .Param and
                      place.count == 0 and
                      not program.params[info.firstParam + place.index].isMe
        let isOwner = kind == .Struct or kind == .Record
        let capture = place.root == .Param and place.index == info.paramCount and place.count != 0
                      ? .captureRange(callee, place.steps[0].first)
                      : CaptureRange{AnyOffset, 0}
        let isRelease = place.root == .Param and place.count == 0 and info.kind == .Prototype
        let released  = isRelease ? .releases(callee, program.params[info.firstParam + place.index].isMe) : Native.Invalid
        let isDeleted = isWhole and isOwner and not found.isHeld and .deletes(callee, found.type) or released != Native.Invalid
        .events.add(MemoryEvent{
            at: at,
            kind: .Ends,
            place: found,
            isStorage: isWhole and not isOwner and not found.isHeld or isDeleted,
            isDeleted: isDeleted,
            released: released,
            callee: callee,
            param: place.root == .Param and .effect == NoValue ? place.index : NoValue,
            isGlobal: place.root == .Global,
            wayFirst: way.first,
            waySize: way.size,
            wayBase: holder.base,
            wayRegion: holder.region,
            wayAt: wayAt,
            effect: .effect,
            capture: capture.first,
            captureSize: capture.size})
        if place.root == .Param and
           place.index < info.paramCount and
           .effect == NoValue and
           not (isWhole and not isOwner)
        {
            .setObject(.events.backPtr(), callee, place.index, ref params[place.index])
        }

        if isDropping
        {
            .endItems(at, callee, ref found)
            .endValue(at, found)
        }
    }

    // Ends the objects of the lists in a place that a call ends, when the call says or shows that it ends such objects too. What the call
    // receives can lead to the list through a view or a captured variable, which `drops` alone does not reach.
    private mtd endItems(at, callee: u32, place: *const MemoryPlace)
    {
        if not .signatures!.structs.hasLists or
           place.type == Native.Invalid or
           place.first == AnyOffset
        {
            return
        }

        let types  = ref .program!.types
        let holder = .graph.regions[.graph.find(place.region)].type
        var words: Array!{AddressWord}
        .listWords(place.type, 0, ref words)
        for ref word in words
        {
            let offset = shifted(place.first, word.offset)
            let known  = holder != Native.Invalid and offset != AnyOffset ? .types.wordAt(holder, offset) : word
            if not known.isList and not known.isItem
            {
                continue
            }

            for drop in .drops where drop.at == at and drop.type != Native.Invalid and .isListOf(ref known, drop.type)
            {
                .events.add(MemoryEvent{
                    at: at,
                    kind: .Ends,
                    place: {region: place.region, first: offset, size: word.size, type: .typeAt(place.type, word.offset, word.size), base: place.base},
                    callee: callee,
                    drops: types.plainOf(drop.type),
                    isList: true,
                    hasItems: true})
            }
        }
    }

    // Ends all that a place leads to, when a function ended something there that no type tells.
    private mtd endReached(at, callee: u32, place: MemoryPlace)
    {
        var targets: Array!{u32}
        let seen = ref .reachedSeen
        seen.start(.graph.regions.count)
        var region = .graph.find(place.region)
        var step   = 0_u64
        for
        {
            var word = .graph.regions[region].firstWord
            while word != NoValue
            {
                let item   = ref .graph.words[word]
                let target = .graph.find(item.target)
                word         = item.next
                .graph.steps += 1
                if item.use != .None and
                   (step != 0 or meets(item.offset, 8, place.first, place.size)) and
                   seen.add(target)
                {
                    targets.add(target)
                }
            }

            if step == targets.count
            {
                break
            }

            region = targets[step]
            step   += 1
        }

        for target in targets
        {
            let shown = ref .graph.regions[target]
            if shown.flags != .Fixed and not shown.isEmpty
            {
                .events.add(MemoryEvent{at: at, kind: .Ends, place: {region: target, type: shown.type}, callee: callee, effect: .effect})
            }
        }
    }

    private mtd addClassEnd(at, callee: u32, place: *const StrictPlace)
    {
        .events.add(MemoryEvent{
            at: at,
            kind: .Class,
            place: {type: place.type, first: place.count != 0 ? place.steps[0].first : 0_u64, size: place.count != 0 ? place.steps[0].size : WholeSize},
            isStorage: place.count == 0,
            callee: callee,
            effect: .effect})
    }

    // A value ends, with all that it owns.
    private mtd readDrop(at: u32, args: [..] const IrValue, callee: u32)
    {
        if args.count == 0 or not .isAddress(args[0])
        {
            return
        }

        var place = .placeAt(args[0], 0, WholeSize)
        let type  = callee != NoValue ? .program!.functions[callee].receiver : Native.Invalid
        place.type = type != Native.Invalid ? .program!.types.plainOf(type) : .graph.regions[.graph.find(place.region)].type
        if place.type != Native.Invalid
        {
            place.size = .program!.types.sizeOf(place.type)
            if place.first == 0
            {
                .graph.hint(place.region, place.type)
            }
        }

        .drops.add({at, place.type})
        .events.add(MemoryEvent{at: at, kind: .Drops, place: place, callee: callee, name: .nameOf[args[0]]})
        .endValue(at, place)
    }

    // The end of a value can end what it shows, when the code that runs then says so.
    private mtd endValue(at: u32, place: MemoryPlace)
    {
        let first = .events.count
        .deep.clear()
        .effect = place.region
        .addEndEffects(at, place, 0)
        .effect = NoValue
        for i in first until .events.count
        {
            .events[i].effectType = place.type
        }
    }

    private mtd addEndEffects(at: u32, place: MemoryPlace, depth: u32)
    {
        let signatures = unwrap .signatures
        let enders     = signatures.enders()
        if enders.count == 0 or place.type == Native.Invalid or depth > MaxDepth and not .deep.add(place.type, 1)
        {
            return
        }

        let program = unwrap .program
        let types   = ref program.types
        let record  = types.get(place.type)
        switch record.kind
        {
        case .Array:
            .addEndEffects(at, {region: place.region, first: AnyOffset, size: types.sizeOf(record.element), type: types.plainOf(record.element)}, depth + 1)

        case .Pointer, .BlockPointer, .Slice:
            let word = .graph.wordAt(place.region, place.first, ref .types)
            let next = .graph.words[word].target
            .addEndEffects(at, {region: next, first: AnyOffset, type: .types.targetOf(place.type)}, depth + 1)

        case .Struct, .Record:
            for ender in enders where types.plainOf(program.functions[ender].receiver) == place.type
            {
                let info      = ref program.functions[ender]
                let signature = signatures.of(ender)
                for ref clause in signature.clauses where clause.kind == .Ends
                {
                    for ref written in rangeOf(ref program.clausePlaces, clause.firstPlace, clause.placeCount)
                    {
                        let known = placeOf(program, info, written)
                        if known.root == .Class
                        {
                            .addClassEnd(at, ender, ref known)
                        }
                        else if known.root == .Param and .isShown(ref known, place.type)
                        {
                            .addEnd(at, ender, ref known, [place], false)
                        }
                    }
                }
            }

            let layout = deref types.structOf(place.type)
            for i in layout.firstField until layout.firstField + layout.fieldCount
            {
                let field = ref types.fields[i]
                let use   = signatures.structs.useOf(i)
                let kind  = types.kindOf(types.plainOf(field.type))
                let isIn  = kind == .Struct or kind == .Record or kind == .Array
                if isIn or use == .Owned
                {
                    .addEndEffects(at, {region: place.region, first: shifted(place.first, field.offset), size: types.sizeOf(field.type), type: types.plainOf(field.type)}, depth + (isIn ? 0_u32 : 1))
                }
            }

        default:
            break
        }
    }

    // Returns the same for a place of a parameter of any type.
    private mtd isBehindView(place: *const StrictPlace, type: TypeId)->bool
    {
        let types = ref .program!.types
        let item  = types.plainOf(type)
        let held  = TypeTable.isAddress(types.kindOf(item)) ? types.plainOf(.types.targetOf(item)) : item
        let kind  = types.kindOf(held)
        return (kind == .Struct or kind == .Record) and .isShown(place, held)
    }

    // Returns whether a place of a parameter is an owned storage whose values show nothing, as the one of `Array!{u8}`: whatever the
    // function puts there is a copy.
    private mtd isViewless(place: *const StrictPlace, info: *const FunctionInfo)->bool
    {
        if place.root != .Param or place.index >= info.paramCount or place.count == 0 or place.isDeep
        {
            return false
        }

        let types = ref .program!.types
        let given = types.plainOf(.program.params[info.firstParam + place.index].type)
        var held  = TypeTable.isAddress(types.kindOf(given)) ? types.plainOf(.types.targetOf(given)) : given
        for i in place.count
        {
            let word = .types.wordAt(held, place.steps[i].first)
            if word.use != .Owned or
               word.target == Native.Invalid or
               word.target == Native.Void or
               place.steps[i].size > word.size
            {
                return false
            }

            held = word.target
        }

        return not .types.hasView(held)
    }

    // Returns whether a place of a receiver is behind something that it only shows.
    private mtd isShown(place: *const StrictPlace, type: TypeId)->bool
    {
        return place.count != 0 and .types.wordAt(type, place.steps[0].first).use == .View
    }

    // Returns whether a call through an address has no result in memory, by the type of the closure that it calls.
    private mtd isWithoutResult(args: [..] const IrValue)->bool
    {
        let last = args.count != 0 ? args[args.count - 1] : NoValue
        if last == NoValue or not .isAddress(last) or .shiftOf[last] == AnyOffset or .shiftOf[last] < 8
        {
            return false
        }

        let types = ref .program!.types
        let type  = .typeAt(.graph.regions[.graph.find(.regionOf[last])].type, .shiftOf[last] - 8, ClosureCaptureSize + 8)
        return types.kindOf(type) == .Closure and types.get(types.plainOf(type)).element == Native.Void
    }

    // A call through an address does what nothing says. Its result shows all that it received.
    private mtd readUnknownCall(inst: *const IrInst, args: [..] const IrValue)
    {
        let hasNoResult = .isWithoutResult(args)
        var shown: Array!{MemoryPlace}
        for value, i in args where .isAddress(value)
        {
            let isFirst = i == 0 and
                          not hasNoResult and
                          inst.type == .Void and
                          .graph.regions[.graph.find(.regionOf[value])].flags == .Local
            if not isFirst
            {
                var place = .placeAt(value, 0, WholeSize)
                place.type = .graph.regions[.graph.find(place.region)].type
                shown.add(place)
            }
        }

        if shown.isEmpty()
        {
            return
        }

        if inst.dst != NoValue and inst.type == .I64 and not Slice.contains(.marks!.counts, inst.dst)
        {
            let region = .graph.add(.Zero, 0, Native.Invalid)
            .graph.regions[region].isEmpty = true
            discard .show(region, Native.Invalid, shown.toSlice())
            .graph.regions[.graph.find(region)].isEmpty = false
            .bind(inst.dst, region, AnyOffset)
        }
        else if not hasNoResult and inst.type == .Void and shown.count < args.count and .isAddress(args[0])
        {
            let region = .graph.find(.regionOf[args[0]])
            let type   = .graph.regions[region].type
            if type != Native.Invalid and .types.hasView(type)
            {
                .namedCount = shown.count
                .showIn(region, .shiftOf[args[0]], type, shown.toSlice(), 0)
            }
        }
    }

    // ------------------------------------------------------------------------------------------------
    // What a view shows

    // Returns whether a fact is one of those that go together when they name the same place: a part of a parameter moves to another one. An object
    // that leads to everything around it gives one for each of its fields.
    private mtd const isInGroup(fact: *const StrictFact)->bool
    {
        let types = ref .program!.types
        return fact.kind == .Keeps and
               fact.place.root == .Param and
               fact.source.root == .Param and
               fact.place.index == fact.source.index and
               not .program.checksClauses and
               types.storageKind(fact.source.type) != .Closure
    }

    // Reads the facts of a function that go with the one at `first`, as one call that keeps all that they name. The first one of them does it.
    private mtd keepGroup(at, callee: u32, first: u64, params: [..] const MemoryPlace)
    {
        let found = ref .signatures!.of(callee).found
        let one   = ref found[first]
        var sources: Array!{MemoryPlace}
        for ref fact, i in found where fact.isBehind == one.isBehind and
                                   fact.isMade == one.isMade and
                                   .isInGroup(fact) and
                                   samePlace(ref fact.place, ref one.place)
        {
            if i < first
            {
                return
            }

            let source = .resolve(ref fact.source, params)
            if source.region != NoValue
            {
                if fact.source.count == 0 and fact.source.bytes == Native.Invalid
                {
                    // The whole object has the parts that the other facts name.
                    sources.clear()
                    sources.add(source)
                    break
                }

                sources.add(source)
            }
        }

        let target = .resolve(ref one.place, params)
        if sources.isEmpty() or target.region == NoValue
        {
            return
        }

        let isClosure = .program!.functions[callee].isClosure
        .keep(at, target, sources.toSlice(), callee, isClosure ? KeptAt.Any : one.isBehind ? KeptAt.Object : one.place.count != 0 ? KeptAt.Place : KeptAt.Any)
        if one.isMade
        {
            .madeOf = NoValue
            .keepMade(at, target, target.region, target.first, target.type, sources.toSlice(), callee, 0)
        }
    }

    // Lists what the views of an object show: what it can keep of itself, beside the blocks that it owns, which the signature of the callee
    // tells about. Returns false when the object has something else than views and owned blocks.
    private mtd listOwnViews(target: MemoryPlace, places: *Array!{MemoryPlace})->bool
    {
        if target.type == Native.Invalid
        {
            return false
        }

        var words: Array!{AddressWord}
        .listWords(target.type, 0, ref words)
        for word in words
        {
            if word.use != .View and word.use != .Owned or word.offset == AnyOffset or word.type == Native.Invalid or word.target == Native.Invalid
            {
                return false
            }
        }

        for word in words where word.use == .View
        {
            let shown = .graph.words[.graph.wordAt(target.region, shifted(target.first, word.offset), ref .types)]
            places.add({region: shown.target, first: shown.shift, type: word.target})
        }

        return true
    }

    // Leaves in each view of an object, also in what it owns, a view of each block that it owns.
    private mtd keepOwnBlocks(at: u32, object: MemoryPlace, callee: u32)
    {
        if object.region == NoValue or object.type == Native.Invalid
        {
            return
        }

        // A slice and a pointer show the object.
        let types = ref .program!.types
        var first = object
        let kind  = types.kindOf(types.plainOf(object.type))
        if kind == .Slice or kind == .Pointer or kind == .BlockPointer
        {
            let shown = .graph.words[.graph.wordAt(object.region, object.first, ref .types)]
            first     = {region: shown.target, first: shown.shift, type: types.get(types.plainOf(object.type)).element}
        }

        var places: Array!{MemoryPlace}
        var blocks: Array!{MemoryPlace}
        places.add(first)
        var i = 0_u64
        while i < places.count and places.count < 32
        {
            let place = places[i]
            i += 1
            var words: Array!{AddressWord}
            .listWords(place.type, 0, ref words)
            for word in words where word.use == .Owned and word.offset != AnyOffset and word.type != Native.Invalid
            {
                let shown = .graph.words[.graph.wordAt(place.region, shifted(place.first, word.offset), ref .types)]
                let block = MemoryPlace{region: shown.target, first: shown.shift, type: word.target}
                blocks.add(block)
                places.add(block)
            }
        }

        if blocks.isEmpty()
        {
            return
        }

        for place in places
        {
            .keep(at, place, blocks.toSlice(), callee, KeptAt.Any)
        }
    }

    // Leaves in a place of the caller the views that the callee keeps.
    private mtd keep(at: u32, target: MemoryPlace, sources: [..] const MemoryPlace, callee: u32, kept = KeptAt.Any)
    {
        let types = ref .program!.types
        let kind  = types.storageKind(target.type)
        var words: Array!{AddressWord}
        if target.type != Native.Invalid
        {
            .listWords(target.type, 0, ref words)
        }
        else if .program.functions[callee].slot == 0 or not .listObjectViews(target, ref words)
        {
            words.add({AnyOffset, 8, Native.Invalid, Native.Invalid, .Unknown})
        }

        let holder = .graph.regions[.graph.find(target.region)].type
        if .types.hidesClosure(holder) or not hasClosureWord(words.toSlice()) and .types.leadsToHidden(target.type)
        {
            .noteGiven(at, sources, callee, target, false)
        }
        else if not hasClosureWord(words.toSlice())
        {
            .noteGiven(at, sources, callee, target, true)
        }

        .startShown(target.type)
        .keptTypes.clear()
        .keptObjects.clear()
        .keepWords(at, target, target.region, target.first, words.toSlice(), sources, callee, 0)

        let isObject = TypeTable.isAddress(kind) and
                       target.size != WholeSize and
                       .graph.words[.graph.wordAt(target.region, target.first, ref .types)].use != .Owned
        if (kept == .Both or kept == .Object) and not isObject
        {
            .keepBehind(at, target, sources, callee, kept == .Object)
        }

        if kept != .Place and TypeTable.isAddress(kind) and target.size != WholeSize
        {
            // The field that the clause names shows an object, which can be what keeps the views.
            let shown = .graph.words[.graph.wordAt(target.region, target.first, ref .types)]
            let held  = .types.targetOf(target.type)
            if held != Native.Invalid and
               held != Native.Void and
               .types.hasView(held) and
               shown.use != .Owned and
               shown.use != .None
            {
                words.clear()
                .listWords(held, 0, ref words)
                .keepWords(at, {region: shown.target, first: shown.shift, type: held}, shown.target, shown.shift, words.toSlice(), sources, callee, 1)
            }
        }
    }

    // Lists the words of an object that a callee reaches without saying its type, as the receiver of an interface, from the type that the
    // caller knows it to have. A view that is kept at no known place would be in each field, also in those that own, whose end would then end
    // what the view shows. Returns false when this type is not told, or has no address that can show what something else owns.
    private mtd listObjectViews(target: MemoryPlace, words: *Array!{AddressWord})->bool
    {
        let region = ref .graph.regions[.graph.find(target.region)]
        if target.first != 0 or
           region.type == Native.Invalid or
           region.isMixed or
           .program!.types.storageKind(region.type) != .Struct
        {
            return false
        }

        .listWords(region.type, 0, words)
        for word in deref words where word.use == .View or
                                      word.use == .Unknown or
                                      word.use == .Owned and word.target != Native.Invalid and .types.hasView(word.target)
        {
            return true
        }

        words.clear()
        return false
    }

    private mtd keepWords(at: u32, place: MemoryPlace, region: u32, first: u64, words: [..] const AddressWord, sources: [..] const MemoryPlace, callee, depth: u32)
    {
        const ClosureWords = ClosureCaptureSize / 8 + 1
        let areClosures = .areClosures(sources)
        var ready       = 0_u64
        for word, i in words where i >= ready and not .graph.isOver()
        {
            if areClosures and word.use == .View and word.type == Native.Invalid
            {
                for ref source in sources
                {
                    let closure = MemoryPlace{region: source.region, first: source.first, size: ClosureWords * 8}
                    .keepClosure(region, shifted(first, word.offset), {source.region, source.first})
                    discard .copyClosure(at, {region: region, first: shifted(first, word.offset), size: ClosureWords * 8}, closure, callee)
                }

                ready = i + ClosureWords
                continue
            }

            let index = .graph.wordAt(region, shifted(first, word.offset), ref .types)
            if .graph.words[index].isItem and .keepItem(at, index, word.target, sources)
            {
                continue
            }

            if .graph.words[index].use == .Owned
            {
                if word.target != Native.Invalid and
                   .types.hasView(word.target) and
                   .isNext(.graph.words[index].target, word.target, depth)
                {
                    var inner: Array!{AddressWord}
                    .listWords(word.target, 0, ref inner)
                    .keepWords(at, place, .graph.words[index].target, 0, inner.toSlice(), sources, callee, depth + 1)
                }

                continue
            }

            let shown = .graph.add(.Zero, 0, word.target)
            .graph.regions[shown].isEmpty = true
            if .showParts(shown, word.target, .types.goalOf(word.type, word.target), sources, false)
            {
                .stores.add(MemoryStore{at: at, target: place, source: shown, first: 0, size: WholeSize, callee: callee, given: sources.count == 1 ? sources[0].base : NoValue, type: word.target, named: .isNarrow and sources.count == 1 ? .namedObject(sources[0], word.target) : Swag.U64.Max, wordRegion: region, wordFirst: shifted(first, word.offset), isOfGlobal: .keepsGlobal})
                .joinWord(index, place.region, shown, word.target != Native.Invalid ? 0_u64 : AnyOffset)
            }

            if depth == 0 or not .keptTypes.contains(word.target)
            {
                .keptTypes.add(word.target)
            }

            if word.target != Native.Invalid and .types.hasView(word.target)
            {
                .keptObjects.add({.graph.words[index].target, .graph.words[index].shift, word.target})
            }
        }
    }

    // Lets the objects that a named list shows keep the views that the list cannot have itself: the callee can have made these objects.
    //
    // `desk.notes keeps leaf` says so of the notes when no address in the list can show a leaf, or what a leaf shows. The function that writes
    // the clause is refused for all the other objects that it makes. With `isSaid`, a fact is about these objects and nothing else: see [[Compiler.Semantic.MemoryChecker.isTied]].
    private mtd keepBehind(at: u32, place: MemoryPlace, sources: [..] const MemoryPlace, callee: u32, isSaid: bool)
    {
        if not isSaid and .canShowOne(.keptTypes.toSlice(), sources)
        {
            return
        }

        for object, i in .keptObjects where not .graph.isOver()
        {
            var isKnown: bool
            for k in i
            {
                let other = ref .keptObjects[k]
                if other.type == object.type and
                   other.first == object.first and
                   .graph.find(other.region) == .graph.find(object.region)
                {
                    isKnown = true
                    break
                }
            }

            if not isKnown
            {
                .keepObject(at, place, object, object.region, object.first, object.type, sources, callee, 0)
            }
        }
    }

    private mtd keepObject(at: u32, place: MemoryPlace, object: *const ShownObject, region: u32, first: u64, type: TypeId, sources: [..] const MemoryPlace, callee, depth: u32)
    {
        var words: Array!{AddressWord}
        .listWords(type, 0, ref words)
        for word in words where word.target != Native.Invalid and not .graph.isOver()
        {
            if word.use == .Owned
            {
                if depth < MaxDepth and .types.hasView(word.target)
                {
                    let index = .graph.wordAt(region, shifted(first, word.offset), ref .types)
                    .keepObject(at, place, object, .graph.words[index].target, 0, word.target, sources, callee, depth + 1)
                }

                continue
            }

            let shown = .graph.add(.Zero, 0, word.target)
            .graph.regions[shown].isEmpty = true
            if .showParts(shown, word.target, .types.goalOf(word.type, word.target), sources, false)
            {
                let given = sources.count == 1 ? sources[0].base : NoValue
                .stores.add(MemoryStore{at: at, target: place, source: shown, first: 0, size: WholeSize, callee: callee, given: given, type: word.target, behind: .One, maker: object.type})
                .innerStores.add(MemoryStore{at: at, target: {region: region, first: shifted(first, word.offset)}, source: shown, first: 0, size: WholeSize, callee: callee})
                .joinWord(.graph.wordAt(region, shifted(first, word.offset), ref .types), region, shown, 0)
            }
        }
    }

    // Lets the views of a place show the objects that a function without clause made, which have views of what it received.
    private mtd keepMade(at: u32, place: MemoryPlace, region: u32, first: u64, type: TypeId, sources: [..] const MemoryPlace, callee, depth: u32)
    {
        var words: Array!{AddressWord}
        if type != Native.Invalid
        {
            .listWords(type, 0, ref words)
        }
        else
        {
            words.add({AnyOffset, 8, Native.Invalid, Native.Invalid, .Unknown})
        }

        for word in words where not .graph.isOver()
        {
            let index = .graph.wordAt(region, shifted(first, word.offset), ref .types)
            if .graph.words[index].use == .Owned
            {
                if depth < MaxDepth and word.target != Native.Invalid and .types.hasView(word.target)
                {
                    .keepMade(at, place, .graph.words[index].target, 0, word.target, sources, callee, depth + 1)
                }
            }
            else if word.target == Native.Invalid or .types.hasView(word.target)
            {
                let made = .madeBy(sources)
                .stores.add(MemoryStore{at: at, target: place, source: made, first: 0, size: WholeSize, callee: callee, type: word.target})
                .joinWord(index, region, made, 0)
            }
        }
    }

    // Finds the region of the objects that a function without clause can have made. One region stands for them all: they show each other, and
    // what the function received.
    private mtd madeBy(sources: [..] const MemoryPlace)->u32
    {
        if .madeOf != NoValue
        {
            return .madeOf
        }

        let made = .graph.add(.Zero, 0, Native.Invalid)
        .madeOf = made
        .newObjects.add({made, .current})
        .hasMade = true
        .graph.regions[made].isMade   = true
        .graph.regions[made].isVaried = true
        .graph.regions[made].isLoose  = true
        let shown = .graph.words[.graph.wordAt(made, AnyOffset, ref .types)].target
        .graph.putInside(shown, {kind: .Inside, region: made, first: 0, size: WholeSize})
        for ref source in sources
        {
            if not source.isHeld or source.type == Native.Invalid
            {
                .graph.putInside(shown, {kind: .Inside, region: source.region, first: source.first, size: source.size})
            }

            if source.type != Native.Invalid
            {
                // It can have what the place shows too: this is all that it can have of a value, or of a place that is an address.
                var parts: Array!{ShownPart}
                .addShownParts(source.region, source.first, source.size, source.type, ref parts, 0)
                for part in parts
                {
                    .graph.putInside(shown, {kind: .Inside, region: part.region, first: part.first, size: part.size})
                }
            }
        }

        .graph.regions[.graph.find(shown)].isLoose = true
        return made
    }

    // Lets the object that a result shows have views of what the `result keeps` clauses of the callee name. The body of
    // the callee has nothing further: see [[MemoryChecker.followsResult]].
    private mtd showNamed(region: u32, type: TypeId, callee: u32, params: [..] const MemoryPlace)
    {
        let program = unwrap .program
        .namedParts.clear()
        .madeTypes.clear()
        for ref clause in .signatures!.of(callee).clauses where clause.kind == .Result and clause.isNew
        {
            for ref written in rangeOf(ref program.clausePlaces, clause.firstPlace, clause.placeCount)
            {
                let known = placeOf(program, ref program.functions[callee], written)
                let place = .resolve(ref known, params)
                if place.region != NoValue
                {
                    .addNamed(ref place, known.count != 0, ref .namedParts)
                }
            }
        }

        .showMade(region, type)
    }

    // Lists what `result keeps y` names: the object, or what the addresses of the value show when it is a field. What the object owns has a name of
    // its own. The caller and the function that says the clause read it the same way, each one in its regions.
    private mtd addNamed(place: *const MemoryPlace, isField: bool, parts: *Array!{ShownPart})
    {
        if not place.isHeld
        {
            parts.add({place.region, place.first, place.size, false})
        }

        if not place.isHeld and not isField
        {
            return
        }

        var words: Array!{AddressWord}
        if place.type != Native.Invalid
        {
            .listWords(place.type, 0, ref words)
        }

        for word in words
        {
            let offset = shifted(place.first, word.offset)
            let index  = .isSettled ? .graph.wordOf(.graph.find(place.region), offset) : .graph.wordAt(place.region, offset, ref .types)
            if index != NoValue
            {
                parts.add({.graph.words[index].target, 0, WholeSize, false})
            }
        }
    }

    // Lets the object that a result shows have views of what the callee received, when none of the places that its signature names can have this
    // object: the callee made it then. A value that the callee received too is not asked, since its clause does not say it.
    private mtd showBehind(region: u32, first: u64, type: TypeId, sources: [..] const MemoryPlace, depth: u32, isList = false)
    {
        if type == Native.Invalid or not .types.hasView(type) or depth == 0 and .canShowOne([type], sources[0 until .namedCount])
        {
            return
        }

        var words: Array!{AddressWord}
        .listWords(type, 0, ref words)
        for word in words where word.target != Native.Invalid and not .graph.isOver()
        {
            let index = .graph.wordAt(region, shifted(first, word.offset), ref .types)
            if word.use == .Owned or word.isItem or isList
            {
                // The object of a pointer that a list owns is a part of the list, and its views are not nearer than those of the others.
                if .types.hasView(word.target) and .isNext(.graph.words[index].target, word.target, depth)
                {
                    .showBehind(.graph.words[index].target, 0, word.target, sources, depth + 1, word.isList)
                }
            }
            else
            {
                discard .showParts(.graph.words[index].target, word.target, .types.goalOf(word.type, word.target), sources, false)
            }
        }
    }

    // Lets the views of an object that a function made, and those of what it owns, show the named places that they can show by their type.
    private mtd showMade(region: u32, type: TypeId, isDeep = false, isList = false)
    {
        var words: Array!{AddressWord}
        .listWords(type, 0, ref words)
        for word in words where not .graph.isOver()
        {
            if word.use == .Owned or word.isItem or isList
            {
                if word.target == Native.Invalid or not .types.hasView(word.target)
                {
                    continue
                }

                let shown = .graph.words[.graph.wordAt(region, word.offset, ref .types)].target
                if not isDeep
                {
                    .showMade(shown, word.target, true, word.isList)
                    continue
                }

                // From there, the objects of one type are one region.
                var known = .madeTypes.find(word.target)
                if known == Swag.U64.Max
                {
                    known = .graph.add(.Zero, 0, word.target)
                    .madeTypes.set(word.target, known)
                    .showMade(cast(u32, known), word.target, true, word.isList)
                }

                .graph.unite(shown, cast(u32, known))
                continue
            }

            for part in .namedParts where .canShowPart(word.target, part)
            {
                let shown = .graph.words[.graph.wordAt(region, word.offset, ref .types)].target
                .graph.putInside(shown, {kind: .Inside, region: part.region, first: part.first, size: part.size})
                .graph.regions[.graph.find(shown)].isLoose = true
            }
        }
    }

    // Returns whether a view of a type can show a place that a clause names, and not only something that the place owns.
    private mtd canShowPart(type: TypeId, part: ShownPart)->bool
    {
        let known = .partType(part)
        return known == Native.Invalid or
               type == Native.Invalid or
               .program!.types.storageKind(type) == .Interface or
               .types.hasInline(known, type) or
               .types.hasInline(type, known)
    }

    // Returns the type of what a clause names.
    private mtd partType(part: ShownPart)->TypeId
    {
        let type = .graph.regions[.graph.find(part.region)].type
        return part.first == 0 and part.size == WholeSize ? type : .typeAt(type, part.first, part.size)
    }

    // Tells whether what a value owns is still to be read. From `MaxDepth` on, its objects of one type are one region, which is read once:
    // no level is left out, and the work stays the one of the types. Two values do not share these regions, for one can end before the other.
    private mtd isNext(region: u32, type: TypeId, depth: u32)->bool
    {
        if depth < MaxDepth
        {
            return true
        }

        let start = .graph.find(region)
        let known = .deep.find(type)
        if .graph.hasWords(start) or .graph.regions[start].flags != .Zero
        {
            // What the code wrote is there already.
            return .deep.add(1_u64 << 32 | start, 1)
        }

        if known != Swag.U64.Max
        {
            .graph.merge(cast(u32, known), start)
            return false
        }

        .deep.set(type, start)
        return true
    }

    // Returns whether places have only numbers, which are no part of an object that the places could lead to.
    private mtd areNumbers(places: [..] const MemoryPlace)->bool
    {
        let types = ref .program!.types
        for ref place in places
        {
            if place.type == Native.Invalid or
               place.bytes != Native.Invalid or
               TypeTable.isAggregate(types.storageKind(place.type)) or
               .types.hasWord(place.type)
            {
                return false
            }
        }

        return true
    }

    // Returns whether a type is the one of a struct, which no address of a number shows.
    private mtd isObject(type: TypeId)->bool
    {
        let kind = type != Native.Invalid ? .program!.types.storageKind(type) : TypeKind.Void
        return kind == .Struct or kind == .Record
    }

    // Tells what the addresses of a new value show.
    private mtd showIn(region: u32, first: u64, type: TypeId, sources: [..] const MemoryPlace, depth: u32, returnAt = NoValue)
    {
        if depth == 0
        {
            .startShown(type)
        }

        var words: Array!{AddressWord}
        .listWords(type, 0, ref words)
        for word in words where not .graph.isOver()
        {
            let index = .graph.wordAt(region, shifted(first, word.offset), ref .types)
            if word.use != .Owned
            {
                // Numbers lead to no object: there is none, or a new one that has no view.
                let checksStore = returnAt != NoValue and .graph.words[index].use == .View
                let shown       = checksStore ? .graph.add(.Zero, 0, word.target) : .graph.words[index].target
                if checksStore
                {
                    .graph.regions[shown].isEmpty = true
                }

                if not .isOnlyNumbers or not .isObject(word.target)
                {
                    discard .showParts(shown, word.target, .types.goalOf(word.type, word.target), sources, true)
                }

                let shift = word.target != Native.Invalid ? 0_u64 : AnyOffset
                if not checksStore
                {
                    .graph.words[index].shift = shift
                }

                .showBehind(shown, 0, word.target, sources, 0)
                if checksStore
                {
                    // Each call can write a different view into the same result.
                    let target = MemoryPlace{region: region, first: shifted(first, word.offset), size: word.size}
                    .stores.add(MemoryStore{at: returnAt, target: target, source: shown, first: shift, size: WholeSize, type: word.target, wordRegion: region, wordFirst: .graph.words[index].offset, isCallResult: true})
                    .joinWord(index, region, shown, shift)
                }
            }
            else if word.target != Native.Invalid and
                    .types.hasView(word.target) and
                    .isNext(.graph.words[index].target, word.target, depth)
            {
                .showIn(.graph.words[index].target, 0, word.target, sources, depth + 1)
            }
        }
    }

    // Tells that a region is what an address of a type can show among some places. Returns false when it can be in none.
    private mtd show(region: u32, type: TypeId, sources: [..] const MemoryPlace, isResult = false)->bool
    {
        .startShown(Native.Invalid)
        return .showParts(region, type, type, sources, isResult)
    }

    // Forgets what the places of the last call show. The addresses of a value of a type are those that will ask.
    private mtd startShown(type: TypeId)
    {
        .startGoals(type)
        .shownCall += 1
        .madeOf    = NoValue
        .deep.clear()
        .shownTypes.clear()
    }

    // Returns whether a result can be an object that trusted code made of the numbers of a place.
    //
    // A place that finds its objects by a number has them elsewhere, and one that is a part of the result does not have it. A result that shows
    // the place is a new object, unless the function called is trusted.
    private mtd isMadeOf(type, source: TypeId)->bool
    {
        if source == Native.Invalid or
           not .types.ownsNumbers(source) or
           .types.hasInline(type, source) or
           .types.reaches(source, type)
        {
            return false
        }

        let callee = .callees[.current]
        return not .types.leadsTo(type, source) or callee != NoValue and isTrustedWhole(ref .program!.functions[callee])
    }

    // Does the same as [[show]] for one address of a value: those of a same type show the same places.
    private mtd showParts(region: u32, type, goal: TypeId, sources: [..] const MemoryPlace, isResult: bool)->bool
    {
        const ManyParts = 8
        var known = NoValue
        for ref item, i in .shownTypes where item.type == goal
        {
            known = cast(u32, i)
        }

        if known == NoValue
        {
            known = cast(u32, .shownTypes.count)
            var found: Array!{ShownPart}
            for source in sources
            {
                let first = found.count
                .addParts(source, goal, ref found)
                let told = .isTelling ? .toldOf(source) : 0_u32
                for i in first until found.count
                {
                    found[i].told = told
                }
            }

            .shownTypes.add(ShownType{goal, NoValue, #move found})
        }

        let parts = ref .shownTypes[known].parts
        if parts.isEmpty()
        {
            // What the places cannot have themselves comes from elsewhere, or trusted code made it of their numbers: a node in a block of bytes.
            for source in sources where isResult
            {
                if source.region == NoValue or not .isMadeOf(type, source.type)
                {
                    .graph.link(region, {kind: .Shown, region: source.region, first: source.first, size: source.size})
                    continue
                }

                .graph.putInside(region, {kind: .Inside, region: source.region, first: source.first, size: source.size})
                .graph.regions[.graph.find(region)].isLoose  = true
                .graph.regions[.graph.find(region)].isCarved = true
            }

            return isResult
        }

        if parts.count == 1
        {
            let part = parts[0]
            if part.isExact
            {
                .graph.unite(region, part.region)
                return true
            }

            let item = isResult ? .itemIn(ref part, type) : NoValue
            if item != NoValue
            {
                .givenItems.add({region, item, part.region})
            }

            // Two calls that show the same place give the same region.
            let key = cast(u64, .graph.find(part.region)) << 40 ^
                      part.first << 20 ^
                      type ^
                      (cast(u64, part.told) * #wrap 0x9E3779B97F4A7C15)
            let same = .loose.find(key)
            if same != Swag.U64.Max
            {
                .graph.unite(region, cast(u32, same))
                return true
            }

            .loose.set(key, region)
        }
        else if parts.count > ManyParts
        {
            // The addresses of one type in a value, and the calls that receive the same places, share one region.
            if .shownTypes[known].region != NoValue
            {
                .graph.unite(region, .shownTypes[known].region)
                return true
            }

            var key = cast(u64, .graph.find(sources[0].region)) << 40 ^ sources[0].first << 20 ^ type
            for part in parts
            {
                key = mixed(mixed(key, cast(u64, .graph.find(part.region)) << 32 | part.first & 0xFFFFFFFF), part.told)
            }

            let same = .many.find(key)
            if same != Swag.U64.Max
            {
                .graph.unite(region, cast(u32, same))
                return true
            }

            .many.set(key, region)
            .shownTypes[known].region = region
        }

        for ref source in sources where (type == Native.Invalid or isByte(type)) and source.bytes != Native.Invalid
        {
            let shown = .graph.find(region)
            .graph.addType(shown, source.bytes)
            .graph.regions[shown].isTold = true
        }

        for part in parts where not .graph.isOver()
        {
            .graph.putInside(region, {kind: .Inside, region: part.region, first: part.first, size: part.size, told: part.told})
            if isByte(type)
            {
                .addNumbers(.graph.find(region), .graph.find(part.region))
            }
        }

        .graph.regions[.graph.find(region)].isLoose = true
        return true
    }

    // Returns the objects of a type that a place owns by one address, when nothing else that it owns has one: a view of this type that comes from
    // the place shows one of them, as the code that reads the address itself. Returns `NoValue` otherwise.
    private mtd itemIn(part: *const ShownPart, type: TypeId)->u32
    {
        let from = .partType(part)
        if from == Native.Invalid or
           type == Native.Invalid or
           isByte(type) or
           .types.ownsInside(type, type)
        {
            return NoValue
        }

        var result = NoValue
        let words  = .types.placeWords(from)
        for i in words >> 32 until (words >> 32) + (words & 0xFFFFFFFF)
        {
            let word = .types.wordOf(i)
            if word.use != .Owned
            {
                continue
            }

            if word.target == type and result == NoValue and word.offset != AnyOffset
            {
                let index = .graph.wordAt(part.region, shifted(part.first, word.offset), ref .types)
                if .graph.words[index].shift != 0
                {
                    return NoValue
                }

                result = .graph.words[index].target
            }
            else if word.target == Native.Invalid or
                    word.target == type or
                    .types.holds(word.target, type) or
                    .types.ownsInside(word.target, type)
            {
                return NoValue
            }
        }

        return result
    }

    // Gives one name to the objects of a place and to those that the calls gave from it. A variable that shows either the place or one of its
    // objects made them one region already.
    private mtd joinGiven()
    {
        for ref given in .givenItems
        {
            let holder = .graph.find(given.holder)
            let region = .graph.find(given.region)
            if region == holder or
               .graph.find(given.item) == holder or
               region == .graph.find(given.item)
            {
                continue
            }

            let known  = ref .graph.regions[region]
            let isOnly = known.flags == .Zero and
                         known.firstAlias == NoValue and
                         not known.isMixed and
                         not known.isLost and
                         known.firstLink != NoValue and
                         .graph.links[known.firstLink].next == NoValue and
                         .graph.find(.graph.links[known.firstLink].region) == holder
            if isOnly
            {
                // It is this object and no other one: the place of the object tells all of it.
                known.firstLink = NoValue
                known.isEmpty   = true
                known.isLoose   = false
            }

            .graph.unite(region, given.item)
        }
    }

    // Returns whether a type is a number, or a fixed array of them: a callee can give their bytes.
    private mtd const areNumbers(type: TypeId)->bool
    {
        let types = ref .program!.types
        var first = type
        while first != Native.Invalid and types.kindOf(first) == .Array
        {
            first = types.plainOf(types.get(first).element)
        }

        return first != Native.Invalid and TypeTable.isNumeric(types.storageKind(first))
    }

    // Tells that the bytes of a region are those of the numbers of one of its parts, so that one can say it when they leave the function.
    private mtd addNumbers(region, part: u32)
    {
        let item = .graph.regions[part]
        if not item.isVaried and .areNumbers(item.type)
        {
            .graph.addType(region, item.type)
        }

        var at = item.isVaried ? item.firstType : NoValue
        while at != NoValue
        {
            let known = .graph.regionTypes[at]
            if .areNumbers(known.type)
            {
                .graph.addType(region, known.type)
            }

            at = known.next
        }
    }

    // Returns whether an object of a type can have something of another type, by itself or in what it owns.
    private mtd hasPart(type, goal: TypeId)->bool
    {
        let kind = .program!.types.storageKind(type)
        return type == Native.Invalid or
               goal == Native.Invalid or
               .types.holds(type, goal) or
               not (TypeTable.isAddress(kind) or TypeTable.isPair(kind)) and
               .types.ownsInside(type, goal) or
               (goal == TextBytes or isByte(goal)) and
               .areNumbers(type)
    }

    // Returns the origin of the object that a clause names by a place, or `U64.Max` when this object has nothing of a type.
    private mtd namedObject(place: *const MemoryPlace, type: TypeId)->u64
    {
        if place.isHeld or place.type == Native.Invalid
        {
            return Swag.U64.Max
        }

        let kind = .program!.types.storageKind(place.type)
        if not (TypeTable.isAddress(kind) or TypeTable.isPair(kind))
        {
            return place.base != NoValue and .hasPart(place.type, type) ? cast(u64, place.base) : Swag.U64.Max
        }

        // The place has the address of the object.
        return .hasPart(.types.targetOf(place.type), type) ? wordSource(.graph.wordAt(place.region, place.first, ref .types)) : Swag.U64.Max
    }

    // Lists what the addresses of a value show, and those of what it owns. Returns false when it owns objects too deep.
    private mtd addHeld(source: MemoryPlace, type: TypeId, parts: *Array!{ShownPart}, depth: u32)->bool
    {
        if depth == MaxDepth
        {
            return false
        }

        var words: Array!{AddressWord}
        .listWords(source.type, 0, ref words)
        for word in words
        {
            let index = .graph.wordAt(source.region, shifted(source.first, word.offset), ref .types)
            let known = .graph.words[index]
            if known.use == .Owned
            {
                if word.target != Native.Invalid and
                   .types.hasView(word.target) and
                   not .addHeld({region: known.target, type: word.target, isHeld: true}, type, parts, depth + 1)
                {
                    return false
                }

                continue
            }

            if .hasPart(word.target, type)
            {
                parts.add({known.target, known.shift, WholeSize, false})
            }
        }

        return true
    }

    // Lists the regions that an address of a type can show in a place, or through it.
    private mtd addParts(source: MemoryPlace, type: TypeId, parts: *Array!{ShownPart})
    {
        if source.bytes != Native.Invalid
        {
            // The callee says what it gives as bytes, and nothing else of the place is this.
            var place = source
            place.bytes = Native.Invalid
            .addParts(place, type == TextBytes or isByte(type) ? source.bytes : type, parts)
            return
        }

        let types = ref .program!.types
        let start = parts.count
        let known = .graph.regions[.graph.find(source.region)].type
        if source.type != Native.Invalid and
           source.type != known and
           .types.isArrayOf(known, source.type)
        {
            // An address of an element shows the others too, and each one has its own addresses.
            var whole = source
            whole.type  = known
            whole.first = 0
            whole.size  = WholeSize
            .addParts(whole, type, parts)
            return
        }

        if not source.isHeld
        {
            let kind      = types.storageKind(source.type)
            let isAddress = source.type != Native.Invalid and (TypeTable.isAddress(kind) or TypeTable.isPair(kind))
            if isAddress and
               .graph.regions[.graph.find(source.region)].type != source.type
            {
                // The place is an address: what it shows, and not where it is.
                let word  = .graph.wordAt(source.region, source.first, ref .types)
                let shown = .objectAt(word, .types.targetOf(source.type))
                let next  = MemoryPlace{region: .graph.words[word].target, first: shown.first, type: shown.type}
                .addParts(next, type, parts)
                return
            }

            if .hasPart(source.type, type)
            {
                let isSame = source.type != Native.Invalid and
                             source.type == (type == TextBytes ? Native.U8 : type) and
                             source.size == WholeSize and
                             not .types.ownsInside(source.type, type)

                // A clause names the object itself: another one of its type that it owns or shows has its own name.
                let isNamed = .isAtField and
                              source.type != Native.Invalid and
                              source.type == type and
                              source.first == 0 and
                              source.size == types.sizeOf(type)
                parts.add({source.region, source.first, source.size, isSame or isNamed})
            }
        }

        if .isNarrow and
           (source.isHeld or source.isValue) and
           source.type != Native.Invalid and
           not .addHeld(source, type, parts, 0)
        {
            // Too deep to name each one.
            parts.resize(start)
        }

        if not .isNarrow or parts.count == start
        {
            .addPartsBehind(source, type, parts)
        }

        if parts.count > 1
        {
            for i in start until parts.count
            {
                parts[i].isExact = parts.count - start == 1 and parts[i].isExact
            }
        }
    }

    // Lists what the addresses of a place show. Two calls that receive the same place find the same.
    private mtd addPartsBehind(source: MemoryPlace, type: TypeId, parts: *Array!{ShownPart})
    {
        let region = .graph.find(source.region)
        let key    = mixed(mixed(mixed(cast(u64, region) << 32 | source.type, source.first), source.size), type)
        var known  = .shownLists.find(key)
        if known == Swag.U64.Max or not .isListOf(known, region, source, type)
        {
            .searchParts(source, .groupWith(type), type)
            known = .shownLists.find(key)
            if known == Swag.U64.Max or not .isListOf(known, region, source, type)
            {
                return
            }
        }

        let list = .lists[known]
        parts.add(.listed.toSlice()[list.first until list.first + list.count])
    }

    // Tells whether a list is what a search found behind a place, and still is.
    private mtd isListOf(number: u64, region: u32, source: MemoryPlace, type: TypeId)->bool
    {
        let list   = ref .lists[number]
        let isSame = list.source.region == region and
                     list.source.type == source.type and
                     list.source.first == source.first and
                     list.source.size == source.size and
                     list.type == type
        if not isSame or list.call == 0 or list.call == .shownCall
        {
            return isSame
        }

        for i in list.seen until list.seenEnd
        {
            .graph.steps += 1
            if .stateOf(ref .seen[i]) != .seen[i].state
            {
                return false
            }
        }

        .lists[number].call = .shownCall
        return true
    }

    // Tells what a search read in a region without the help of a type from what is there now.
    private mtd stateOf(item: *const SeenRegion)->u64
    {
        let region = .graph.find(item.region)
        if item.word == NoWord
        {
            let far = .far.find(.graph.regions[region].type)
            return mixed(mixed(region, .graph.regions[region].outline), (.isWritten(region) ? 1_u64 : 0) | (far != Swag.U64.Max and .graph.find(cast(u32, far)) == region ? 2_u64 : 0))
        }

        if item.word != NoValue
        {
            return .stateOfWord(mixed(region, .codeAt(region, item.offset)), item.word)
        }

        var result = mixed(region, .graph.regions[region].type)
        var at     = .graph.regions[region].firstWord
        while at != NoValue
        {
            result = .stateOfWord(result, at)
            at     = .graph.words[at].next
        }

        return result
    }

    private mtd const stateOfWord(start: u64, word: u32)->u64
    {
        let target = .graph.find(.graph.words[word].target)
        let item   = ref .graph.regions[target]
        return mixed(mixed(mixed(start, cast(u64, word) << 8 | cast(u64, .graph.words[word].use)), target), cast(u64, item.type) << 1 | (item.firstCode != NoValue ? 1_u64 : 0))
    }

    // Lists what the addresses of a place show for one type, and for those of its group that no search found yet.
    private mtd searchParts(source: MemoryPlace, group: u32, type: TypeId)
    {
        var place = source
        place.region = .graph.find(source.region)
        let start = mixed(mixed(cast(u64, place.region) << 32 | source.type, source.first), source.size)
        let item  = .goals.groups[group]
        var asked = 0_u64
        for i in item.count
        {
            let goal  = .goals.types[item.first + i]
            let known = goal == type ? Swag.U64.Max : .shownLists.find(mixed(start, goal))
            asked |= known == Swag.U64.Max or not .isListOf(known, place.region, source, goal) ? 1_u64 << i : 0_u64
        }

        .found.clear()
        .unlisted = source.type == Native.Invalid ? Swag.U64.Max : 0_u64
        .findParts(ShownStep{source.region, source.first, source.size, source.type, 0, asked}, group)

        // Only the state of what is there at the end counts: the search itself adds words.
        let firstSeen = cast(u32, .seen.count)
        if .unlisted != 0
        {
            for step in .steps
            {
                .seenNow.add({step.region, NoWord, 0, 0})
            }

            for ref item in .seenNow
            {
                item.state = .stateOf(item)
            }

            .seen.add(.seenNow.toSlice())
        }

        // The parts of each type follow each other.
        var starts: [64] u32
        for part in .found
        {
            var bits = part.shown
            while bits != 0
            {
                starts[Swag.trailingZeros(bits)] += 1
                bits &= bits - 1
            }
        }

        var next = cast(u32, .listed.count)
        for i in item.count where (asked & 1_u64 << i) != 0
        {
            let count = starts[i]
            .shownLists.set(mixed(start, .goals.types[item.first + i]), .lists.count)
            .lists.add({place, .goals.types[item.first + i], next, count, (.unlisted & 1_u64 << i) != 0 ? .shownCall : 0_u32, firstSeen, cast(u32, .seen.count)})
            starts[i] = next
            next      += count
        }

        .listed.resize(next)
        for part in .found
        {
            var bits = part.shown
            while bits != 0
            {
                let bit = Swag.trailingZeros(bits)
                .listed[starts[bit]] = {part.region, part.first, part.size, (part.exact & 1_u64 << bit) != 0}
                starts[bit] += 1
                bits        &= bits - 1
            }
        }
    }

    // Lists all that the addresses of a value show, and not the value.
    mtd addShownParts(region: u32, first, size: u64, from: TypeId, parts: *Array!{ShownPart}, depth: u32)
    {
        .startGoals(Native.Invalid)
        .found.clear()
        .findParts(ShownStep{region, first, size, from, depth, 1}, .groupWith(Native.Invalid))
        for part in .found
        {
            parts.add({part.region, part.first, part.size, part.exact != 0})
        }
    }

    // Finds what the addresses of a value show, for the types of a group.
    private mtd findParts(start: ShownStep, group: u32)
    {
        .steps.clear()
        .seenNow.clear()
        .stepped.start(.graph.regions.count)
        .steppedParts.clear()
        .shared.start(.graph.regions.count)
        .steps.add(start)
        var at = 0_u64
        while at < .steps.count and not .graph.isOver()
        {
            let step = .steps[at]
            .readShownStep(ref step, group)
            at += 1
        }
    }

    // Makes one region of the objects of a type that are behind several addresses and that nothing names: the number of paths to
    // them does not follow the size of the function.
    private mtd joinFar(region: u32, type: TypeId)
    {
        let start = .graph.find(region)
        if .graph.hasWords(start) or .graph.regions[start].flags != .Zero
        {
            return
        }

        let known = .far.find(type)
        if known == Swag.U64.Max
        {
            .far.set(type, start)
        }
        else
        {
            .graph.merge(cast(u32, known), start)
        }
    }

    // Returns the outline of a region, or `NoValue` when something names it. `read` tells for which types the search read it already.
    private mtd outlineOf(step: *const ShownStep, read: *u64)->u32
    {
        let start = .graph.find(step.region)
        let far   = .far.find(step.from)
        if step.first != 0 or step.size != WholeSize or far != Swag.U64.Max and .graph.find(cast(u32, far)) == start
        {
            return NoValue
        }

        let isNew   = .graph.regions[start].outline == NoValue
        let outline = .graph.outlineOf(start, step.from)
        if outline == start
        {
            return NoValue
        }

        deref read = step.goals & ~.stepped.add(outline, step.goals)
        if isNew and
           .graph.hasWords(outline) and
           not .shared.contains(outline)
        {
            discard .shared.add(outline)
            .graph.shareOutline(outline)
        }

        return outline
    }

    private mtd readShownStep(step: *const ShownStep, group: u32)
    {
        let from = step.from
        if from != Native.Invalid and not .types.hasView(from)
        {
            return
        }

        if from == Native.Invalid
        {
            .readAnyStep(step, group)
            return
        }

        let ways    = .waysTo(from, group)
        var read: u64
        let outline = step.depth >= MaxPaths and .types.isShareable(from) ? .outlineOf(step, ref read) : NoValue
        .graph.steps += ways & 0xFFFFFFFF
        var closure = AnyOffset     // Where the last closure with a known code starts
        for i in ways >> 32 until (ways >> 32) + (ways & 0xFFFFFFFF)
        {
            var way = .goals.ways[i]
            way.shown  &= step.goals
            way.passed &= step.goals
            if (way.shown | way.passed) == 0
            {
                continue
            }

            let isOwn  = outline == NoValue or way.word.target == Native.Invalid
            let offset = shifted(step.first, way.word.offset)
            if way.word.type == Native.Invalid and way.word.use == .View and not .graph.codes.isEmpty()
            {
                // What a closure captured is known better than by the type.
                if closure != AnyOffset and way.word.offset < closure + ClosureCaptureSize + 8
                {
                    continue
                }

                closure = AnyOffset
                if .codeAt(step.region, offset) != NoValue
                {
                    closure   = way.word.offset
                    .unlisted |= step.goals
                    .seenNow.add({step.region, NoValue, 0, 0})
                    .addCaptured(step.region, offset, group, step.goals, step.depth)
                    continue
                }
            }

            if not isOwn
            {
                way.shown  &= ~read
                way.passed &= ~read
            }

            if (way.shown | way.passed) != 0
            {
                let index = isOwn ? .graph.ownWordAt(step.region, offset, ref .types) : .graph.wordAt(outline, offset, ref .types)
                .readWay(step, ref way, index)
            }
        }
    }

    // Does the same for a region whose type is not known, or that is far: only the addresses that the code read are.
    private mtd readAnyStep(step: *const ShownStep, group: u32)
    {
        var words: Array!{AddressWord}
        var at = .graph.regions[.graph.find(step.region)].firstWord
        while at != NoValue
        {
            let word   = .graph.words[at]
            let isCode = .graph.regions[.graph.find(word.target)].firstCode != NoValue
            if word.use != .None and not isCode and meets(word.offset, 8, step.first, step.size)
            {
                words.add({word.offset, 8, Native.Invalid, .graph.regions[.graph.find(word.target)].type, word.use})
            }

            at = word.next
        }

        .unlisted |= step.goals
        .seenNow.add({step.region, NoValue, 0, 0})
        .graph.steps += words.count
        for word in words
        {
            var way = GoalWay{word, .marksOf(word.target, group)}
            way.shown  &= word.use == .Owned ? 0_u64 : step.goals
            way.passed &= step.goals
            if (way.shown | way.passed) != 0
            {
                .readWay(step, ref way, .graph.wordAt(step.region, word.offset, ref .types))
            }
        }
    }

    // Returns whether the code gave its content to a region that only the function has. The events look by type at the others.
    private mtd const isWritten(region: u32)->bool
    {
        let start = .graph.find(region)
        let item  = ref .graph.regions[start]
        if item.flags != .Zero
        {
            return item.flags == .Local
        }

        let far = .far.find(item.type)
        return item.outline == NoValue and
               .graph.hasWords(start) and
               (far == Swag.U64.Max or .graph.find(cast(u32, far)) != start)
    }

    // Follows an address, for the types of `way` that the step looks for.
    private mtd readWay(step: *const ShownStep, way: *const GoalWay, index: u32)
    {
        let target = way.word.target
        let next   = .graph.words[index].target
        if step.depth >= MaxPaths and target != Native.Invalid
        {
            .joinFar(next, target)
        }

        if way.shown != 0
        {
            .found.add({next, 0, WholeSize, way.shown, .graph.words[index].shift == 0 ? way.exact : 0_u64})
        }

        // Views behind views count too. The type of what an `any` shows is the one of the region.
        let start = .graph.find(next)
        let inner = target != Native.Invalid ? target : .graph.regions[start].type
        if target == Native.Invalid
        {
            .unlisted |= way.shown | way.passed
            .seenNow.add({step.region, index, shifted(step.first, way.word.offset), 0})
        }

        if way.passed != 0 and step.depth >= MaxDepth
        {
            .seenNow.add({next, NoWord, 0, 0})
        }

        if way.passed != 0 and
           (step.depth < MaxDepth or .isWritten(next)) and
           .types.hasView(inner)
        {
            let object = .objectAt(index, inner)
            let fresh  = .startObject(start, ref object, way.passed)
            if fresh != 0
            {
                .steps.add(ShownStep{next, object.first, WholeSize, object.type, step.depth + 1, fresh})
            }
        }
    }

    // Returns where the object that an address shows starts in its region, and the type to read it by. An address of `type` can have the address
    // of a part of a larger object, and this part has other views than the start of the object.
    private mtd const objectAt(index: u32, type: TypeId)->ObjectStart
    {
        let shift = .graph.words[index].shift
        let known = .graph.regions[.graph.find(.graph.words[index].target)].type
        if shift != AnyOffset or type == Native.Invalid
        {
            return {shift != AnyOffset ? shift : 0, type}
        }

        // It can be any part, so the whole object is read.
        return {0, known}
    }

    // Remembers an object that a search reads. Returns the types that it was not read for.
    private mtd startObject(region: u32, object: *const ObjectStart, goals: u64)->u64
    {
        if object.first == 0 and object.type == .graph.regions[region].type
        {
            return .stepped.add(region, goals)
        }

        // Two ways to the same part look for the same types, but for those that a list already gave.
        let key = mixed(mixed(mixed(region, object.first), object.type), goals)
        if .steppedParts.contains(key)
        {
            return 0
        }

        .steppedParts.set(key, goals)
        return goals
    }
}
