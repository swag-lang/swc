#global internal
#global namespace Semantic

using Core

// Variables that show only a constant, or nothing, at the time of an event: this one ends nothing of what they show.
//
// A region says all that a variable can show in the function, whenever that is. `text = ""` before `name.clear()` leaves nothing of `name` in
// `text`: the few variables that receive such a value, and another one elsewhere, are followed here, once before the walk of the ended views.
// A bit is set when the variable can show something else than a constant. Another one is set when it can also show something else than a
// variable of the function: the address of a variable stays good when an event ends only what something owns.

private enum FreshKind: u8
{
    Fresh     // The variable receives a constant
    Place     // It receives the address of a variable
    Loose     // It can receive anything
    Copy      // It receives what another one has
}

private struct FreshAct
{
    at:     u32
    kind:   FreshKind
    target: u8
    source: u8
}

// Holds the variables of one function that are followed.
struct MemoryFresh
{
    private
    {
        numberOf:   Array!{u8}           // By bit of the flow, or `NoNumber`, or `OnlyFresh` for a value with one write, by a constant
        holders:    Array!{u32}          // The reverse
        regionOf:   Array!{u32}          // By number: the region of the field, or `NoValue` for a value
        acts:       Array!{FreshAct}     // In the order of the instructions
        actStart:   Array!{u32}          // By block
        entries:    Array!{u64}          // By block
        farEntries: Array!{u64}          // The same for `far`
        waiting:    Array!{u32}
        now:        u64
        far:        u64              // Those of `now` that can show something else than a variable
        next:       u64              // Next act
        partOf:     Array!{u64}      // By region: the variables that it can be, or be a part of, one bit for each followed field
        shown:      u64              // Those that an address leads to through such a region
        found:      Array!{u32}      // Regions that a call found
        ended:      RegionVisits     // Those of the events that were met
        content:    RegionVisits     // Those that only events of a content end
        firstItems: MarkTable        // By region: the call that makes the first object of a local list
        knownItems: RegionVisits   // The regions already considered for `firstItems`
    }
}

private const NoNumber  = 0xFF_u8
private const OnlyFresh = 0xFE_u8
private const MaxFresh  = 64_u64

impl MemoryFresh
{
    private mtd add(holder: u64, region: u32)
        where ends .holders
        where ends .regionOf
    {
        if .numberOf[holder] == NoNumber and .holders.count < MaxFresh
        {
            .numberOf[holder] = cast(u8, .holders.count)
            .holders.add(cast(u32, holder))
            .regionOf.add(region)
        }
    }

    // Returns whether a holder shows a constant, or nothing.
    mtd const isFresh(holder: u64)->bool => .isApart(holder, .now)

    // Returns whether a holder shows a constant, a variable of the function, or nothing.
    mtd const isPlaced(holder: u64)->bool => .isApart(holder, .far)

    // Returns whether a holder is known, and not among those of `others`, one bit for each number.
    private mtd const isApart(holder, others: u64)->bool
    {
        if holder >= .numberOf.count or .numberOf[holder] == NoNumber
        {
            return false
        }

        return .numberOf[holder] == OnlyFresh or others >> .numberOf[holder] & 1 == 0
    }

    private mtd apply(act: *const FreshAct)
    {
        let bit = 1_u64 << act.target
        switch act.kind
        {
        case .Fresh:
            .now &= ~bit
            .far &= ~bit

        case .Place:
            .now |= bit
            .far &= ~bit

        case .Loose:
            .now |= bit
            .far |= bit

        case .Copy:
            .now = .now >> act.source & 1 != 0 ? .now | bit : .now & ~bit
            .far = .far >> act.source & 1 != 0 ? .far | bit : .far & ~bit
        }
    }

    // Goes to the start of a block.
    mtd enter(block: u64)
    {
        if not .holders.isEmpty()
        {
            .now  = .entries[block]
            .far  = .farEntries[block]
            .next = .actStart[block]
        }
    }

    // Goes past an instruction.
    mtd pass(at: u32)
    {
        while .next < .acts.count and .acts[.next].at <= at
        {
            .apply(ref .acts[.next])
            .next += 1
        }
    }
}

impl MemoryChecker
{
    // Finds the variables that receive a constant, and what they can show at the start of each block.
    private mtd readFresh()
    {
        let code  = unwrap .code
        let fresh = ref .flow.fresh
        fresh.holders.clear()
        fresh.regionOf.clear()
        fresh.acts.clear()
        fresh.firstItems.clear()
        fresh.now = 0
        fresh.far = 0
        .findContents()
        reset(ref fresh.numberOf, .flow.firstMove, NoNumber)
        .graph.steps += code.code.count / 4
        for i in code.code.count
        {
            .readFreshAt(cast(u32, i), false)
        }

        .followMade()
        if fresh.holders.isEmpty()
        {
            return
        }

        .followFound()
        fresh.actStart.clear()
        for ref block in code.blocks
        {
            fresh.actStart.add(cast(u32, fresh.acts.count))
            for i in block.first until block.first + block.count
            {
                .readFreshAt(i, true)
            }
        }

        fresh.actStart.add(cast(u32, fresh.acts.count))
        .graph.steps += fresh.acts.count
        .followFresh()
    }

    // Returns whether an event ends what a place owns, and never the place itself.
    private mtd const endsContent(event: *const MemoryEvent)->bool
    {
        return event.kind == .Ends and
               not event.isStorage and
               not event.isDeleted and
               not event.isCase and
               event.released == Native.Invalid
    }

    // Finds the regions where the address of a variable can be told from the content that ends.
    private mtd findContents()
    {
        let fresh = ref .flow.fresh
        fresh.content.start(.graph.regions.count)
        for ref event in .events where .endsContent(event)
        {
            for region in .endedBy(event)
            {
                discard fresh.content.add(region)
            }
        }
    }

    // Follows the fields that an event would end, in the objects that only the function has: they show nothing until something is put there.
    private mtd followMade()
    {
        let fresh = ref .flow.fresh
        fresh.ended.start(.graph.regions.count)
        var isCheckingItems: bool
        for ref event in .events
        {
            for region in .endedBy(event) where fresh.ended.add(region)
            {
                for h in .flow.holderStart[region] until .flow.holderStart[region + 1]
                {
                    let holder = .flow.holders[h]
                    if holder < .flow.firstWord or fresh.numberOf[holder] != NoNumber
                    {
                        continue
                    }

                    let owner = .ownerOf(cast(u32, holder - .flow.firstWord))
                    .graph.steps += 1
                    if owner != NoValue and (.isOnlyMade(owner) or .isResultAlone(owner))
                    {
                        fresh.add(holder, owner)
                    }
                    else if owner != NoValue and .graph.regions[owner].isMade and .signatures!.structs.hasLists and .isItem(owner)
                    {
                        if not isCheckingItems
                        {
                            fresh.knownItems.start(.graph.regions.count)
                            isCheckingItems = true
                        }

                        if fresh.knownItems.add(owner)
                        {
                            let birth = .firstLocalItem(owner)
                            if birth != NoValue
                            {
                                fresh.firstItems.set(owner, birth)
                            }
                        }
                    }
                }
            }
        }
    }

    // A summary of an empty local list can include the object it will receive later.
    private mtd const hasNoItemYet(at: u32, holder: u64)->bool
    {
        if holder < .flow.firstWord or .flow.fresh.firstItems.count == 0
        {
            return false
        }

        let birth = .flow.fresh.firstItems.find(.flow.wordOwner[holder - .flow.firstWord])
        return birth != Swag.U64.Max and at < birth
    }

    // Returns whether a region is only the place of the result: it shows nothing on a way that fails, or before the function gives it something.
    private mtd const isResultAlone(region: u32)->bool
    {
        let item = ref .graph.regions[region]
        return item.flags == .Result and not item.isMixed and not item.isLost and not item.isLoose
    }

    // Returns whether all the objects that a region stands for were made by the function, or are storage of its variables, and nothing of its
    // caller shows one.
    private mtd isOnlyMade(region: u32)->bool
    {
        let item = ref .graph.regions[region]
        if item.flags != .Zero or
           item.isMixed or
           item.isLost or
           item.isLoose or
           item.firstAlias != NoValue
        {
            return false
        }

        if not .hasRoots
        {
            .readRoots()
        }

        return .rootsOf[2 * region] != 0 and
               (.rootsOf[2 * region] | .rootsOf[2 * region + 1]) & ~(MadeBit | OwnBit) == 0
    }

    // Returns the followed fields of the objects that the function made, one bit for each.
    private mtd const fieldsOfMade()->u64
    {
        var result: u64
        for region, i in .flow.fresh.regionOf where region != NoValue and .graph.regions[region].flags == .Zero
        {
            result |= 1_u64 << i
        }

        return result
    }

    // Returns whether the object that a call gives shows nothing that the caller knows.
    private mtd givesEmpty(callee: u32)->bool
    {
        let signature = callee != NoValue ? .signatures!.of(callee) : null
        if signature == null or signature.needsResult or signature.isInferred and not signature.isFound
        {
            return false
        }

        for ref clause in signature.clauses where clause.kind == .Result and clause.placeCount != 0
        {
            return false
        }

        for ref fact in signature.found where fact.kind == .Result
        {
            return false
        }

        return signature.hasResult or signature.isInferred or signature.result == 0
    }

    private mtd followFresh()
    {
        let code  = unwrap .code
        let fresh = ref .flow.fresh
        reset(ref fresh.entries, code.blocks.count, 0_u64)
        reset(ref fresh.farEntries, code.blocks.count, 0_u64)
        for holder, i in fresh.holders
        {
            // What a function receives can show anything.
            let region  = fresh.regionOf[i]
            let isLocal = region == NoValue ? holder >= code.paramCount : not (.graph.regions[region].flags & ~(RegionFlags.Local | .Result))
            fresh.entries[0] |= isLocal ? 0_u64 : 1_u64 << i
        }

        fresh.farEntries[0] = fresh.entries[0]

        fresh.waiting.clear()
        for b in reversed(code.blocks.count)
        {
            fresh.waiting.add(cast(u32, b))
        }

        while not fresh.waiting.isEmpty() and not .graph.isOver()
        {
            let b     = fresh.waiting.popBack()
            let block = ref code.blocks[b]
            if block.count == 0
            {
                continue
            }

            fresh.now = fresh.entries[b]
            fresh.far = fresh.farEntries[b]
            for i in fresh.actStart[b] until fresh.actStart[b + 1]
            {
                fresh.apply(ref fresh.acts[i])
            }

            .graph.steps += 1 + (fresh.actStart[b + 1] - fresh.actStart[b]) / 4
            for goal in successorsOf(code.lastOf(block))
            {
                if (fresh.now & ~fresh.entries[goal]) | (fresh.far & ~fresh.farEntries[goal])
                {
                    fresh.entries[goal]    |= fresh.now
                    fresh.farEntries[goal] |= fresh.far
                    fresh.waiting.add(goal)
                }
            }
        }
    }

    // Reads what an instruction gives to the variables: first which ones can receive a constant, then what each one receives.
    private mtd readFreshAt(at: u32, isActing: bool)
    {
        let code = unwrap .code
        let inst = ref code.code[at]
        switch inst.op
        {
        case .Const:
            .giveValue(at, inst.dst, .Fresh, 0, isActing)

        case .GlobalAddress:
            .giveValue(at, inst.dst, inst.detail == 1 or .signatures!.globalAt(inst.imm) == null ? .Fresh : .Loose, 0, isActing)

        case .Copy:
            .giveValue(at, inst.dst, .Copy, inst.a, isActing)

        case .Load:
            let word = inst.type == .I64 ? .soleWord(inst.a, inst.imm) : NoValue
            .giveValue(at, inst.dst, word != NoValue ? .Copy : .Loose, word != NoValue ? .flow.firstWord + word : 0, isActing)

        case .Store:
            .giveWords(at, inst.a, inst.imm, cast(u64, widthOf(inst.type)), inst.type == .I64 ? inst.b : NoValue, NoValue, isActing)

        case .AtomicStore, .AtomicExchange, .AtomicCompare:
            .giveWords(at, inst.a, 0, 8, NoValue, NoValue, isActing)
            if inst.dst != NoValue
            {
                .giveValue(at, inst.dst, .Loose, 0, isActing)
            }

        case .MemZero:
            .zeroWords(at, inst.a, inst.imm, isActing)

        case .MemCopy:
            .giveWords(at, inst.a, 0, inst.imm, NoValue, inst.b, isActing)

        case .Call, .CallHost, .CallIndirect:
            if isActing
            {
                .loosenCall(at, inst)
            }

            if inst.dst != NoValue
            {
                .giveValue(at, inst.dst, .Loose, 0, isActing)
                if isActing and .isAddress(inst.dst) and not .givesEmpty(.callees[at])
                {
                    // It can lead to other new objects, which have views too.
                    .loosen(at, .fieldsOfMade())
                }
            }

        default:
            if inst.dst != NoValue and inst.op != .Branch
            {
                .giveValue(at, inst.dst, .Loose, 0, isActing)
            }
        }
    }

    // Tells what a value, or a field, receives.
    private mtd giveValue(at: u32, target: u64, kind: FreshKind, source: u64, isActing: bool, region = NoValue)
    {
        let fresh = ref .flow.fresh
        let from  = kind == .Copy ? fresh.numberOf[source] : NoNumber

        // The address of a variable, or of a part of it, which has one write.
        let isPlace = kind == .Copy and
                      from == NoNumber and
                      source < .flow.firstWord and
                      .flow.isPlace[.baseOf[source]]
        if not isActing
        {
            if region == NoValue and .writes[target] == 1 and (kind == .Fresh or from == OnlyFresh)
            {
                fresh.numberOf[target] = OnlyFresh
            }
            else if (kind == .Fresh or from != NoNumber or isPlace and (region != NoValue or .writes[target] != 1) and fresh.content.contains(.shownBy(target))) and
                    (region != NoValue or .regionOf[target] != NoValue)
            {
                fresh.add(target, region)
            }
        }
        else if fresh.numberOf[target] < MaxFresh
        {
            let act = kind != .Copy or from < MaxFresh ? kind : from == OnlyFresh ? FreshKind.Fresh : isPlace ? FreshKind.Place : FreshKind.Loose
            fresh.acts.add({at, act, fresh.numberOf[target], from})
        }
    }

    // Returns the region that the address in a holder leads to.
    private mtd shownBy(holder: u64)->u32
    {
        return .graph.find(holder < .flow.firstWord ? .regionOf[holder] : .graph.words[holder - .flow.firstWord].target)
    }

    // Returns the only field that is at a place of a variable, or `NoValue`.
    private mtd soleWord(address: IrValue, offset: u64)->u32
    {
        if not .isAddress(address)
        {
            return NoValue
        }

        let region = .graph.find(.regionOf[address])
        let first  = .placeAt(address, offset, 8).first
        let word   = first != AnyOffset and .graph.isOne(region) and not .isShared(region, first, 8) ? .graph.wordOf(region, first) : NoValue
        return word != NoValue and .graph.words[word].offset == first and .isFollowed(word) ? word : NoValue
    }

    private mtd const isFollowed(word: u32)->bool => .graph.words[word].use != .Owned and .graph.words[word].use != .None

    // Tells what a store or a copy gives to the fields at a place: `value`, or what is at `source`.
    private mtd giveWords(at: u32, address: IrValue, offset, size: u64, value, source: IrValue, isActing: bool)
    {
        if not .isAddress(address)
        {
            return
        }

        let region  = .graph.find(.regionOf[address])
        let place   = .placeAt(address, offset, size)
        let first   = place.first
        let isExact = first != AnyOffset and .graph.isOne(region) and not .isShared(region, first, size)
        let isWhole = .isWholeVariable(region, first, place.size)
        for word in .graph.wordsOf(region)
        {
            let item = .graph.words[word]
            if not .isFollowed(word) or not meets(item.offset, 8, first, place.size)
            {
                continue
            }

            // Several places have one field: what one of them receives is not what the others have.
            var kind = FreshKind.Loose
            var from = 0_u64
            if isExact and item.offset != AnyOffset
            {
                if value != NoValue and item.offset == first
                {
                    kind = .isAddress(value) ? .Copy : .writes[value] == 1 ? .Fresh : .Loose
                    from = value
                }
                else if source != NoValue and .flow.fresh.numberOf[source] == OnlyFresh
                {
                    // A constant shows only other ones.
                    kind = .Fresh
                }
                else if source != NoValue and .isAddress(source)
                {
                    let held = .soleWord(source, item.offset - first)
                    if held != NoValue
                    {
                        kind = .Copy
                        from = .flow.firstWord + held
                    }
                }
            }

            else if isWhole and source != NoValue and .flow.fresh.numberOf[source] == OnlyFresh
            {
                // The constant is in each element, also in those that no number tells apart.
                kind = .Fresh
            }

            .giveValue(at, .flow.firstWord + word, kind, from, isActing, region)
        }

        if isActing
        {
            .loosen(at, .variablesOf(region))
        }
    }

    // Finds the followed fields of the variables that each region can be, or be a part of: what is written in the region is written there.
    private mtd followFound()
    {
        let fresh = ref .flow.fresh
        reset(ref fresh.partOf, .graph.regions.count, 0_u64)
        fresh.found.clear()
        fresh.shown = 0
        for i in .graph.regions.count where .graph.ups[i] == i and .graph.regions[i].isLoose
        {
            fresh.found.add(cast(u32, i))
        }

        .graph.steps += .graph.regions.count / 4
        for region, i in fresh.regionOf where region != NoValue
        {
            fresh.partOf[region] |= 1_u64 << i
        }

        // Until no region receives a field from those that it can be.
        var isChanged = not fresh.found.isEmpty()
        while isChanged and not .graph.isOver()
        {
            isChanged = false
            for i in reversed(fresh.found.count)
            {
                let region = fresh.found[i]
                var fields = fresh.partOf[region]
                for next in .graph.linksOf(region)
                {
                    let link = .graph.links[next]
                    fields       |= link.kind != .Shown ? fresh.partOf[.graph.find(link.region)] : 0_u64
                    .graph.steps += 1
                }

                isChanged = isChanged or fields != fresh.partOf[region]
                fresh.partOf[region] = fields
            }
        }

        for region in fresh.found where .isShownElsewhere(region)
        {
            fresh.shown |= fresh.partOf[region]
        }
    }

    // Returns the followed fields of the other variables that a region can be, or be a part of.
    private mtd const variablesOf(region: u32)->u64 => .graph.regions[region].isLoose ? .flow.fresh.partOf[region] : 0_u64

    // Tells that some of the followed fields can now show anything.
    private mtd loosen(at: u32, fields: u64)
    {
        var bits = fields
        while bits != 0
        {
            .flow.fresh.acts.add({at, .Loose, cast(u8, Swag.trailingZeros(bits)), NoNumber})
            bits &= bits - #wrap 1
        }
    }

    private mtd zeroWords(at: u32, address: IrValue, size: u64, isActing: bool)
    {
        if not .isAddress(address)
        {
            return
        }

        let region = .graph.find(.regionOf[address])
        let first  = .shiftOf[address]
        let isWhole = .isWholeVariable(region, first, size)
        for word in .graph.wordsFrom(.graph.isOne(region) and first != AnyOffset and not .isShared(region, first, size) ? .graph.regions[region].firstWord : NoValue)
        {
            let item = .graph.words[word]
            if .isFollowed(word) and
               (isWhole or item.offset != AnyOffset and first <= item.offset and item.offset < first + #wrap size)
            {
                .giveValue(at, .flow.firstWord + word, .Fresh, 0, isActing, region)
            }
        }
    }

    // A call can write in the variables that it receives, and in those that something else shows.
    private mtd loosenCall(at: u32, inst: *const IrInst)
    {
        let fresh     = ref .flow.fresh
        let givesView = .canGiveView(at)
        var passed    = fresh.shown
        for value in .code!.argumentsOf(inst) where .isAddress(value)
        {
            passed |= .variablesOf(.graph.find(.regionOf[value]))
        }

        for region, i in fresh.regionOf where region != NoValue
        {
            if not givesView and not .canGiveOwnView(.callees[at], region)
            {
                continue
            }

            let flags   = .graph.regions[region].flags
            var isShown = flags != .Local and flags != .Result or .isShownElsewhere(region) or (passed & 1_u64 << i) != 0
            for value in .code.argumentsOf(inst) where not isShown and .isAddress(value)
            {
                isShown = .graph.find(.regionOf[value]) == region
            }

            if isShown
            {
                fresh.acts.add({at, .Loose, cast(u8, i), NoNumber})
            }
        }
    }

    // Returns whether a call can leave a view in what it reaches: its signature says so, or it runs code that no signature tells.
    private mtd canGiveView(at: u32)->bool
    {
        let callee    = .callees[at]
        let signature = callee != NoValue ? .signatures!.of(callee) : null
        if signature == null or signature.isInferred and not signature.isFound or signature.blockViews != 0
        {
            return true
        }

        // A list of numbers keeps no view, whatever the clause of its type says for all types.
        let info = ref .program!.functions[callee]
        var keeps: bool
        for ref clause in signature.clauses where clause.kind == .Keeps
        {
            let subject = placeOf(.program, info, ref clause.subject)
            keeps = keeps or not .isViewless(ref subject, info)
        }

        for ref fact in signature.found where fact.kind == .Keeps
        {
            keeps = true
        }

        if keeps and not .keepsConstants(at)
        {
            return true
        }

        // A result in memory comes there as an argument does.
        if returnsInMemory(.program, info.returnType) and .types.hasView(info.returnType)
        {
            return true
        }

        for ref param in .program.paramsOf(info)
        {
            if .types.isOpaque(param.type) or .runsCode(param.type) or (param.isMove or param.isForward) and .types.hasView(param.type)
            {
                return true
            }
        }

        return false
    }

    // Returns whether all that a call keeps here are constants, which no event ends: the fields that only receive one stay as they were.
    private mtd keepsConstants(at: u32)->bool
    {
        var result: bool
        for ref store in .stores where store.at == at
        {
            if store.source == NoValue or not .graph.isFixed(store.source)
            {
                return false
            }

            result = true
        }

        // A list that owns its objects and a closure receive theirs in another way.
        for ref item in .items where item.at == at
        {
            return false
        }

        for ref kept in .kept where kept.at == at
        {
            return false
        }

        return result
    }

    // Returns whether a call can give an object a view of itself, which no signature says: it is a fact of the type.
    private mtd canGiveOwnView(callee, region: u32)->bool
    {
        if not .canHaveOwnViews(region)
        {
            return false
        }

        let isKnown = .listTypes(region)
        let info    = ref .program!.functions[callee]
        for ref param in .program.paramsOf(info)
        {
            let target = .types.targetOf(param.type)
            if .types.isOpaque(target)
            {
                continue
            }

            if not isKnown
            {
                return true
            }

            for type in .heldTypes where .types.holds(target, type)
            {
                return true
            }
        }

        return .graph.regions[region].flags & .Global != .Zero
    }

    // Returns whether the address of a variable is in another one, where a call can find it.
    private mtd const isShownElsewhere(region: u32)->bool
    {
        for link in .graph.linksOf(region)
        {
            let item = .graph.links[link]
            if item.kind == .Shown or item.kind == .Same
            {
                return true
            }
        }

        return false
    }
}
