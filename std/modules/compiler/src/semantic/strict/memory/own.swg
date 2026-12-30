#global internal
#global namespace Semantic

using Core

// The views that an object has of itself, as the address of a cursor in the storage of the same object.
//
// A function that ends a part of an object of its caller leaves no view that ended in the fields of this object, at each way out and
// before a call that can reach the object. Its callers rely on it. A function without a signature of its own is not held to it: its
// callers learn which objects it leaves so.

// Holds an address in a field of a parameter that an event of the function can end.
struct OwnView
{
    word:   u32     // Its number in the words of the regions
    event:  u32
    param:  u32
    type:   TypeId     // Of the object
    isTold: bool
}

// Returns whether an address can show a part of the object that has it. The compiler alone writes the one of a parent, which is outside.
private func canShowItself(use: AddressUse)->bool => use == .View or use == .Unknown

impl MemoryChecker
{
    // Tells which object an event belongs to, when the function that does it renews the views that this object has of itself.
    private mtd setObject(event: *MemoryEvent, callee, param: u32, place: *const MemoryPlace)
    {
        let signature = .signatures!.of(callee)
        let kind      = .program!.types.kindOf(place.type)
        if place.isHeld or
           place.first == AnyOffset or
           place.size == WholeSize or
           kind != .Struct and
           kind != .Record or
           signature.isInferred and
           (not signature.isFound or signature.leaves & 1_u64 << Math.min(param, 63))
        {
            return
        }

        event.object      = place.region
        event.objectFirst = place.first
        event.objectSize  = place.size
    }

    // Returns whether an address that an event ends is one that the function called renews.
    private mtd isRenewed(event: *const MemoryEvent, holder: u32)->bool
    {
        if event.object == NoValue or holder < .flow.firstWord
        {
            return false
        }

        let region = .graph.find(event.object)
        let word   = holder - cast(u32, .flow.firstWord)
        let offset = .graph.words[word].offset
        return offset != AnyOffset and
               offset >= event.objectFirst and
               offset - event.objectFirst < event.objectSize and
               .graph.isOne(region) and
               not .flow.indexed.contains(region) and
               not .isShared(region, event.objectFirst, event.objectSize) and
               .ownerOf(word) == region
    }

    // Gives a region to what a field of a parameter can show of this parameter, when the function only writes the field.
    private mtd nameOwnViews()
    {
        if .events.isEmpty()
        {
            return
        }

        .nameGivenGlobals()
        let types = ref .program!.types
        for i in .paramPlace.count
        {
            let place = .paramPlace[i]
            let kind  = types.kindOf(place.type)
            if place.isHeld or not TypeTable.hasFields(kind)
            {
                continue
            }

            var words: Array!{AddressWord}
            .listWords(place.type, 0, ref words)
            var isOwner: bool
            for ref word in words
            {
                isOwner = isOwner or word.use == .Owned or word.use == .Unknown
            }

            for ref word in words where isOwner and
                                        canShowItself(word.use) and
                                        word.offset != AnyOffset and
                                        .isWritten(ref place, word.offset)
            {
                if word.target == Native.Invalid or
                   word.target == Native.Void or
                   .types.ownsInside(place.type, word.target)
                {
                    discard .graph.wordAt(place.region, word.offset, ref .types)
                }
            }
        }
    }

    // Gives a region to what the views of a variable of the module show, when a call receives this variable: nobody else can say that they show
    // nothing of what ended. Only trusted code reads behind a `*void`, and answers for it. An executor has the state of
    // its thread, which shows nothing of the module.
    private mtd nameGivenGlobals()
    {
        if .globalList.isEmpty()
        {
            return
        }

        .reachedSeen.start(.graph.regions.count)
        for arg in .code!.arguments where .isAddress(arg)
        {
            discard .reachedSeen.add(.graph.find(.regionOf[arg]))
        }

        for i in .globalList.count
        {
            let known  = .globalList[i]
            let region = .graph.find(known.region)
            let type   = .program!.types.plainOf(.program.symbols[known.symbol].type)
            if not .reachedSeen.contains(region) or isExecutor(.program, type)
            {
                continue
            }

            var words: Array!{AddressWord}
            .listWords(type, 0, ref words)
            for ref word in words where canShowItself(word.use) and word.offset != AnyOffset and word.target != Native.Void
            {
                discard .graph.wordAt(region, word.offset, ref .types)
            }
        }
    }

    // Returns whether the function gives a value to a field of a parameter, alone or with the ones around it.
    private mtd isWritten(place: *const MemoryPlace, offset: u64)->bool
    {
        let region = .graph.find(place.region)
        for ref inst in .code!.code where inst.op == .Store or inst.op == .MemZero or inst.op == .MemCopy
        {
            if .isAddress(inst.a) and .graph.find(.regionOf[inst.a]) == region
            {
                let size    = inst.op == .Store ? cast(u64, widthOf(inst.type)) : inst.imm
                let written = .placeAt(inst.a, inst.op == .Store ? inst.imm : 0_u64, size)
                if meets(offset, 8, written.first, written.size)
                {
                    return true
                }
            }
        }

        return false
    }

    // Finds the addresses that the function must renew.
    private mtd findOwnViews()
    {
        .ownViews.clear()
        .leaves = 0
        for i in .events.count
        {
            let event = ref .events[i]
            if event.isGiven or event.isHidden or event.kind == .Class or .isTrusted[event.at]
            {
                continue
            }

            .climb(event.place.region, event.place.first, event.place.size, [], event.place.base)
            for ref root in .climbed where root.flags & .Param and
                                           not (root.flags & .Given) and
                                           root.shown == NoValue and
                                           root.index < .info!.paramCount
            {
                .addOwnViews(cast(u32, i), root)
            }
        }
    }

    private mtd addOwnViews(index: u32, root: *const MemoryRoot)
    {
        let param = root.index
        let place = .paramPlace[param]
        let kind  = .program!.types.kindOf(place.type)
        if place.isHeld or not TypeTable.hasFields(kind)
        {
            return
        }

        let event  = ref .events[index]
        let region = .graph.find(place.region)
        if root.hops == 0 and .deletesViewHolder(event, ref place, region)
        {
            return
        }

        .judgeUnnamed(event, root, ref place)
        if .graph.regions[region].outline != NoValue
        {
            return
        }

        for word in .graph.wordsOf(region)
        {
            let item = ref .graph.words[word]
            let at   = word
            .graph.steps += 1
            if canShowItself(item.use) and
               item.offset != AnyOffset and
               item.offset != HeadOffset and
               Slice.contains(.endedBy(event), .graph.find(item.target)) and
               not .isRenewed(event, cast(u32, .flow.firstWord) + at) and
               .canStayTogether(place.type, item.offset, root.first, root.size)
            {
                .ownViews.add({at, index, param, place.type, false})
            }
        }
    }

    // An exact parameter whose whole lifetime ends needs no renewal of its own views.
    private mtd deletesViewHolder(event: *const MemoryEvent, place: *const MemoryPlace, region: u32)->bool
    {
        if not (event.isDeleted or event.drops == place.type) or
           event.isEntry or event.effect != NoValue or event.param == NoValue or
           event.place.base != place.base or .writes[place.base] != 0 or
           .graph.find(event.place.region) != region or
           not .graph.isOne(region) or .graph.regions[region].isLost or .graph.regions[region].isCarved
        {
            return false
        }

        for i in .flow.eventStart[event.at] until .flow.eventStart[event.at + 1]
        {
            let deletion = ref .events[.flow.eventOrder[i]]
            let ended    = ref deletion.place
            if deletion.isDeleted and deletion.released == Native.Invalid and
               not deletion.isEntry and deletion.effect == NoValue and
               deletion.callee == event.callee and deletion.param == event.param and
               ended.base == place.base and ended.first == 0 and ended.type == place.type and
               ended.size == .types.sizeOf(place.type) and .graph.find(ended.region) == region
            {
                return true
            }
        }

        return false
    }

    // Does the same for the addresses that the function never names, and so never renews: their types tell what they can show.
    private mtd judgeUnnamed(event: *const MemoryEvent, root: *const MemoryRoot, place: *const MemoryPlace)
    {
        let isDone = event.object != NoValue and .graph.find(event.object) == .graph.find(place.region)
        let placed = .types.placeWords(place.type)
        for i in placed >> 32 until (placed >> 32) + (placed & 0xFFFFFFFF)
        {
            let word = .types.wordOf(i)
            // A sealed interface shows nothing that its holder owns: the views of what implements it are checked where it is made.
            if not canShowItself(word.use) or word.offset == AnyOffset or .types.isSealed(word.type)
            {
                continue
            }

            let isNamed  = .isNamed(.graph.find(place.region), word.offset)
            let isCalled = isNamed or isDone and word.offset >= event.objectFirst and word.offset - event.objectFirst < event.objectSize
            let isApart  = not isCalled and .factOf(place.type, word.offset) == .Elsewhere
            if isCalled or
               isApart or
               not .canStayTogether(place.type, word.offset, root.first, root.size) or
               not .endsType(event, word.target)
            {
                continue
            }

            if .isInferred()
            {
                .leaves |= 1_u64 << Math.min(root.index, 63)
                return
            }

            .reportOwnView(event, place.type, word.offset, word.size)
        }
    }

    // Returns whether a region has an address of its own at an offset.
    private mtd const isNamed(region: u32, offset: u64)->bool
    {
        for word in .graph.wordsFrom(.graph.regions[region].outline == NoValue ? .graph.regions[region].firstWord : NoValue)
        {
            if .graph.words[word].offset == offset
            {
                return true
            }
        }

        return false
    }

    // Returns whether an event ends an object that an address can show, by its type.
    private mtd endsType(event: *const MemoryEvent, target: TypeId)->bool
    {
        // The function perhaps never named what a call ends: the type of the place tells what it owns.
        if event.kind == .Ends and event.place.size != WholeSize and .types.ownsInside(event.place.type, target)
        {
            return true
        }

        for region in .endedBy(event)
        {
            let type = .graph.regions[region].type
            if .types.isOpaque(target) or
               type == .program!.types.plainOf(target) or
               .types.endsWith(type, target)
            {
                return true
            }
        }

        return false
    }

    private mtd reportOwnView(event: *const MemoryEvent, type: TypeId, offset, size: u64)
    {
        .canAssume = .canAssume or .hasLost
        .report(.StrictErrEndedView, event.at, {"field", .fieldText(type, offset, size)}, {"what", String.from(.eventName(event))})
    }

    // Returns whether an object can have an address at an offset and a part at a place at the same time. Two cases of a union cannot.
    private mtd canStayTogether(type: TypeId, offset, first, size: u64)->bool
    {
        let types  = ref .program!.types
        let item   = types.plainOf(type)
        let record = types.get(item)
        if first == AnyOffset or
           size == WholeSize or
           not TypeTable.hasFields(record.kind) or
           not .types.hasUnion(item)
        {
            return true
        }

        let isUnion = record.flags & .Union and types.structOf(item).tag != Native.Invalid
        let layout  = types.structOf(item)
        for ref field in types.fieldsOf(layout)
        {
            let start = field.offset
            let end   = start + types.sizeOf(field.type)
            let isIn  = start <= offset and offset < end and start <= first and first + size <= end
            if not isIn
            {
                continue
            }

            if not isUnion
            {
                return .canStayTogether(field.type, offset - start, first - start, size)
            }

            let use = .types.wordAt(field.type, offset - start).use
            if canShowItself(use) and .canStayTogether(field.type, offset - start, first - start, size)
            {
                return true
            }
        }

        return not isUnion or first <= 0 and size >= types.sizeOf(item)
    }

    // Looks at the views of an object that the function leaves, or that a call can read.
    private mtd readOwnViews(at: u32, inst: *const IrInst)
    {
        for i in .ownViews.count
        {
            let view = .ownViews[i]
            if view.isTold or not .flow.isSet(.flow.firstWord + view.word) or inst.op != .Return and not .canReach(at, inst, ref view)
            {
                continue
            }

            .ownViews.opIndexPtr(i).isTold = true
            if .isInferred()
            {
                .leaves |= 1_u64 << Math.min(view.param, 63)
                continue
            }

            // One message for each field.
            for ref other in .ownViews where other.word == view.word
            {
                other.isTold = true
            }

            let item  = .graph.words[view.word]
            let event = ref .events[view.event]
            .reportOwnView(event, view.type, item.offset, item.size)
        }
    }

    // Returns whether a closure, or an interface, is one of the caller, or a copy of one.
    private mtd bringsOthers(region: u32)->bool
    {
        if .outside[region] != OnlyLocal or .graph.regions[region].flags & .Param
        {
            return true
        }

        for word in .graph.wordsOf(region)
        {
            let item  = ref .graph.words[word]
            let shown = .graph.find(item.target)
            if item.offset != HeadOffset and (.outside[shown] != OnlyLocal or .graph.regions[shown].flags & .Param)
            {
                return true
            }
        }

        return false
    }

    // Returns whether a value brings code that a call can run, with what this code captured.
    private mtd const runsCode(type: TypeId)->bool
    {
        let types = ref .program!.types
        let kind  = types.kindOf(types.plainOf(type))
        return kind == .Closure or kind == .Interface or kind == .Any
    }

    // Returns whether a call can read an object of the caller that it does not receive.
    private mtd canReach(at: u32, inst: *const IrInst, view: *const OwnView)->bool
    {
        return .canReadObject(at, inst, view.type, .graph.find(.paramPlace[view.param].region))
    }

    // Returns whether a call can read an object of a type, in a region, without receiving its address as such.
    private mtd canReadObject(at: u32, inst: *const IrInst, type: TypeId, object: u32)->bool
    {
        let callee = .callees[at]
        if .isEnd[at] or inst.op == .CallHost
        {
            return false
        }

        if callee == NoValue
        {
            return inst.op == .CallIndirect and .called.tryFind(at) == null
        }

        if .signatures!.of(callee).isRuntime
        {
            return false
        }

        for other in .signatures.structs.globals where .types.reaches(other, type)
        {
            return true
        }

        // A callback, or an object behind an interface, can have the object without any type that says it.
        let info = ref .program!.functions[callee]
        let args = .code!.argumentsOf(inst)
        var next = returnsInMemory(.program, info.returnType) ? 1_u64 : 0
        for ref param in .program.paramsOf(info)
        {
            if .runsCode(param.type) and
               next < args.count and
               .isAddress(args[next]) and
               .bringsOthers(.graph.find(.regionOf[args[next]]))
            {
                return true
            }

            next += .program.types.argumentCount(param.type)
        }

        for value in args where .isAddress(value) and not .isError(value)
        {
            let region = .graph.find(.regionOf[value])
            if region != object and .isOther(region, type)
            {
                return true
            }
        }

        return false
    }
}
