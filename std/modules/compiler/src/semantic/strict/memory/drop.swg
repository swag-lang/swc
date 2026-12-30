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

    // Ends, before the first line of an `opDrop`, what its fields show and that can be the owner of the value: the end of this owner is what
    // releases the value then, and nothing says which of its fields ended before. An `Up` was cleared by `Children`.
    private mtd readOwnersEnd()
    {
        let info = unwrap .info
        if info.symbol == 0 or info.paramCount == 0 or .program!.types.kindOf(info.receiver) != .Struct
        {
            return
        }

        let program = unwrap .program
        let type    = program.types.plainOf(info.receiver)
        if program.names.get(program.symbols[info.symbol].name) != "opDrop"
        {
            return
        }

        let place = .paramPlace[0]
        var words: Array!{AddressWord}
        .listWords(type, 0, ref words)
        for ref word in words where word.use == .View and not .types.isOpaque(word.target) and .types.ownsInside(word.target, type)
        {
            let index = .graph.wordAt(place.region, shifted(place.first, word.offset), ref .types)
            let shown = .graph.words[index].target
            .events.add(MemoryEvent{at: 0, kind: .Ends, place: {region: shown, type: word.target}, isStorage: true, isEntry: true, isGiven: true, callee: .index})
        }
    }

    // Returns the type of the value that ends, or `Invalid`.
    private mtd const endedType(at: u32, type: TypeId)->TypeId
    {
        let callee   = .callees[at]
        let receiver = callee != NoValue ? .program!.functions[callee].receiver : Native.Invalid
        return receiver != Native.Invalid ? .program!.types.plainOf(receiver) : type
    }

    // Returns whether a value that runs code of the source at its end has a view at an offset of a type.
    //
    // A plain pointer without a mark does not say whether it owns what it shows, as the ones of the sources that are not strict: it is not
    // taken for a view.
    private mtd const readsAtEnd(type: TypeId, offset: u64, isInOwner = false)->bool
    {
        let types  = ref .program!.types
        let item   = types.plainOf(type)
        let record = types.get(item)
        if record.kind == .Array
        {
            let width = types.sizeOf(record.element)
            return .readsAtEnd(record.element, offset == AnyOffset or width == 0 ? AnyOffset : offset % width, isInOwner)
        }

        if record.kind != .Struct and record.kind != .Record
        {
            return false
        }

        let isOwner = isInOwner or .signatures!.endsItself(types.structIndex(item))
        let layout  = types.structOf(item)
        for i in layout.firstField until layout.firstField + layout.fieldCount
        {
            // The fields of a union are at the same place.
            let field = ref types.fields[i]
            if offset != AnyOffset and (offset < field.offset or offset - field.offset >= types.sizeOf(field.type))
            {
                continue
            }

            let kind = types.kindOf(types.plainOf(field.type))
            if isOwner and .types.useOf(i) == .View and (kind != .Pointer and kind != .BlockPointer or hasMark(.program, field))
            {
                return true
            }

            if .readsAtEnd(field.type, offset == AnyOffset ? AnyOffset : offset - field.offset, isOwner)
            {
                return true
            }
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
                if .isEnteredContext(region)
                {
                    .reportContext(store.at)
                }
                else
                {
                    .report(.StrictErrEscapingView, store.at)
                }

                return
            }
        }

        let what = String.from(.eventName(ref event))
        if name != 0
        {
            .canAssume = .canAssume or .hasLost
            .report(.StrictErrEndedView, event.at, {"sym", String.from(.program!.names.get(name))}, {"what", what})
        }
        else
        {
            .canAssume = .canAssume or .hasLost
            .report(.StrictErrEndedView, event.at, {"what", what})
        }
    }
}
