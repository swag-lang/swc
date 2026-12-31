#global internal
#global namespace Semantic

using Core

// Closures. A closure is a value: the address of its code, then what it captured. It shows this, whatever holds it, and a call that
// can reach it can run it.

// Tells where a captured variable is among what its closure captured.
struct CaptureRange
{
    first: u64
    size:  u64
}

impl MemoryChecker
{
    // Returns the captured variable at an offset.
    private mtd const captureRange(function: u32, offset: u64)->CaptureRange
    {
        let program = unwrap .program
        let info    = ref program.functions[function]
        for ref capture in program.capturesOf(info)
        {
            let width = capture.isAddress ? 8_u64 : program.types.sizeOf(capture.type)
            if offset >= capture.offset and offset < capture.offset + width
            {
                return {capture.offset, width}
            }
        }

        return {offset, 8}
    }

    // Puts the code of a function in a place, which is then the start of a closure.
    private mtd setCode(region: u32, first: u64, function: u32)
    {
        let word = .graph.wordAt(region, first, ref .types)
        .graph.unite(.graph.words[word].target, .graph.addCode(function))
        discard .codeSearch.madeAt.add(function, .current)
    }

    // Returns the region of the code of a closure, or `NoValue`.
    private mtd codeOf(closure: *const MemoryClosure)->u32
    {
        let word = .codeAt(closure.region, closure.first)
        return word != NoValue ? .graph.find(.graph.words[word].target) : NoValue
    }

    // Returns the word of a region that has the code of a closure at an offset, or `NoValue`.
    private mtd codeAt(region: u32, first: u64)->u32
    {
        let start = .graph.find(region)
        var place = first
        let size  = .types.sizeOf(.graph.regions[start].type)
        if first != AnyOffset and size != 0
        {
            place = first % size
        }

        let word = .graph.wordOf(start, place)
        return word != NoValue and .graph.regions[.graph.find(.graph.words[word].target)].firstCode != NoValue ? word : NoValue
    }

    // Returns whether a parameter is a closure, which belongs to the function with what it captured.
    mtd const isClosureParam(index: u32)->bool
    {
        let info  = unwrap .info
        let types = ref .program!.types
        return index < info.paramCount and types.kindOf(types.plainOf(.program.params[info.firstParam + index].type)) == .Closure
    }

    // Copies a closure with all that it captured. Returns false when there is none at this place.
    private mtd copyClosure(at: u32, target, source: MemoryPlace, callee: u32)->bool
    {
        if .codeAt(source.region, source.first) == NoValue or source.size < ClosureSize
        {
            return false
        }

        let holder = .graph.find(target.region)
        let origin = .graph.find(source.region)
        if callee == NoValue and
           target.size == ClosureSize and
           source.size == ClosureSize and
           holder != origin and
           .isWholeLocalClosure(holder, target.first) and
           .isWholeLocalClosure(origin, source.first) and
           .isWriteOnlyClosure(holder)
        {
            // The flow still checks the copy's source. Nothing can read a captured address from this destination.
            return true
        }

        var offsets: Array!{u64}
        for word in .graph.wordsOf(.graph.find(source.region))
        {
            let item = ref .graph.words[word]
            if meets(item.offset, 8, source.first, ClosureSize)
            {
                offsets.add(item.offset)
            }
        }

        for offset in offsets
        {
            let isAny = offset == AnyOffset or source.first == AnyOffset
            let shift = isAny ? AnyOffset : offset - #wrap source.first
            let from  = .graph.find(.graph.words[.graph.wordAt(source.region, offset, ref .types)].target)
            if shift == 0 and target.first != AnyOffset and .graph.isKnownCode(from)
            {
                // Two closures in one place keep their own code: only the place has both.
                let holder = .graph.find(target.region)
                let origin = .graph.find(source.region)
                let isParamCopy = .graph.regions[origin].flags == .Local and .graph.isOne(origin) and
                                  .isParameterClosure(holder, target.first)
                for function in .functionsOf(from)
                {
                    .setCode(target.region, target.first, function)
                    if isParamCopy and .program!.functions[function].paramCount == 0
                    {
                        .codeSearch.paramWrites.add({at, function, {holder, target.first}, {origin, source.first}})
                    }
                }

                continue
            }

            .copyWord(at, target, source, shift, shift, .View, callee, isExact: not isAny)
        }

        return true
    }

    private mtd const isWholeLocalClosure(region: u32, first: u64)->bool
    {
        let item = ref .graph.regions[region]
        return first == 0 and item.flags == .Local and .graph.isOne(region) and
               .program!.types.kindOf(item.type) == .Closure
    }

    private mtd isWriteOnlyClosure(region: u32)->bool
    {
        let slot  = .graph.regions[region].root
        let known = .codeSearch.writeOnlySlots.find(slot)
        if known != Swag.U64.Max
        {
            return known != 0
        }

        let isWriteOnly = .readWriteOnlySlot(slot)
        .codeSearch.writeOnlySlots.set(slot, isWriteOnly ? 1_u64 : 0_u64)
        return isWriteOnly
    }

    // The slot has one address, and every use of it overwrites the entire closure.
    private mtd readWriteOnlySlot(slot: u32)->bool
    {
        let code = unwrap .code
        .graph.steps += code.code.count
        var address = NoValue
        for ref inst in code.code where inst.op == .SlotAddress and inst.a == slot
        {
            if address != NoValue or inst.imm != 0 or .writes[inst.dst] != 1
            {
                return false
            }

            address = inst.dst
        }

        if address == NoValue
        {
            return false
        }

        .graph.steps += code.code.count
        for ref inst in code.code
        {
            let traits = traitsOf(inst)
            if traits & .ReadsA and inst.a == address and (inst.op != .MemCopy or inst.imm != ClosureSize) or traits & .ReadsB and inst.b == address or traits & .ReadsImm and inst.imm == address or traits & .ReadsDst and inst.dst == address or traits & .ReadsList and Slice.contains(code.argumentsOf(inst), address)
            {
                return false
            }
        }

        return true
    }

    // Lists what a closure at a place captured, for a value that can show something of the types `goals` of a group.
    private mtd addCaptured(region: u32, first: u64, group: u32, goals: u64, depth: u32)
    {
        var targets: Array!{u32}
        for word in .graph.wordsOf(.graph.find(region))
        {
            let item = ref .graph.words[word]
            if item.offset != AnyOffset and
               first != AnyOffset and
               item.offset != first and
               meets(item.offset, 8, first, ClosureSize)
            {
                targets.add(.graph.find(item.target))
            }
        }

        for target in targets
        {
            let held  = .graph.regions[target].type
            let shown = .marksOf(held, group).shown & goals
            if shown != 0
            {
                .found.add({target, 0, WholeSize, shown, 0})
            }

            if held != Native.Invalid and .types.hasView(held)
            {
                .steps.add(ShownStep{target, 0, WholeSize, held, depth + 1, goals})
            }
        }
    }

    // Reads the call of a closure. Returns false when nothing is known of its code.
    private mtd callClosure(at: u32, inst: *const IrInst, args: [..] const IrValue)->bool
    {
        if args.count == 0 or not .isAddress(args[args.count - 1])
        {
            return false
        }

        let last  = args[args.count - 1]
        let start = .graph.find(.regionOf[last])
        let first = .shiftOf[last] == AnyOffset ? AnyOffset : .shiftOf[last] - #wrap 8
        var found: Array!{MemoryClosure}
        .findClosures(start, first, 8, ref found)
        if found.isEmpty()
        {
            if .isParameterClosure(start, first)
            {
                .codeSearch.runs.add({at, NoValue, start, first, 8, isParamCall: true})
            }

            .endCaptured(at, MemoryPlace{region: start, first: first, size: ClosureSize})
            return false
        }

        let given   = args[0 until args.count - 1]
        var isKnown = true
        for ref closure in found
        {
            let target = .codeOf(closure)
            if target == NoValue or not .graph.isKnownCode(target)
            {
                .endCaptured(at, MemoryPlace{region: closure.region, first: closure.first, size: ClosureSize})
                isKnown = false
            }

            if target == NoValue
            {
                continue
            }

            for function in .functionsOf(target)
            {
                let count = .events.count
                .called.add(at, function)
                .callFunction(at, inst, given, function, {region: closure.region, first: shifted(closure.first, 8)})
                .markClosure(count, closure)
            }
        }

        for ref closure in found
        {
            .runInside(at, closure)
        }

        return isKnown
    }

    // Returns whether the code at this offset belongs to the exact object that a pointer parameter shows.
    private mtd const isParameterClosure(region: u32, first: u64)->bool
    {
        let item = ref .graph.regions[region]
        let info = unwrap .info
        if item.flags != .Param or item.root >= info.paramCount or not .graph.isOne(region) or
           item.isLost or first == AnyOffset or first >= .types.sizeOf(item.type) or not .isInClosure(region, first)
        {
            return false
        }

        let program = unwrap .program
        return program.types.storageKind(program.params[info.firstParam + item.root].type) == .Pointer
    }

    // Tells which closure does the last events.
    private mtd markClosure(first: u64, closure: *const MemoryClosure)
    {
        for i in first until .events.count
        {
            .events[i].closure   = closure.region
            .events[i].closureAt = closure.first
        }
    }

    // A closure that runs can run those that it captured.
    private mtd runInside(at: u32, closure: *const MemoryClosure)
    {
        var targets: Array!{u32}
        for word in .graph.wordsOf(.graph.find(closure.region))
        {
            let item = ref .graph.words[word]
            if item.use != .None and .isCapture(item.offset, closure.first)
            {
                targets.add(.graph.find(item.target))
            }
        }

        for target in targets where .graph.regions[target].firstCode == NoValue
        {
            .runFrom(at, target, 0, WholeSize, NoValue)
        }
    }

    // Returns the word of the code of the closure that captured what is at an offset of a region, or `NoValue`.
    mtd closureOf(region: u32, offset: u64)->u32
    {
        for word in .graph.wordsFrom(.graph.codes.isEmpty() ? NoValue : .graph.regions[region].firstWord)
        {
            let item = ref .graph.words[word]
            if .isCapture(offset, item.offset) and .graph.regions[.graph.find(item.target)].firstCode != NoValue
            {
                return word
            }
        }

        return NoValue
    }

    // Returns whether a word is in what the closure at a place captured.
    private mtd const isCapture(offset, first: u64)->bool
    {
        return offset != AnyOffset and
               first != AnyOffset and
               offset > first and
               offset < first + ClosureSize
    }

    // Remembers that a place has a closure, with what this one captured.
    private mtd keepClosure(shown: u32, first: u64, closure: MemoryClosure)
    {
        if .keptOnce.add(mixed(mixed(mixed(shown, first), closure.region), closure.first), 1)
        {
            .kept.add({shown, first, closure, .current})
        }
    }

    private mtd functionsOf(region: u32)->Array!{u32}
    {
        var result: Array!{u32}
        var code = .graph.regions[region].firstCode
        while code != NoValue
        {
            let function = .graph.codes[code].function
            if function != NoValue and not result.contains(function)
            {
                result.add(function)
            }

            code = .graph.codes[code].next
        }

        return result
    }

    // Returns where the only variable that this closure captured, and whose view a value is, is among the captures, or `AnyOffset`. A variable
    // captured by reference only counts when `isByReference` accepts it: what a call ends in it is a place that its function still has.
    private mtd capturedValue(value: IrValue, isByReference: bool = false)->u64
    {
        if .captures == NoValue or not .isAddress(value) or .regionOf[value] == NoValue
        {
            return AnyOffset
        }

        let region = .graph.find(.regionOf[value])
        var result = AnyOffset
        for at in .graph.wordsOf(.graph.find(.captures))
        {
            let word = ref .graph.words[at]
            if word.use != .View or .graph.find(word.target) != region
            {
                continue
            }

            let capture = .captureRange(.index, word.offset).first
            if result != AnyOffset and result != capture or not isByReference and .captureAtStart(.index, capture).isAddress
            {
                return AnyOffset
            }

            result = capture
        }

        return result
    }

    // Returns the captured variable that starts at an offset among what a closure captured.
    private mtd const captureAtStart(function: u32, offset: u64)->ClosureCapture
    {
        let program = unwrap .program
        let info    = ref program.functions[function]
        for i in info.firstCapture until info.firstCapture + info.captureCount
        {
            if program.closureCaptures[i].offset == offset
            {
                return program.closureCaptures[i]
            }
        }

        unreachable
    }

    // A closure has no clause `apart from`: its function can store a view of a captured value into another one before the closure runs. When an
    // argument of a call is a captured value, and only a view that the closure does not read could lead from it to what the call ends through
    // another one, the closure says that the two are apart, and the function that makes it proves this. Returns whether it is said.
    //
    // The closure must not give a view of anything of others to an object that outlives it: its function does not see this.
    private mtd leaveToCreator(event: *const MemoryEvent, args: [..] const IrValue, shown: IrValue)->bool =>
        .leaveCaptureToCreator(event, args, .capturedValue(shown))

    // The same for a view that the body reads after a call, when nothing but a variable that the closure captured by value shows it, such as
    // the object behind a captured interface.
    private mtd leaveViewToCreator(event: *const MemoryEvent, region: u32)->bool
    {
        if event.callee == NoValue or event.innerCount != 0 or .isEnd[event.at] or .isTrusted[event.at]
        {
            return false
        }

        let inst = ref (unwrap .code).code[event.at]
        if inst.op != .Call and inst.op != .CallHost
        {
            return false
        }

        return .leaveCaptureToCreator(event, .code.argumentsOf(inst), .captureShowing(region))
    }

    // Returns where the only variable captured by value that shows a region is among the captures, or `AnyOffset`. Nothing else leads to it.
    private mtd captureShowing(region: u32)->u64
    {
        let goal = .graph.find(region)
        let item = ref .graph.regions[goal]
        if .captures == NoValue or item.firstAlias != NoValue or item.isMixed or item.flags != .Zero
        {
            return AnyOffset
        }

        let captures = .graph.find(.captures)
        for at in .graph.linksFrom(item.firstLink)
        {
            let link = ref .graph.links[at]
            if link.kind != .Shown or .graph.find(link.region) != captures
            {
                return AnyOffset
            }
        }

        var result: u64 = AnyOffset
        for ref other, i in .graph.regions where .graph.ups[i] == i
        {
            for word in .graph.wordsFrom(other.firstWord)
            {
                let shows = ref .graph.words[word]
                if .graph.find(shows.target) != goal
                {
                    continue
                }

                if i != captures
                {
                    return AnyOffset
                }

                let capture = .captureRange(.index, shows.offset).first
                if capture == AnyOffset or
                   result != AnyOffset and result != capture or
                   .captureAtStart(.index, capture).isAddress
                {
                    return AnyOffset
                }

                result = capture
            }
        }

        return result
    }

    private mtd leaveCaptureToCreator(event: *const MemoryEvent, args: [..] const IrValue, other: u64)->bool
    {
        // A closure in a circle of calls tells nothing to the function that makes it.
        let info = unwrap .info
        if not info.isClosure or
           not .isInferred() or
           event.kind != .Ends or
           event.param == NoValue or
           event.given != NoValue or
           event.closure != NoValue or
           event.isGlobal or
           event.hasLost or
           .joinsPlaces(NoValue, 0)
        {
            return false
        }

        let program = unwrap .program
        let called  = ref program.functions[event.callee]
        let at      = argumentOf(program, called, event.param)
        if at >= args.count
        {
            return false
        }

        let ended = .capturedValue(args[at], true)
        if ended == AnyOffset or other == AnyOffset or ended == other
        {
            return false
        }

        // The function that makes the closure reads what it ends from these facts.
        var isSaid: bool
        for ref fact in .facts where fact.kind == .Ends and fact.place.root == .Param and fact.place.index == info.paramCount and fact.place.count != 0
        {
            isSaid = isSaid or .captureRange(.index, fact.place.steps[0].first).first == ended
        }

        if not isSaid
        {
            return false
        }

        .tellCaptureApart(ended, other)
        return true
    }

    private mtd tellCaptureApart(ended, other: u64)
    {
        var place  = StrictPlace{root: .Param, index: .info!.paramCount, count: 1}
        var source = place
        place.steps[0]  = {ended, 8}
        source.steps[0] = {other, 8}
        .addFound(StrictFact{kind: .Apart, place: place, source: source})
    }

    // Refuses a closure that keeps what a parameter shows in what it captured, or in a variable of the program. The type of a closure does not
    // say this, so that who calls it through its type would not know that the argument stays. The body tells it where the closure is made.
    private mtd judgeKeeper(at, function: u32)
    {
        let program = unwrap .program
        let info    = ref program.functions[function]
        for ref fact in .signatures!.of(function).found where fact.kind == .Keeps and
                                                              fact.source.root == .Param and
                                                              fact.source.index < info.paramCount
        {
            let isCaptured = fact.place.root == .Param and fact.place.index == info.paramCount
            if not isCaptured and fact.place.root != .Global
            {
                continue
            }

            let name  = program.names.get(program.params[info.firstParam + fact.source.index].name)
            let holder = isCaptured ? "what it captured" : "a variable of the program"
            .report(.StrictErrEscapingView, at, {"param", String.from(name)}, {"what", String.from(holder)})
            return
        }
    }

    // Proves what each closure that the function makes says of the values that it captures. The graph has all the stores of the function, those
    // that come after the closure is made too.
    private mtd judgeCreations()
    {
        if .graph.codes.isEmpty()
        {
            return
        }

        let code = unwrap .code
        for ref inst, i in code.code where inst.op == .Store and
                                           inst.type == .I64 and
                                           .given[inst.b] != NoValue and
                                           .isAddress(inst.a) and
                                           not .isTrusted[i]
        {
            let function = .given[inst.b]
            let info     = ref .program!.functions[function]
            if not info.isClosure
            {
                continue
            }

            let closure = MemoryPlace{region: .regionOf[inst.a], first: .placeAt(inst.a, inst.imm, 8).first}
            for ref fact in .signatures!.of(function).found where fact.kind == .Apart and
                                                                  fact.place.root == .Param and
                                                                  fact.place.index == info.paramCount
            {
                .judgeCreation(cast(u32, i), function, closure, fact.place.steps[0].first, fact.source.steps[0].first)
            }
        }
    }

    // Refuses a closure that captures a value that can lead to what it ends through another one, or that stays after its function: its caller
    // can then give one of them a view of the other.
    private mtd judgeCreation(at, function: u32, closure: MemoryPlace, ended, other: u64)
    {
        let program = unwrap .program
        let info    = ref program.functions[function]
        var params: Array!{MemoryPlace}
        params.resize(info.paramCount)
        params.add({region: closure.region, first: shifted(closure.first, 8)})

        let count = .events.count
        for ref fact in .signatures!.of(function).found where fact.kind == .Ends and
                                                              fact.place.root == .Param and
                                                              fact.place.index == info.paramCount and
                                                              fact.place.count != 0 and
                                                              .captureRange(function, fact.place.steps[0].first).first == ended
        {
            .addEnd(at, function, ref fact.place, params.toSlice(), false)
        }

        let capture = .captureAtStart(function, other)
        let first   = shifted(params[info.paramCount].first, other)
        let width   = program.types.sizeOf(capture.type)
        var views: Array!{RegionWord}
        for word in .graph.wordsOf(.graph.find(closure.region))
        {
            let item = ref .graph.words[word]
            if item.use != .None and
               first != AnyOffset and
               item.offset >= first and
               item.offset < first + width
            {
                views.add(deref item)
            }
        }

        var isShared = views.isEmpty() or
                       .staying.contains(function) or
                       not .isKeptIn(.graph.find(closure.region))
        let canForward = views.count == 1 and .info!.isClosure and .isInferred()
        var needsProof: bool
        for e in count until .events.count
        {
            // The regions that an event ends are listed for the ones of the instructions only, before this.
            var event = .events[e]
            .spread(ref event)
            for ref view in views where not isShared
            {
                .startEnded(ref event)
                let size  = .types.sizeOf(.graph.regions[.graph.find(view.target)].type)
                let shown = size != 0 ? size : WholeSize
                isShared = .leadsToEnded(ref event, .graph.find(view.target), view.shift, shown)
                if not isShared and not needsProof and .canLeadToEnded(ref event, view.shift, shown, .All, NoValue)
                {
                    needsProof = canForward
                    isShared   = not canForward
                }
            }
        }

        .events.resize(count)
        if isShared or needsProof and not .tellNestedCaptureApart(function, closure, ended, other)
        {
            .report(.StrictErrSharedCapture, at, {"value", String.from(program.names.get(.captureAtStart(function, ended).name))}, {"sym", String.from(program.names.get(capture.name))})
        }
    }

    // Leaves a nested closure's requirement to the creator of this closure when both captures were forwarded and the same ends are known.
    private mtd tellNestedCaptureApart(function: u32, closure: MemoryPlace, ended, other: u64)->bool
    {
        let info = unwrap .info
        if .captures == NoValue or .joinsPlaces(NoValue, 0)
        {
            return false
        }

        let from  = .forwardedCapture(function, closure, ended)
        let stays = .forwardedCapture(function, closure, other)
        if from == AnyOffset or stays == AnyOffset or from == stays
        {
            return false
        }

        let inner = ref .program!.functions[function]
        for ref fact in .signatures!.of(function).found where fact.kind == .Ends and
                                                              fact.place.root == .Param and
                                                              fact.place.index == inner.paramCount and
                                                              fact.place.count != 0 and
                                                              .captureRange(function, fact.place.steps[0].first).first == ended
        {
            if fact.place.isDeep or fact.place.steps[0].first != ended
            {
                return false
            }

            var place = fact.place
            place.index          = info.paramCount
            place.steps[0].first = from
            var isKnown: bool
            for ref own in .facts where own.kind == .Ends and samePlace(ref own.place, ref place)
            {
                isKnown = true
                break
            }

            if not isKnown
            {
                return false
            }
        }

        .tellCaptureApart(from, stays)
        return true
    }

    // Returns the enclosing capture that a nested closure copied by value, when its address still shows that same place.
    private mtd forwardedCapture(function: u32, closure: MemoryPlace, offset: u64)->u64
    {
        let capture = .captureAtStart(function, offset)
        let kind    = .program!.types.storageKind(capture.type)
        if not capture.isFixed or kind != .Pointer and kind != .Slice
        {
            return AnyOffset
        }

        let inner = .graph.find(closure.region)
        let outer = .graph.find(.captures)
        let first = shifted(closure.first, 8 + offset)
        let index = .graph.wordOf(inner, first)
        if first == AnyOffset or index == NoValue
        {
            return AnyOffset
        }

        let word   = ref .graph.words[index]
        let target = .graph.find(word.target)
        let item   = ref .graph.regions[target]
        if word.offset != first or word.use != .View or word.shift != 0 or
           item.flags != .Zero or item.firstAlias != NoValue or item.isMixed or item.isLost or item.isLoose
        {
            return AnyOffset
        }

        var from = AnyOffset
        for at in .graph.linksFrom(item.firstLink)
        {
            let link   = ref .graph.links[at]
            let holder = .graph.find(link.region)
            if link.kind == .Shown and holder == inner and link.first == first
            {
                continue
            }

            if link.kind != .Shown or holder != outer or link.first == AnyOffset or from != AnyOffset and from != link.first
            {
                return AnyOffset
            }

            from = link.first
        }

        let program = .program
        for ref original in program.capturesOf(unwrap .info) where original.offset == from and original.isFixed and original.type == capture.type
        {
            let outerIndex = .graph.wordOf(outer, from)
            if outerIndex != NoValue
            {
                let outerWord = ref .graph.words[outerIndex]
                if outerWord.offset == from and outerWord.use == .View and outerWord.shift == 0 and .graph.find(outerWord.target) == target
                {
                    return from
                }
            }
        }

        return AnyOffset
    }

    // Refuses the closures that leave the function when their type does not say what they end or keep. The ones of its own variables are
    // judged at the calls that can run them.
    private mtd judgeCodes()
    {
        .staying.clear()
        if .graph.codes.isEmpty() and .hidden.isEmpty()
        {
            return
        }

        // What the caller has, what the result is, and what they lead to.
        let seen = ref .reached
        seen.clear()
        .outerCodes.clear()
        .reachedSeen.start(.graph.regions.count)
        for i in .graph.regions.count where .graph.ups[i] == i and .outside[i] != OnlyLocal
        {
            discard .reachedSeen.add(cast(u32, i))
            seen.add(cast(u32, i))
        }

        if .result != NoValue and .reachedSeen.add(.graph.find(.result))
        {
            seen.add(.graph.find(.result))
        }

        for ref store in .stores where .result != NoValue and .graph.find(store.target.region) == .graph.find(.result)
        {
            let shown = .graph.find(store.source)
            if .reachedSeen.add(shown)
            {
                seen.add(shown)
            }
        }

        var step = 0_u64
        while step < seen.count
        {
            let region = seen[step]
            step         += 1
            .graph.steps += 1

            // The closures of a list that came there keep their code in the region that they come from.
            .graph.steps += .brought.count
            for ref list in .brought where .graph.find(list.into) == region
            {
                if .reachedSeen.add(.graph.find(list.from))
                {
                    seen.add(.graph.find(list.from))
                }
            }

            for at in .graph.wordsOf(region)
            {
                let word   = .graph.words[at]
                let target = .graph.find(word.target)
                if word.use == .None
                {
                    continue
                }

                if .graph.regions[target].firstCode != NoValue
                {
                    .outerCodes.set(region, 1)
                }
                else if .reachedSeen.add(target)
                {
                    seen.add(target)
                }
            }
        }

        for ref inst, i in .code!.code where .outerCodes.count != 0 and (inst.op == .Store and inst.type == .I64 or inst.op == .MemCopy)
        {
            if not .isAddress(inst.a) or not .outerCodes.contains(.graph.find(.regionOf[inst.a]))
            {
                continue
            }

            if inst.op == .Store
            {
                .judgeGiven(cast(u32, i), .given[inst.b])
                .staying.add(.given[inst.b])
                continue
            }

            if not .isAddress(inst.b)
            {
                continue
            }

            let found = .closuresOf(.regionOf[inst.b], .shiftOf[inst.b], inst.imm)
            for ref closure in rangeOf(ref .codeSearch.listed, found.first, found.count)
            {
                .judgeCode(cast(u32, i), closure)
            }
        }

        // A call can put one there too.
        for kept in .kept where .reachedSeen.contains(.graph.find(kept.shown))
        {
            .judgeCode(kept.at, kept.closure)
        }

        // The ones of a field without a mark: nothing else judges what they show.
        let known = .staying.count
        .judgeHidden()

        // Each closure is judged once, where it is written.
        for ref inst, i in .code.code where .staying.count != 0 and
                                            inst.op == .Store and
                                            .given[inst.b] != NoValue and
                                            .isAddress(inst.a)
        {
            if .staying.contains(.given[inst.b])
            {
                let isHidden = not Slice.contains(rangeOf(ref .staying, 0, known), .given[inst.b])
                .judgeCaptures(cast(u32, i), .given[inst.b], isHidden, {.regionOf[inst.a], shifted(.shiftOf[inst.a], cast(u64, inst.imm))})
            }
        }
    }

    // Remembers a closure that goes to a field without a mark, or to any place, with the place that it comes from.
    private mtd noteHidden(at: u32, place, goal: MemoryPlace, isAny = false)
    {
        .hidden.add({at, {region: place.region, first: place.first, size: ClosureSize}, goal, isAny})
    }

    // Remembers the closures that a copy puts in the fields without a mark of a place, whose region has this type.
    mtd noteCopied(at: u32, type: TypeId, source, goal: MemoryPlace)
    {
        if source.size < ClosureSize
        {
            return
        }

        if .isMovedClosure(type)
        {
            .noteHidden(at, source, goal, isAny: true)
            return
        }

        // Nothing goes there when the source is known to have no closure at all.
        if not .types.hidesClosure(type) or not .types.hasClosure(.graph.regions[.graph.find(source.region)].type)
        {
            return
        }

        var places: Array!{u64}
        .types.listHidden(type, 0, ref places)
        let start = goal.first == AnyOffset ? AnyOffset : goal.first % .types.sizeOf(type)
        for place in places
        {
            if place == AnyOffset or start == AnyOffset
            {
                .noteHidden(at, {region: source.region, first: source.size == ClosureSize ? source.first : AnyOffset}, goal)
            }
            else if place >= start and (source.size == WholeSize or place < start + source.size)
            {
                .noteHidden(at, {region: source.region, first: shifted(source.first, place - start)}, {region: goal.region, first: shifted(goal.first, place - start)})
            }
        }
    }

    // Remembers the closures among what a call puts in a place, when the type of this place does not say that it shows them.
    private mtd noteGiven(at: u32, sources: [..] const MemoryPlace, callee: u32, goal: MemoryPlace, isAny: bool)
    {
        for ref source in sources where source.region != NoValue and source.type != Native.Invalid and not .isOfRuntime(callee)
        {
            if .types.isClosure(source.type)
            {
                .noteHidden(at, source, goal, isAny)
            }
        }
    }

    // Returns whether a type is a closure of the runtime, whose captures no type tells either.
    private mtd isMovedClosure(type: TypeId)->bool
    {
        return type != Native.Invalid and
               .program!.types.kindOf(.program.types.plainOf(type)) == .Struct and
               .types.isClosure(type)
    }

    // Returns whether a function is one of the runtime, which gives closures to tasks.
    mtd const isOfRuntime(callee: u32)->bool => callee != NoValue and moduleOf(unwrap .program, .program.functions[callee].unit) == RuntimeModule

    // Returns whether a place is a field without a mark, which has only what was judged when it went there.
    private mtd isHidden(region: u32, first: u64)->bool
    {
        let type = .graph.regions[.graph.find(region)].type
        if not .types.hidesClosure(type)
        {
            return false
        }

        var places: Array!{u64}
        .types.listHidden(type, 0, ref places)
        for place in places
        {
            if place == AnyOffset or first == AnyOffset or place == first % .types.sizeOf(type)
            {
                return true
            }
        }

        return false
    }

    // Finds the closures that go to a field without a mark, wherever its object is, in `staying`. The checker follows no closure through such
    // a field. So each one captures only what outlives it, or the clause of the function names it, and its callers judge the one that they give.
    private mtd judgeHidden()
    {
        for i in .hidden.count
        {
            let copy = .hidden[i]
            if .isTrusted[copy.at] or
               .isHidden(copy.place.region, copy.place.first) or
               copy.isAny and
               not .isOuter(copy.goal.region)
            {
                continue
            }

            let word = .codeAt(copy.place.region, copy.place.first)
            if word != NoValue and .graph.isKnownCode(.graph.find(.graph.words[word].target))
            {
                .staying.add(.functionsOf(.graph.find(.graph.words[word].target)).toSlice())
            }
            else if (not copy.isAny or .isMovedClosure(.graph.regions[.graph.find(copy.goal.region)].type)) and not .isNamed(copy.place)
            {
                .reportHidden(ref copy)
            }
        }
    }

    // Refuses a closure that nothing names, with the clause to write when there is one.
    private mtd reportHidden(copy: *const HiddenCode)
    {
        let info = unwrap .info
        if .unnamed == NoValue
        {
            .report(.StrictErrStoredCapture, copy.at)
            return
        }

        let name = .program!.names.get(.program.params[info.firstParam + .unnamed].name)
        var text: String
        if copy.goal.region != NoValue
        {
            .climb(copy.goal.region, copy.goal.first, ClosureSize, [])
            for ref root in .climbed where root.flags & .Param and root.index < info.paramCount
            {
                let holder = .types.targetOf(.program.params[info.firstParam + root.index].type)
                if .types.hidesClosure(holder) or .isMovedClosure(holder)
                {
                    text = Format.toString("% keeps %", .placeText(root), name)
                    break
                }
            }
        }

        if text.isEmpty()
        {
            let type = .program.types.plainOf(info.returnType)
            let made = TypeTable.isAddress(.program.types.storageKind(type)) ? .types.targetOf(type) : type
            if .types.hidesClosure(made) or .isMovedClosure(made)
            {
                text = Format.toString("result from %", name)
            }
        }

        if text.isEmpty()
        {
            .report(.StrictErrStoredCapture, copy.at, {"param", String.from(name)})
            return
        }

        .report(.StrictErrStoredCapture, copy.at, {"param", String.from(name)}, {"what", text})
    }

    // Returns whether the caller reaches a region, or gets it.
    private mtd isOuter(region: u32)->bool
    {
        return .reachedSeen.contains(.graph.find(region))
    }

    // Returns whether a closure whose code is not known shows nothing that ends, or is one that a clause of the function names.
    private mtd isNamed(place: MemoryPlace)->bool
    {
        .unnamed = NoValue
        let region = .graph.find(place.region)
        if .graph.regions[region].flags != .Local
        {
            return .graph.regions[region].flags == .Fixed or .isNamedParam(region, place.first, place.size)
        }

        var shown: Array!{u32}
        for word in .graph.wordsOf(region)
        {
            let item = ref .graph.words[word]
            let next = .graph.find(item.target)
            if not .neverEnds(next)
            {
                shown.add(next)
            }
        }

        for item in shown
        {
            if not .isNamedParam(item, 0, WholeSize)
            {
                return false
            }
        }

        return true
    }

    // Returns whether each origin of a place is a closure that the function received, and that a clause says to be kept or shown.
    private mtd isNamedParam(region: u32, first, size: u64)->bool
    {
        .climb(region, first, size, [])
        for ref root in .climbed
        {
            if not (root.flags & .Param) or not .isClosureGiven(root.index)
            {
                return false
            }

            if not .isSaidKept(root.index)
            {
                .unnamed = root.index
                return false
            }
        }

        return not .climbed.isEmpty()
    }

    private mtd isClosureGiven(param: u32)->bool
    {
        let info = unwrap .info
        return param < info.paramCount and .types.isClosure(.program!.params[info.firstParam + param].type)
    }

    // Returns whether a clause of the function says that something with such a field keeps or shows a whole parameter: its callers then judge the
    // closure that they give. They would only follow it in a place that says that it shows it.
    private mtd isSaidKept(param: u32)->bool
    {
        let info = unwrap .info
        for ref clause in .signatures!.of(.index).clauses where clause.kind == .Keeps or clause.kind == .Result
        {
            let type   = .program!.types.plainOf(clause.kind == .Keeps ? clause.subject.type : info.returnType)
            let isView = TypeTable.isAddress(.program.types.storageKind(type))
            let holder = isView ? .types.targetOf(type) : type
            if not .types.hidesClosure(holder) and
               not .isMovedClosure(holder) and
               not (clause.kind == .Keeps and .isHiddenField(ref clause.subject))
            {
                continue
            }

            for ref place in .program.placesOf(clause)
            {
                if place.root == .Param and place.index == param
                {
                    return true
                }
            }
        }

        return false
    }

    // Returns whether a place of a clause is itself a field without a mark that has a closure.
    private mtd isHiddenField(place: *const ClausePlace)->bool
    {
        if place.fieldCount == 0
        {
            return false
        }

        let program = unwrap .program
        let types   = ref program.types
        var item: TypeId
        switch place.root
        {
        case .Param:  item = program.params[.info!.firstParam + place.index].type
        case .Global: item = program.symbols[place.index].type
        default:      return false
        }

        var last: u32
        for name in program.fieldsOf(place)
        {
            item = types.plainOf(item)
            while TypeTable.isAddress(types.kindOf(item))
            {
                item = types.plainOf(types.get(item).element)
            }

            if not TypeTable.hasFields(types.kindOf(item))
            {
                return false
            }

            let layout = types.structOf(item)
            var isFound: bool
            for i in layout.firstField until layout.firstField + layout.fieldCount where types.fields[i].name == name
            {
                last    = i
                item    = types.fields[i].type
                isFound = true
                break
            }

            if not isFound
            {
                return false
            }
        }

        return .types.isUnmarked(last)
    }

    // Refuses the functions of a closure when they do something that its type does not say.
    private mtd judgeCode(at: u32, closure: MemoryClosure)
    {
        let word = .codeAt(closure.region, closure.first)
        if word == NoValue
        {
            return
        }

        for function in .functionsOf(.graph.find(.graph.words[word].target))
        {
            .judgeGiven(at, function)
            .staying.add(function)
        }
    }

    // Refuses what a closure that stays captured, when who runs it cannot know that it ended.
    //
    // The type of a closure says nothing of what it captured: the end of what an address shows would be unknown to all who run this closure.
    // It captures values, what it owns, and constants. A group of clauses does not change this: it says when an object ends, and not that the
    // place which keeps the closure ends with it (`memory.closure_stays.swg`).
    private mtd judgeCaptures(at, function: u32, isHidden: bool, closure: MemoryClosure)
    {
        if function == NoValue
        {
            return
        }

        let program = unwrap .program
        let info    = ref program.functions[function]
        var words: Array!{AddressWord}
        for ref capture in program.capturesOf(info)
        {
            if capture.isAddress
            {
                // A variable of the function.
                if isHidden
                {
                    .report(.StrictErrStoredCapture, at, {"sym", String.from(program.names.get(capture.name))}, {"what", String.from("variable")})
                }

                continue
            }

            words.clear()
            .listWords(capture.type, 0, ref words)
            for ref word in words where not .staysFor(word)
            {
                let place = .graph.wordOf(.graph.find(closure.region), shifted(closure.first, 8 + capture.offset + word.offset))
                if word.use == .View and
                   place != NoValue and
                   .neverEnds(.graph.find(.graph.words[place].target))
                {
                    // A constant.
                    continue
                }

                let kind = program.types.kindOf(program.types.plainOf(capture.type))
                if kind == .String or kind == .Slice
                {
                    .report(.StrictErrStoredCapture, at, {"sym", String.from(program.names.get(capture.name))})
                }
                else
                {
                    .report(.StrictErrStoredCapture, at, {"sym", String.from(program.names.get(capture.name))}, {"type", String.from(program.typeName(capture.type))})
                }

                break
            }
        }
    }

    // Returns whether a region has constants only, or nothing that is known to be an address, whatever shows it.
    private mtd neverEnds(region: u32)->bool
    {
        let shown = ref .graph.regions[region]
        if not shown.isEmpty and shown.flags != .Fixed or shown.firstAlias != NoValue or shown.isMixed or shown.isLost
        {
            return false
        }

        for at in .graph.linksFrom(shown.firstLink) where .graph.links[at].kind != .Shown
        {
            return false
        }

        return true
    }

    // Returns whether an address that a closure captured shows what this closure owns.
    private mtd staysFor(word: *const AddressWord)->bool
    {
        return word.use == .None or word.use == .Owned and word.target != Native.Invalid and not .types.hasView(word.target)
    }

    // Records the places that can be captured by an opaque closure in a result.
    private mtd rememberReturnedCode(region: u32, sources: [..] const MemoryPlace)
    {
        var code = NoValue
        for source in sources where source.region != NoValue and .ownsReturnedContent(source)
        {
            if code == NoValue
            {
                code = .graph.addCode(NoValue)
                .graph.unite(region, code)
            }

            .codeSearch.returnedCaptures.add({code, .current, source})
        }
    }

    // Tests whether the factory argument exposes owned content to the returned closure.
    private mtd ownsReturnedContent(source: MemoryPlace)->bool
    {
        let owner = .graph.find(source.region)
        let type  = .graph.regions[owner].type
        if type == Native.Invalid
        {
            return false
        }

        var words: Array!{AddressWord}
        .listWords(type, 0, ref words)
        for word in words where word.use == .Owned and meets(word.offset, word.size, source.first, source.size)
        {
            return true
        }

        return false
    }

    // Ends the places the caller gave the factory to capture.
    private mtd endReturnedCaptures(at, code: u32, closure: MemoryPlace, hasLoops: bool)
    {
        for ref returned in .codeSearch.returnedCaptures where .graph.find(returned.code) == code and
                                                        (returned.at < at or hasLoops and .canFollow(returned.at, at))
        {
            var place = returned.source
            place.region = .graph.find(place.region)
            place.type   = .graph.regions[place.region].type
            .events.add({at: at, kind: .Ends, place: place, closure: closure.region, closureAt: closure.first, isUnknown: true})
        }
    }

    // Ends all that a closure captured, when nothing tells what it does.
    private mtd endCaptured(at: u32, place: MemoryPlace, hasLoops = false)
    {
        let region = .graph.find(place.region)
        let holder = ref .graph.regions[region]
        if .graph.isOne(region) and not holder.isLost and not holder.isCarved and place.first < .types.sizeOf(holder.type)
        {
            let type = .typeAt(holder.type, place.first, #sizeof(u64), unshared: true)
            // A plain function address has no captures. Other fields can follow it in the same object.
            if .program!.types.storageKind(type) == .Function and
               not .types.hasUnion(holder.type) and not .types.hasUnion(holder.type, false)
            {
                return
            }
        }

        if not .codeSearch.returnedCaptures.isEmpty()
        {
            let code = .codeOf(MemoryClosure{region, place.first})
            if code != NoValue and .graph.hasUnknownCode(code)
            {
                .endReturnedCaptures(at, code, place, hasLoops)
            }
        }

        for word in .graph.wordsOf(region)
        {
            let item   = .graph.words[word]
            let target = .graph.find(item.target)
            let shown  = ref .graph.regions[target]
            if item.use != .None and
               item.use != .Owned and
               (shown.flags != .Fixed or shown.firstCode != NoValue and .graph.hasPlace(target)) and
               not shown.isEmpty and
               meets(item.offset, 8, place.first, place.size)
            {
                .events.add(MemoryEvent{at: at, kind: .Ends, place: {region: target, type: shown.type}, closure: place.region, closureAt: place.first, isUnknown: true})
            }
        }
    }

    // Returns whether the unknown code that runs came to the function in a closure. Who gives this closure shows that it ends
    // nothing else of the function.
    mtd isOfCaller(event: *const MemoryEvent)->bool
    {
        if not event.isUnknown
        {
            return false
        }

        let word = .graph.wordOf(.graph.find(event.closure), event.closureAt)
        if word == NoValue
        {
            return false
        }

        var isReceived: bool
        for at in .graph.linksOf(.graph.find(.graph.words[word].target))
        {
            let link   = .graph.links[at]
            let holder = .graph.find(link.region)
            if link.kind != .Shown or not .isInClosure(holder, link.first)
            {
                return false
            }

            .climb(holder, link.first, link.size, [])
            for ref root in .climbed
            {
                if root.flags == .Global
                {
                    return false
                }

                isReceived = isReceived or root.flags & .Param
            }
        }

        return isReceived
    }

    // Returns whether a word of a region belongs to a closure, by the type of the region.
    private mtd const isInClosure(region: u32, offset: u64)->bool
    {
        if offset == AnyOffset
        {
            return false
        }

        let types = ref .program!.types
        var type  = .graph.regions[region].type
        var rest  = offset
        if region == .captures
        {
            let info = unwrap .info
            for ref capture in .program.capturesOf(info) where not capture.isAddress and
                                                               offset >= capture.offset and
                                                               offset < capture.offset + types.sizeOf(capture.type)
            {
                type = capture.type
                rest = offset - capture.offset
            }
        }

        while type != Native.Invalid
        {
            let item = types.plainOf(type)
            type = Native.Invalid
            switch types.kindOf(item)
            {
            case .Closure:
                return true

            case .Array:
                type = types.get(item).element
                rest = types.sizeOf(type) != 0 ? rest % types.sizeOf(type) : 0_u64

            case .Struct, .Record:
                let layout = types.structOf(item)
                for ref field in types.fieldsOf(layout) where field.offset <= rest and
                                                              rest < field.offset + types.sizeOf(field.type)
                {
                    type = field.type
                    rest -= field.offset
                    break
                }

            default:
                break
            }
        }

        return false
    }

    // A call can run each closure that its arguments lead to, and this one does what its body does to what it captured.
    private mtd readClosures(at: u32, args: [..] const IrValue, callee: u32)
    {
        if .graph.codes.isEmpty() or callee != NoValue and .keepsQuiet(callee)
        {
            return
        }

        // What the compiler writes for the end of a value does not list its parameter.
        let isListed = callee != NoValue and .program!.functions[callee].kind != .Hook
        let info     = isListed ? .program!.functions.opIndexPtr(callee) : null
        var place    = info and returnsInMemory(unwrap .program, info.returnType) ? 1_u64 : 0
        for i in info ? info.paramCount : cast(u32, args.count)
        {
            if place >= args.count
            {
                break
            }

            if .isAddress(args[place])
            {
                let size = info ? .shownSizeOf(.program!.params[info.firstParam + i].type) : WholeSize
                .runFrom(at, .regionOf[args[place]], .shiftOf[args[place]], size, info ? i : NoValue)
            }

            place += info ? .program!.types.argumentCount(.program.params[info.firstParam + i].type) : 1
        }
    }

    // Returns how much of what it receives a parameter of a type can read at this place.
    mtd const shownSizeOf(type: TypeId)->u64
    {
        let size = .types.sizeShown(.program!.types.plainOf(type))
        return size != 0 ? size : WholeSize
    }

    // Returns whether each source is a closure whose code is known.
    private mtd areClosures(sources: [..] const MemoryPlace)->bool
    {
        for ref source in sources
        {
            let word = source.region != NoValue ? .codeAt(source.region, source.first) : NoValue
            if word == NoValue or not .graph.isKnownCode(.graph.find(.graph.words[word].target))
            {
                return false
            }
        }

        return sources.count != 0
    }

    // Returns whether a function runs none of the closures that it can reach.
    private mtd keepsQuiet(callee: u32)->bool
    {
        let target = .program!.functions[callee].target
        return isReleaseOfClosure(.program, callee) or target < .program.module.functions.count and .isSilentCall(target)
    }

    // Remembers that a call can run each closure that a part of a region leads to, for the parameter `given` of the called function.
    private mtd runFrom(at, region: u32, first, size: u64, given: u32)
    {
        .codeSearch.runs.add({at, given, region, first, size})
    }

    // Reads what a closure does when somebody else calls it.
    private mtd runClosure(at, function: u32, closure: *const MemoryClosure, given: u32)
    {
        let captured = MemoryPlace{region: closure.region, first: shifted(closure.first, 8)}
        let info     = ref .program!.functions[function]
        .judgeGiven(at, function)
        var params: Array!{MemoryPlace}
        params.resize(info.paramCount)
        params.add(captured)
        let signature = .signatures!.of(function)
        var isDropping: bool
        for ref fact in signature.found where fact.kind == .Drops
        {
            isDropping = true
            .drops.add({at, fact.place.type})
        }

        for ref fact in signature.found where fact.kind == .Ends
        {
            let count = .events.count
            .addEnd(at, function, ref fact.place, params.toSlice(), isDropping)
            for i in count until .events.count
            {
                .events[i].given = given
                .events[i].param = NoValue
            }

            .markClosure(count, closure)
        }

        for ref fact in signature.found where fact.kind == .Keeps
        {
            let target = .resolve(ref fact.place, params.toSlice())
            let source = .resolve(ref fact.source, params.toSlice())
            if source.region != NoValue and target.region != NoValue
            {
                .keep(at, target, [source], function)
            }
        }
    }
}
