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
        for ref capture in rangeOf(ref program.closureCaptures, info.firstCapture, info.captureCount)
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
        const Size = ClosureCaptureSize + 8
        if .codeAt(source.region, source.first) == NoValue or source.size < Size
        {
            return false
        }

        var offsets: Array!{u64}
        var word = .graph.regions[.graph.find(source.region)].firstWord
        while word != NoValue
        {
            let item = ref .graph.words[word]
            if meets(item.offset, 8, source.first, Size)
            {
                offsets.add(item.offset)
            }

            word = item.next
        }

        for offset in offsets
        {
            let isAny = offset == AnyOffset or source.first == AnyOffset
            let shift = isAny ? AnyOffset : offset - #wrap source.first
            let from  = .graph.find(.graph.words[.graph.wordAt(source.region, offset, ref .types)].target)
            if shift == 0 and target.first != AnyOffset and .graph.isKnownCode(from)
            {
                // Two closures in one place keep their own code: only the place has both.
                for function in .functionsOf(from)
                {
                    .setCode(target.region, target.first, function)
                }

                continue
            }

            .copyWord(at, target, source, shift, shift, .View, callee, isExact: not isAny)
        }

        return true
    }

    // Lists what a closure at a place captured, for a value that can show something of the types `goals` of a group.
    private mtd addCaptured(region: u32, first: u64, group: u32, goals: u64, depth: u32)
    {
        var targets: Array!{u32}
        var word = .graph.regions[.graph.find(region)].firstWord
        while word != NoValue
        {
            let item = ref .graph.words[word]
            if item.offset != AnyOffset and
               first != AnyOffset and
               item.offset != first and
               meets(item.offset, 8, first, ClosureCaptureSize + 8)
            {
                targets.add(.graph.find(item.target))
            }

            word = item.next
        }

        for target in targets
        {
            let held = .graph.regions[target].type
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
        if .codeAt(start, first) != NoValue
        {
            found.add({start, first})
        }
        else
        {
            let word = .graph.wordAt(start, first, ref .types)
            .addKept(.graph.find(.graph.words[word].target), ref found)
        }

        if found.isEmpty()
        {
            .endCaptured(at, MemoryPlace{region: start, first: first, size: ClosureCaptureSize + 8})
            return false
        }

        let given   = args[0 until args.count - 1]
        var isKnown = true
        for ref closure in found
        {
            let word   = .codeAt(closure.region, closure.first)
            let target = word != NoValue ? .graph.find(.graph.words[word].target) : NoValue
            if target == NoValue or not .graph.isKnownCode(target)
            {
                .endCaptured(at, MemoryPlace{region: closure.region, first: closure.first, size: ClosureCaptureSize + 8})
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
        var word = .graph.regions[.graph.find(closure.region)].firstWord
        while word != NoValue
        {
            let item = ref .graph.words[word]
            if item.use != .None and .isCapture(item.offset, closure.first)
            {
                targets.add(.graph.find(item.target))
            }

            word = item.next
        }

        for target in targets where .graph.regions[target].firstCode == NoValue
        {
            .runFrom(at, target, 0, WholeSize, NoValue)
        }
    }

    // Returns the word of the code of the closure that captured what is at an offset of a region, or `NoValue`.
    mtd closureOf(region: u32, offset: u64)->u32
    {
        var word = .graph.codes.isEmpty() ? NoValue : .graph.regions[region].firstWord
        while word != NoValue
        {
            let item = ref .graph.words[word]
            if .isCapture(offset, item.offset) and .graph.regions[.graph.find(item.target)].firstCode != NoValue
            {
                return word
            }

            word = item.next
        }

        return NoValue
    }

    // Returns whether a word is in what the closure at a place captured.
    private mtd const isCapture(offset, first: u64)->bool
    {
        return offset != AnyOffset and
               first != AnyOffset and
               offset > first and
               offset < first + ClosureCaptureSize + 8
    }

    // Lists the closures that calls put behind an address.
    private mtd addKept(shown: u32, found: *Array!{MemoryClosure})
    {
        for ref kept in .kept where .graph.find(kept.shown) == shown
        {
            found.add(kept.closure)
        }
    }

    // Remembers the closures of some values that go behind an address.
    private mtd keepClosures(shown: u32, type: TypeId, sources: [..] const MemoryPlace)
    {
        let kind = .program!.types.kindOf(type)
        if .graph.codes.isEmpty() or type != Native.Invalid and not TypeTable.isAggregate(kind) and kind != .Array and kind != .Closure
        {
            return
        }

        if not .isCodeShown
        {
            for source in sources where source.region != NoValue and not .graph.isOver()
            {
                .findClosures(source.region, source.first, source.size, ref .shownCode)
            }

            .isCodeShown = true
        }

        for closure in .shownCode
        {
            .graph.steps += 1
            let key = mixed(mixed(shown, closure.region), closure.first)
            if not .keptOnce.contains(key)
            {
                .keptOnce.set(key, 1)
                .kept.add({shown, closure})
            }
        }
    }

    // Lists the closures that a part of a region has, or leads to.
    private mtd findClosures(start: u32, first, size: u64, found: *Array!{MemoryClosure})
    {
        let seen = ref .reached
        seen.clear()
        .reachedSeen.start(.graph.regions.count)
        discard .reachedSeen.add(.graph.find(start))
        seen.add(.graph.find(start))
        var step = 0_u64
        while step < seen.count and not .graph.isOver()
        {
            let region = seen[step]
            step         += 1
            .graph.steps += 1
            .addKept(region, found)
            var word = .graph.regions[region].firstWord
            while word != NoValue
            {
                let item   = .graph.words[word]
                let target = .graph.find(item.target)
                word = item.next
                if step == 1 and not meets(item.offset, 8, first, size)
                {
                    continue
                }

                if .graph.regions[target].firstCode != NoValue
                {
                    found.add({region, item.offset})
                }
                else if item.use != .None and .reachedSeen.add(target)
                {
                    seen.add(target)
                }
            }
        }
    }

    private mtd functionsOf(region: u32)->Array!{u32}
    {
        var result: Array!{u32}
        var code = .graph.regions[region].firstCode
        while code != NoValue
        {
            let function = .graph.codes[code].function
            if not result.contains(function)
            {
                result.add(function)
            }

            code = .graph.codes[code].next
        }

        return result
    }

    // Refuses the closures that leave the function when their type does not say what they end or keep. The ones of its own variables are
    // judged at the calls that can run them.
    private mtd judgeCodes()
    {
        if .graph.codes.isEmpty()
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
            var at     = .graph.regions[region].firstWord
            step         += 1
            .graph.steps += 1
            while at != NoValue
            {
                let word   = .graph.words[at]
                let target = .graph.find(word.target)
                at = word.next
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
                continue
            }

            if not .isAddress(inst.b)
            {
                continue
            }

            var found: Array!{MemoryClosure}
            .findClosures(.regionOf[inst.b], .shiftOf[inst.b], inst.imm, ref found)
            for ref closure in found
            {
                let word = .codeAt(closure.region, closure.first)
                if word == NoValue
                {
                    continue
                }

                for function in .functionsOf(.graph.find(.graph.words[word].target))
                {
                    .judgeGiven(cast(u32, i), function)
                }
            }
        }
    }

    // Ends all that a closure captured, when nothing tells what it does.
    private mtd endCaptured(at: u32, place: MemoryPlace)
    {
        var word = .graph.regions[.graph.find(place.region)].firstWord
        while word != NoValue
        {
            let item = .graph.words[word]
            word = item.next
            let target = .graph.find(item.target)
            let shown  = ref .graph.regions[target]
            if item.use != .None and
               item.use != .Owned and
               shown.flags != .Fixed and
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
        var at = .graph.regions[.graph.find(.graph.words[word].target)].firstLink
        while at != NoValue
        {
            let link   = .graph.links[at]
            let holder = .graph.find(link.region)
            at = link.next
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
            for ref capture in rangeOf(ref .program.closureCaptures, info.firstCapture, info.captureCount) where not capture.isAddress and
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
                for i in layout.firstField until layout.firstField + layout.fieldCount where types.fields[i].offset <= rest and
                                                                                             rest < types.fields[i].offset + types.sizeOf(types.fields[i].type)
                {
                    type = types.fields[i].type
                    rest -= types.fields[i].offset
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

        let info  = callee != NoValue ? .program!.functions.opIndexPtr(callee) : null
        var place = info and returnsInMemory(unwrap .program, info.returnType) ? 1_u64 : 0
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

            place += info and TypeTable.isPair(.program!.types.storageKind(.program.params[info.firstParam + i].type)) ? 2_u64 : 1
        }
    }

    // Returns how much of what it receives a parameter of a type can read at this place.
    mtd const shownSizeOf(type: TypeId)->u64
    {
        let types  = ref .program!.types
        let item   = types.plainOf(type)
        let kind   = types.storageKind(item)
        let target = TypeTable.isAggregate(kind) ? item : .types.targetOf(item)
        let isOne  = TypeTable.isAggregate(kind) or kind == .Pointer
        let size   = isOne and target != Native.Invalid and target != Native.Void ? types.sizeOf(target) : WholeSize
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
        let info = ref .program!.functions[callee]
        return .signatures!.of(callee).isRuntime or info.symbol != 0 and .program.names.get(.program.symbols[info.symbol].name) == "opDrop"
    }

    // Runs each closure that a part of a region leads to, for the parameter `given` of the called function.
    private mtd runFrom(at, region: u32, first, size: u64, given: u32)
    {
        var found: Array!{MemoryClosure}
        .findClosures(region, first, size, ref found)
        for ref closure in found
        {
            let word   = .codeAt(closure.region, closure.first)
            let target = word != NoValue ? .graph.find(.graph.words[word].target) : NoValue
            if target == NoValue or not .graph.isKnownCode(target)
            {
                .endCaptured(at, MemoryPlace{region: closure.region, first: closure.first, size: ClosureCaptureSize + 8})
            }

            if target == NoValue
            {
                continue
            }

            for function in .functionsOf(target)
            {
                .runClosure(at, function, closure, given)
            }
        }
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
