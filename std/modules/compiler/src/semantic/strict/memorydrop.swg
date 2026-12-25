#global internal
#global namespace Semantic

using Core

// The end of a value reads what this value shows, when its type says what it does at its end: the storage must still be there.

impl MemoryChecker
{
    // Reads what the end of a value, and of what it owns, can read.
    private mtd readEnd(at: u32, inst: *const IrInst)
    {
        let value = inst.imm != 0 ? .code!.arguments[inst.b] : NoValue
        if value == NoValue or not .isAddress(value)
        {
            return
        }

        let start = .graph.find(.regionOf[value])
        let type  = .graph.regions[start].type
        let first = .shiftOf[value]
        let size  = .types.sizeOf(.endedType(at, type))
        .flow.known.start(.graph.regions.count)
        .flow.seen.clear()
        discard .flow.known.add(start)
        .flow.seen.add(start)
        var k = 0_u64
        while k < .flow.seen.count
        {
            let region = .flow.seen[k]
            var word   = .graph.regions[region].firstWord
            while word != NoValue
            {
                let index = word
                let item  = .graph.words[word]
                word = item.next
                .graph.steps += 1
                if item.use == .None or k == 0 and not meets(item.offset, item.size, first, size != 0 ? size : WholeSize)
                {
                    continue
                }

                let next = .graph.find(item.target)
                if item.use == .Owned
                {
                    if .flow.known.add(next)
                    {
                        .flow.seen.add(next)
                    }
                }
                else if .flow.isSet(.flow.firstWord + index) and .readsAtEnd(.graph.regions[region].type, item.offset) and .flow.isNew(.flow.firstWord + index)
                {
                    .reportEndRead(at, start, next, .nameOf[value])
                    return
                }
            }

            k += 1
        }
    }

    // Returns the type of the value that ends, or `Invalid`.
    private mtd const endedType(at: u32, type: TypeId)->TypeId
    {
        let callee   = .callees[at]
        let receiver = callee != NoValue ? .program!.functions[callee].receiver : Native.Invalid
        return receiver != Native.Invalid ? .program!.types.plainOf(receiver) : type
    }

    // Returns whether the address at an offset of a type is in a value that runs code of the source at its end.
    private mtd readsAtEnd(type: TypeId, offset: u64)->bool
    {
        let types = ref .program!.types
        var item  = types.plainOf(type)
        var rest  = offset
        while item != Native.Invalid
        {
            let record = types.get(item)
            if record.kind == .Array
            {
                let width = types.sizeOf(record.element)
                rest = rest == AnyOffset or width == 0 ? AnyOffset : rest % width
                item = types.plainOf(record.element)
                continue
            }

            if record.kind != .Struct and record.kind != .Record
            {
                return false
            }

            if .signatures!.endsItself(types.structIndex(item))
            {
                return true
            }

            let layout = types.structOf(item)
            var next   = Native.Invalid
            for i in layout.firstField until layout.firstField + layout.fieldCount where rest == AnyOffset or
                                                                                          types.fields[i].offset <= rest and
                                                                                          rest < types.fields[i].offset + types.sizeOf(types.fields[i].type)
            {
                if rest == AnyOffset
                {
                    if .readsAtEnd(types.fields[i].type, AnyOffset)
                    {
                        return true
                    }

                    continue
                }

                next = types.plainOf(types.fields[i].type)
                rest -= types.fields[i].offset
                break
            }

            item = next
        }

        return false
    }

    // Reports the line to correct: where the value received a view that ends first, else where this view ends.
    private mtd reportEndRead(at, holder, region: u32, name: NameId)
    {
        var found = NoValue
        for ref event, i in .events where event.at <= at and Slice.contains(.endedBy(event), region)
        {
            found = cast(u32, i)
        }

        if found == NoValue
        {
            .reportEnded(at, region, name, 0)
            return
        }

        let event = .events[found]
        if .isEnd[event.at] or event.kind == .Leaves
        {
            for ref store in .stores where .graph.find(store.source) == region and .graph.find(store.target.region) == holder
            {
                .report(.StrictErrEscapingView, store.at)
                return
            }
        }

        let what = String.from(.eventName(ref event))
        if name != 0
        {
            .report(.StrictErrEndedView, event.at, {"sym", String.from(.program!.names.get(name))}, {"what", what})
        }
        else
        {
            .report(.StrictErrEndedView, event.at, {"what", what})
        }
    }
}
