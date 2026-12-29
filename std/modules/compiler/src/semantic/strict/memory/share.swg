#global internal
#global namespace Semantic

using Core

// The objects whose two fields lead to the same thing, when a method ends what one of them shows.
//
// `where ends .target.buffer` says nothing of the other fields of the object: its body can be judged without a caller, so nothing there
// renews a field that shows the same bytes. Who puts the two views in the object is the one that knows, and answers for it: the caller of
// the method when it has the object, and else the function that gives the object to somebody: to its caller, or to a call that takes it, keeps
// it or returns it, since the object that comes out of the call says nothing of the fields that went in it.

private const MaxShareDepth = 4_u32

impl MemoryChecker
{
    // Adds the ends that a method can do later in the objects that this function gives views to.
    private mtd addLaterEnds()
    {
        .laterObjects.clear()
        let program    = unwrap .program
        let signatures = unwrap .signatures
        let enders     = signatures.viewEnders()
        if enders.count == 0
        {
            return
        }

        var isAsked: bool
        var known:   Array!{u32}
        for i in .stores.count where not .graph.isOver()
        {
            let store  = .stores[i]
            let region = .graph.find(store.target.region)
            let type   = .graph.regions[region].type
            if not .isWritten(ref store) or
               type == Native.Invalid or
               Slice.contains(known.toSlice(), region)
            {
                continue
            }

            known.add(region)
            for ender in enders where program.types.plainOf(program.functions[ender].receiver) == program.types.plainOf(type)
            {
                if .graph.regions[region].flags == .Local
                {
                    if not isAsked
                    {
                        .findGiven()
                    }

                    isAsked = true
                    if not .laterGiven.contains(region)
                    {
                        break
                    }
                }

                let info = ref program.functions[ender]
                for ref clause in signatures.of(ender).clauses where clause.kind == .Ends
                {
                    for ref written in rangeOf(ref program.clausePlaces, clause.firstPlace, clause.placeCount)
                    {
                        let place = placeOf(program, info, written)
                        if place.root == .Param and place.index == 0 and .isShown(ref place, type)
                        {
                            let count = .events.count
                            .addEnd(store.at, ender, ref place, [{region: region, size: program.types.sizeOf(type), type: type}], false)
                            for _ in .events.count - count
                            {
                                .laterObjects.add(region)
                            }
                        }
                    }
                }
            }
        }
    }

    // Finds the variables that a call takes, or copies in what it keeps or returns.
    private mtd findGiven()
    {
        .laterGiven.start(.graph.regions.count)
        let program = unwrap .program
        for ref inst, at in .code!.code where inst.op == .Call or inst.op == .CallHost or inst.op == .CallIndirect
        {
            let callee = .callees[at]
            if callee == NoValue or .isEnd[at]
            {
                continue
            }

            .graph.steps += 1
            let info  = ref program.functions[callee]
            let first = returnsInMemory(program, info.returnType) ? 1_u64 : 0
            let args  = rangeOf(ref .code.arguments, inst.b, inst.imm)
            for i in info.paramCount where first + i < args.count and .isAddress(args[first + i])
            {
                if .isCopied(callee, cast(u32, i))
                {
                    discard .laterGiven.add(.graph.find(.regionOf[args[first + i]]))
                }
            }
        }
    }

    // Returns whether a call has its own copy of what a parameter receives, which stays after the call.
    private mtd isCopied(callee, param: u32)->bool
    {
        let program = unwrap .program
        let info    = ref program.functions[callee]
        let item    = ref program.params[info.firstParam + param]
        if item.isMove or item.isForward
        {
            return true
        }

        let kind = program.types.kindOf(item.type)
        if kind != .Struct and kind != .Record
        {
            return false
        }

        let signature = .signatures!.of(callee)
        for ref clause in signature.clauses where clause.kind == .Keeps or clause.kind == .Result
        {
            for ref written in rangeOf(ref program.clausePlaces, clause.firstPlace, clause.placeCount) where written.root == .Param and written.index == param
            {
                return true
            }
        }

        for ref fact in signature.found
        {
            if fact.kind == .Result and fact.place.root == .Param and fact.place.index == param or fact.kind == .Keeps and fact.source.root == .Param and fact.source.index == param
            {
                return true
            }
        }

        return signature.isInferred and not signature.isFound
    }

    // Refuses the views that such an end leaves in the object, and forgets these ends: nothing does them here.
    private mtd judgeLaterEnds(first: u64)
    {
        for i in first until .events.count
        {
            let event = .events[i]
            if event.isGiven or
               event.wayFirst == AnyOffset or
               event.regionCount == 0 or
               .isTrusted[event.at]
            {
                continue
            }

            .startEnded(ref event)
            let info   = ref .program!.functions[event.callee]
            let type   = .program.types.plainOf(info.receiver)
            let object = .laterObjects[i - first]
            let store  = .sharedField(ref event, object, 0, .types.sizeOf(type), 0)
            if store != NoValue
            {
                .canAssume = .canAssume or .hasLost
                .report(.StrictErrSharedArgument, .stores[store].at, {"field", String.from(.eventName(ref event))})
            }
        }

        .events.resize(first)
    }

    private mtd startEnded(event: *const MemoryEvent)
    {
        .endedSeen.start(.graph.regions.count)
        for region in .endedBy(event)
        {
            discard .endedSeen.add(region)
        }
    }

    // Returns whether the function itself says which field receives a view: a call that says no more than its parameters tells nothing.
    private mtd const isWritten(store: *const MemoryStore)->bool => store.callee == NoValue or store.target.size != WholeSize

    // Returns what this function stored in a field of an object that leads to what an event ends, when another field already tells the event
    // where this is. Returns `NoValue` when there is none.
    private mtd sharedField(event: *const MemoryEvent, object: u32, start, size: u64, depth: u32)->u32
    {
        let region = .graph.find(object)
        let after  = event.wayFirst + event.waySize
        for ref store, i in .stores where .graph.find(store.target.region) == region and .isWritten(store)
        {
            .graph.steps += 1
            let first    = store.target.first
            let isBefore = event.wayFirst != 0 and meets(first, store.target.size, start, event.wayFirst)
            let isAfter  = after < size and meets(first, store.target.size, start + after, size - after)
            if not isBefore and not isAfter
            {
                continue
            }

            // A copy of an object has what the first one received.
            let inst   = ref .code!.code[store.at]
            let isCopy = inst.op == .MemCopy and inst.imm > 16 and .isAddress(inst.b) and first != AnyOffset
            if isCopy
            {
                let from = .placeAt(inst.b, 0, inst.imm)
                if depth < MaxShareDepth and
                   from.first != AnyOffset and
                   first <= start and
                   .graph.find(from.region) != region and
                   .sharedField(event, from.region, from.first + (start - first), size, depth + 1) != NoValue
                {
                    return cast(u32, i)
                }

                continue
            }

            if .leadsToEnded(event, .graph.find(store.source), store.first, store.size)
            {
                return cast(u32, i)
            }
        }

        return NoValue
    }
}
