#global internal
#global namespace Semantic

using Core

// The addresses that an event ends alone, and not with their region.
//
// Another case of a tagged union ends the value of the first one, even a number that owns nothing: an address of this value then shows
// something of another type.

// Stands for a value that nothing tells the source of.
private const NoSource = Swag.U64.Max

// Returns the source of the values read from an address in memory, which is no register.
func wordSource(word: u32)->u64 => cast(u64, word + 1) << 32

impl MemoryChecker
{
    // Reads the assignments that can change the case of a union.
    private mtd readCases()
    {
        for ref mark in .marks!.changes.changes where mark.kind == .Case and .isAddress(mark.address)
        {
            var place = .placeAt(mark.address, mark.offset, mark.size)
            place.type = .typeAt(.graph.regions[.graph.find(place.region)].type, place.first, place.size)
            .events.add(MemoryEvent{at: mark.at, kind: .Ends, place: place, isCase: true, name: mark.name})
        }
    }

    // Finds the addresses of the values of a case that each event ends.
    private mtd findCases()
    {
        .flow.inner.clear()
        for i in .events.count
        {
            let event = .events.opIndexPtr(i)
            event.firstInner = cast(u32, .flow.inner.count)
            .addFoundParts(event)
            if event.kind == .Moves
            {
                .addMovedParts(event)
            }

            event.innerCount = cast(u32, .flow.inner.count) - event.firstInner
            if event.guarded != Native.Invalid
            {
                .addField(event)
                event.innerCount = cast(u32, .flow.inner.count) - event.firstInner
                continue
            }

            for place in rangeOf(ref .heldCases, event.firstCase, event.caseCount)
            {
                .addCases(.graph.find(place.region), place)
                .addShownCases(.graph.find(place.region), place)
            }

            let isClass = event.kind == .Class
            let type    = isClass and not event.isStorage ? .typeAt(event.place.type, event.place.first, event.place.size) : event.place.type
            if type == Native.Invalid or event.kind == .Leaves or not .types.hasUnion(type)
            {
                event.innerCount = cast(u32, .flow.inner.count) - event.firstInner
                continue
            }

            if isClass
            {
                for region in .graph.regions.count where .graph.ups[region] == region and
                                                         .graph.regions[region].type != Native.Invalid and
                                                         .types.hasUnion(.graph.regions[region].type) and
                                                         .types.holds(.graph.regions[region].type, event.place.type)
                {
                    .addCases(cast(u32, region), {region: cast(u32, region), first: AnyOffset})
                }
            }
            else
            {
                .addCases(.graph.find(event.place.region), event.place)
                .addShownCases(.graph.find(event.place.region), event.place)
            }

            event.innerCount = cast(u32, .flow.inner.count) - event.firstInner
        }
    }

    // Adds the addresses that lead to a value of a union that is in a place.
    private mtd addCases(region: u32, place: MemoryPlace)
    {
        for h in .flow.holderStart[region] until .flow.holderStart[region + 1]
        {
            let holder = .flow.holders[h]
            var target = Native.Invalid
            var shift  = AnyOffset
            if holder < .flow.firstWord
            {
                target = .typeOf[holder] != Native.Invalid ? .types.targetOf(.typeOf[holder]) : 0_u32
                shift  = .shiftOf[holder]
            }
            else
            {
                target = .targetOfWord(cast(u32, holder - .flow.firstWord))
                shift  = .graph.words[holder - .flow.firstWord].shift
            }

            .graph.steps += 1
            if target != Native.Invalid and
               target != Native.Void and
               .isInCase(.graph.regions[region].type, 0, target, shift, place)
            {
                .flow.inner.add(holder)
            }
        }
    }

    // Adds the addresses that a call found in a place, and that can lead to a value of a union there.
    private mtd addShownCases(region: u32, place: MemoryPlace)
    {
        let type = .graph.regions[region].type
        for ref link in rangeOf(ref .backLinks, .backStart[region], .backStart[region + 1] - .backStart[region]) where link.kind == .Inside
        {
            let shown  = link.region
            let target = .graph.regions[shown].type
            .graph.steps += 1
            if not .graph.regions[shown].isLoose or
               not meets(link.first, link.size, place.first, place.size) or
               target != Native.Invalid and
               not .isInCase(type, 0, target, AnyOffset, place)
            {
                continue
            }

            for h in .flow.holderStart[shown] until .flow.holderStart[shown + 1]
            {
                let holder = .flow.holders[h]
                if holder >= .flow.firstWord or not .flow.isPlace[holder]
                {
                    .flow.inner.add(holder)
                }
            }
        }
    }

    // Adds the variables and the fields that show a value itself, when it moves and owns nothing: what they show has no value any more, and an
    // address taken again after the move is a good one.
    private mtd addMovedParts(event: *const MemoryEvent)
    {
        let place = event.place
        if place.type == Native.Invalid or
           not .isExact(ref place) or
           .types.hasObject(place.type) or
           not .types.isLost(place.type)
        {
            return
        }

        let region = .graph.find(place.region)
        for h in .flow.holderStart[region] until .flow.holderStart[region + 1]
        {
            let holder = .flow.holders[h]
            let isWord = holder >= .flow.firstWord
            if not isWord and
               (.nameOf[holder] == 0 or
                .flow.isPlace[holder] or
                holder < .code!.paramCount or
                holder == event.place.base)
            {
                continue
            }

            let shift = isWord ? .graph.words[holder - .flow.firstWord].shift : .shiftOf[holder]
            .graph.steps += 1
            if meets(shift, 1, place.first, place.size)
            {
                .flow.inner.add(holder)
            }
        }
    }

    // Adds the variables that can show what a call found in the content that an event ends, in the region that has this content too.
    private mtd addFoundParts(event: *const MemoryEvent)
    {
        for part in rangeOf(ref .foundParts, event.firstPart, event.partCount)
        {
            let source = event.place.base != NoValue ? .sourceOf(event.place.base) : NoSource
            for h in .flow.holderStart[part.region] until .flow.holderStart[part.region + 1]
            {
                let holder = .flow.holders[h]
                let isWord = holder >= .flow.firstWord
                if not isWord and (.typeOf[holder] == Native.Invalid or .flow.isPlace[.baseOf[holder]])
                {
                    continue
                }

                let target = isWord ? .targetOfWord(cast(u32, holder - .flow.firstWord)) : .types.targetOf(.typeOf[holder])
                let origin = isWord ? wordSource(cast(u32, holder - .flow.firstWord)) : .sourceOf(holder)
                .graph.steps += 1
                if origin == source and source != NoSource or target == Native.Void or not .types.ownsInside(part.type, target) or .paramOf(origin, 0) != NoValue
                {
                    continue
                }

                .flow.inner.add(holder)
            }
        }
    }

    // Returns what tells where a value comes from: the variable in memory that it was read from, or the value that it was made from.
    private mtd sourceOf(value: IrValue)->u64
    {
        let base = .baseOf[value]
        if .loads[base] != NoValue
        {
            let inst = ref .code!.code[.loads[base]]
            if .isAddress(inst.a)
            {
                let word = .graph.wordOf(.graph.find(.regionOf[inst.a]), .placeAt(inst.a, inst.imm, 8).first)
                if word != NoValue
                {
                    return wordSource(word)
                }
            }
        }

        return base
    }

    // Returns the parameter that a source always is, or `NoValue`.
    private mtd paramOf(source: u64, depth: u32)->u32
    {
        const MaxDepth = 4_u32
        if source <= Swag.U32.Max
        {
            let value = cast(u32, source)
            for ref place, i in .paramPlace where place.base == value and .writes[value] == 0
            {
                return cast(u32, i)
            }

            return NoValue
        }

        let owner = .ownerOf(cast(u32, source >> 32) - 1)
        if depth > MaxDepth or
           owner == NoValue or
           .graph.regions[owner].flags != .Local or
           not .graph.isOne(owner)
        {
            return NoValue
        }

        let offset = .graph.words[cast(u32, source >> 32) - 1].offset
        var result = NoValue
        for ref store in .stores where .graph.find(store.target.region) == owner and meets(store.target.first, store.target.size, offset, 8)
        {
            let known = store.base != NoValue and store.callee == NoValue ? .paramOf(.sourceOf(store.base), depth + 1) : NoValue
            if known == NoValue or result != NoValue and result != known
            {
                return NoValue
            }

            result = known
        }

        return result
    }

    // Returns the region that has a word.
    private mtd ownerOf(word: u32)->u32
    {
        .readWordOwners()
        return .flow.wordOwner[word]
    }

    private mtd readWordOwners()
    {
        if .flow.wordOwner.count == .graph.words.count
        {
            return
        }

        reset(ref .flow.wordOwner, .graph.words.count, NoValue)
        for ref region, i in .graph.regions where .graph.ups[i] == i
        {
            var at = region.firstWord
            while at != NoValue
            {
                .flow.wordOwner[at] = cast(u32, i)
                at = .graph.words[at].next
            }
        }
    }

    // Returns the type of what an address in a region shows.
    private mtd targetOfWord(word: u32)->TypeId
    {
        .readWordOwners()
        let owner = .flow.wordOwner[word]
        let type  = owner != NoValue ? .typeAt(.graph.regions[owner].type, .graph.words[word].offset, .graph.words[word].size) : 0_u32
        return type != Native.Invalid ? .types.targetOf(type) : 0_u32
    }

    // Returns whether a value of type `target`, at `shift` in one of type `type` that starts at `start`, is what a union of `place` has.
    private mtd isInCase(type: TypeId, start: u64, target: TypeId, shift: u64, place: MemoryPlace)->bool
    {
        let types  = ref .program!.types
        let item   = types.plainOf(type)
        let record = types.get(item)
        if not .types.hasUnion(item)
        {
            return false
        }

        if record.kind == .Array
        {
            // One element stands for each one.
            let width = types.sizeOf(record.element)
            let isAny = shift == AnyOffset or width == 0 or shift < start
            return .isInCase(record.element, 0, target, isAny ? AnyOffset : (shift - start) % width, {region: place.region, first: AnyOffset})
        }

        let layout = types.structOf(item)
        let size   = types.sizeOf(item)
        if record.flags & .Union and layout.tag != Native.Invalid
        {
            let isEnded = place.first == AnyOffset or
                          place.size == WholeSize or
                          place.first <= start and
                          start + size <= place.first + place.size
            let width = types.sizeOf(target)
            let isIn  = shift == AnyOffset ? .types.holds(item, target) : start <= shift and shift + width <= start + size
            if isEnded and isIn and width < size
            {
                return true
            }
        }

        for i in layout.firstField until layout.firstField + layout.fieldCount
        {
            let offset = types.fields[i].offset
            if .isInCase(types.fields[i].type, start + offset, target, shift, place)
            {
                return true
            }
        }

        return false
    }
}
