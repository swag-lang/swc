#global internal
#global namespace Semantic

using Core, Swag

// The second walk: which addresses are still good, and which values went elsewhere, at each instruction.
//
// Every address of the code has a bit, then every address in a region, then every value that moves. A bit is set once the
// address was perhaps ended. Reading it is an error, so what is copied from it starts again as a good one: each bit is alone,
// and what a block does to all of them is known by reading it once.

// Holds what the second walk needs, and reuses its memory.
struct MemoryFlow
{
    count:       u64             // Bits of a state
    firstWord:   u64             // Bit of the first address in a region
    firstMove:   u64             // Bit of the first value that moves
    firstStale:  u64             // Bit of the first place that a relocation left with bytes
    width:       u64             // 64 bit words of a state
    holderStart: Array!{u32}     // By region
    holders:     Array!{u32}     // Bits of the addresses that lead to each region
    eventStart:  Array!{u32}     // By instruction
    eventOrder:  Array!{u32}
    isPlace:     Array!{bool}     // By value: the address of a variable of the function, which is not a view
    isOuter:     Array!{bool}     // By value that moves: its place belongs to the caller
    isKeptOuter: Array!{bool}     // The same, by place that a relocation left with bytes
    isLeft:      Array!{bool}     // The same: nothing is lost with it, and its place is perhaps another element of the same block
    moveAt:      Array!{u32}
    entries:     Array!{u64}     // By block, what is ended at its start
    ends:        Array!{u64}     // By block, what it ends
    keeps:       Array!{u64}     // By block, what it leaves as it was
    low:         Array!{u64}
    high:        Array!{u64}
    told:        Array!{bool}     // By bit: a read was already reported
    seen:        Array!{u32}
    readParts:   MarkTable
    known:       RegionVisits     // The same regions
    linked:      RegionVisits     // Regions whose holders this call read
    reached:     Array!{u64}      // By argument of a call, one state: the bits of all that it leads to
    reachedOf:   MarkTable        // By region and place: its state in `reached`
    gathered:    u64              // The state that a walk fills in place of reading, or `Swag.U64.Max`
    isActive:    Array!{bool}     // By block: something ends or moves in it
    waiting:     Array!{u32}
    flags:       MemoryFlags
    fresh:       MemoryFresh
    turns:       MemoryTurns
    lastWrite:   Array!{u32}     // By value: the last instruction that writes it, once an object that the function made ends something
    isWaiting:   Array!{bool}
    isAfter:     Array!{bool}     // By block: the code can reach it after one where something ends or moves
    indexed:     RegionVisits     // The regions of blocks whose elements are not told apart
    next:        Array!{u32}
    inner:       Array!{u32}     // Bits of the addresses of the values of a case that each event ends
    wordOwner:   Array!{u32}     // By word: the region that has it, once something asks
    owned:       RegionVisits     // The regions that something owns
    gone:        RegionVisits     // Those of the objects that the event at hand ends
    outlined:    MarkTable       // The same as `told`, for the words that a region has in its outline
}

impl MemoryFlow
{
    private mtd set(bit: u64)
    {
        .low[bit / 64]  |= 1_u64 << (bit % 64)
        .high[bit / 64] |= 1_u64 << (bit % 64)
    }

    private mtd clear(bit: u64)
    {
        .low[bit / 64]  &= ~(1_u64 << (bit % 64))
        .high[bit / 64] &= ~(1_u64 << (bit % 64))
    }

    // Makes an address in a region good again.
    mtd renewWord(word: u32) => .clear(.firstWord + word)

    // Returns whether a mistake about a holder is a new one: the first read is where it must be corrected.
    mtd isNew(bit: u64)->bool
    {
        let result = not .told[bit]
        .told[bit] = true
        return result
    }

    // Returns the same for a word of `region`, whose outline has the words of others too.
    private mtd isNewIn(region: u32, bit: u64)->bool
    {
        let key    = cast(u64, region) << 32 | bit
        let result = not .outlined.contains(key)
        .outlined.set(key, 1)
        return result
    }

    mtd const isSet(bit: u64)->bool => .low[bit / 64] & 1_u64 << (bit % 64) != 0
}

impl MemoryChecker
{
    // Finds the reads of what was ended or moved.
    private mtd followViews()
    {
        if .events.isEmpty()
        {
            return
        }

        let code = unwrap .code
        .startFlow()
        .findOwnViews()
        if not .findActive()
        {
            return
        }

        let blocks = code.blocks.count
        let width  = .flow.width
        .graph.steps += blocks * width + .flow.flags.read(code, ref .writes)
        if .graph.isOver()
        {
            return
        }

        .findAfter()
        .readFresh()
        reset(ref .flow.entries, blocks * width, 0_u64)
        reset(ref .flow.ends, blocks * width, 0_u64)
        reset(ref .flow.keeps, blocks * width, 0_u64)
        for ref block, b in code.blocks where .flow.isActive[b] or .flow.isAfter[b]
        {
            reset(ref .flow.low, width, 0_u64)
            reset(ref .flow.high, width, Swag.U64.Max)
            for i in .startBlock(b, .flow.isAfter[b]) until block.first + block.count
            {
                .follow(i, false)
            }

            for k in width
            {
                .flow.ends[b * width + k]  = .flow.low[k]
                .flow.keeps[b * width + k] = .flow.high[k]
            }
        }

        // A block goes again to the ones after it only when it has more to say.
        .flow.waiting.clear()
        reset(ref .flow.isWaiting, blocks, false)
        for b in reversed(blocks) where .flow.isActive[b]
        {
            .flow.isWaiting[b] = true
            .flow.waiting.add(cast(u32, b))
        }

        while not .flow.waiting.isEmpty() and not .graph.isOver()
        {
            let b = .flow.waiting.popBack()
            .flow.isWaiting[b] = false
            .graph.steps       += width / 4
            let last = code.blocks[b].first + code.blocks[b].count - 1
            let next = successorsOf(ref code.code[last])
            let dead = .flow.flags.deadSide(b)
            for goal in [dead == 1 or .isNever(last) ? NoValue : next.first, dead == 2 ? NoValue : next.second] where goal != NoValue
            {
                var isMore: bool
                for k in width
                {
                    let out   = .flow.ends[b * width + k] | .flow.entries[b * width + k] & .flow.keeps[b * width + k]
                    let known = .flow.entries[goal * width + k]
                    if out & ~known
                    {
                        .flow.entries[goal * width + k] = known | out
                        isMore = true
                    }
                }

                if isMore and not .flow.isWaiting[goal]
                {
                    .flow.isWaiting[goal] = true
                    .flow.waiting.add(goal)
                }
            }
        }

        for ref block, b in code.blocks
        {
            var hasEnded: bool
            for k in width
            {
                .flow.low[k] = .flow.entries[b * width + k]
                hasEnded     = hasEnded or .flow.low[k] != 0
            }

            if not hasEnded and not .flow.isActive[b]
            {
                continue
            }

            for i in .startBlock(b, hasEnded) until block.first + block.count
            {
                .follow(i, true)
            }
        }
    }

    // Finds the blocks that the code can reach after one where something ends or moves. In the others, everything is good at the start.
    private mtd findAfter()
    {
        let code = unwrap .code
        reset(ref .flow.isAfter, code.blocks.count, false)
        .flow.waiting.clear()
        for b in code.blocks.count where .flow.isActive[b]
        {
            .flow.waiting.add(cast(u32, b))
        }

        while not .flow.waiting.isEmpty()
        {
            let block = ref code.blocks[.flow.waiting.popBack()]
            let next  = successorsOf(ref code.code[block.first + block.count - 1])
            for goal in [next.first, next.second] where goal != NoValue and not .flow.isAfter[goal]
            {
                .flow.isAfter[goal] = true
                .flow.waiting.add(goal)
            }
        }
    }

    // Gets ready to follow a block. Returns its first instruction, or the first one where something ends or moves when nothing did before.
    private mtd startBlock(index: u64, hasEnded: bool)->u32
    {
        .flow.fresh.enter(index)
        let block = ref .code!.blocks[index]
        if hasEnded
        {
            return block.first
        }

        var result = block.first
        while result < block.first + block.count and .flow.eventStart[result] == .flow.eventStart[result + 1]
        {
            result += 1
        }

        for at in .moveAts where block.first <= at and at < result
        {
            result = at
        }

        for at in .staleAts where block.first <= at and at < result
        {
            result = at
        }

        if result > block.first
        {
            .flow.fresh.pass(result - 1)
        }

        return result
    }

    // Finds the blocks where something ends or moves. Returns false when there is none: every read is then a good one.
    private mtd findActive()->bool
    {
        let code = unwrap .code
        var result: bool
        .flow.isActive.clear()
        for ref block in code.blocks
        {
            var isActive: bool
            for k in .flow.eventStart[block.first] until .flow.eventStart[block.first + block.count]
            {
                let event = ref .events[.flow.eventOrder[k]]
                isActive = isActive or event.kind == .Moves or .hasHolder(event)
            }

            for at in .moveAts
            {
                isActive = isActive or block.first <= at and at < block.first + block.count
            }

            for at in .staleAts
            {
                isActive = isActive or block.first <= at and at < block.first + block.count
            }

            .flow.isActive.add(isActive)
            result = result or isActive
        }

        return result
    }

    // Returns whether an address leads to something that an event ends.
    private mtd const hasHolder(event: *const MemoryEvent)->bool
    {
        if event.innerCount != 0
        {
            return true
        }

        for region in .endedBy(event)
        {
            for h in .flow.holderStart[region] until .flow.holderStart[region + 1]
            {
                if .isEndedWith(event, .flow.holders[h])
                {
                    return true
                }
            }
        }

        return false
    }

    // Returns whether an event ends what a holder of the region leads to. The address of a variable stays good.
    private mtd const isEndedWith(event: *const MemoryEvent, holder: u32)->bool
    {
        if holder >= .flow.firstWord
        {
            return true
        }

        let base = .baseOf[holder]
        return not .flow.isPlace[base] and (event.isDeleted or base != event.place.base or event.place.base == NoValue)
    }

    // Returns whether a branch never goes to its first block: an assignment compares two places that are not the same.
    private mtd isNever(index: u32)->bool
    {
        let block = ref .code!.code
        let inst  = ref block[index]
        if inst.op != .Branch or inst.a == inst.b or .writes[inst.dst] != 1
        {
            return false
        }

        if index == 0 or block[index - 1].op != .Eq or block[index - 1].dst != inst.dst
        {
            return false
        }

        let test = ref block[index - 1]
        if not .isAddress(test.a) or not .isAddress(test.b)
        {
            return false
        }

        let left  = .graph.find(.regionOf[test.a])
        let right = .graph.find(.regionOf[test.b])
        if left != right
        {
            return .isAlone(left) and .isAlone(right) or .isOwnVariable(left) or .isOwnVariable(right)
        }

        // Two elements at different constant places after one address are two.
        let base = .baseOf[test.a]
        return base == .baseOf[test.b] and
               .writes[base] <= 1 and
               .shiftOf[test.a] != AnyOffset and
               .shiftOf[test.b] != AnyOffset and
               .shiftOf[test.a] != .shiftOf[test.b]
    }

    // Returns whether a region is one variable of the function, which no other region has a part of.
    private mtd isOwnVariable(region: u32)->bool => .graph.regions[region].flags == .Local and .isAlone(region)

    private mtd startFlow()
    {
        let code   = unwrap .code
        let flow   = ref .flow
        let values = code.values.count
        flow.firstWord = values
        flow.firstMove = values + .graph.words.count
        flow.firstStale = flow.firstMove + .moved.count
        flow.count     = flow.firstStale + .stales.count
        flow.width     = (flow.count + 63) / 64
        reset(ref flow.told, flow.count, false)
        flow.outlined.clear()
        flow.reached.clear()
        flow.reachedOf.clear()
        flow.gathered = Swag.U64.Max
        reset(ref flow.isPlace, values, false)
        for ref inst in code.code where (inst.op == .SlotAddress or inst.op == .GlobalAddress) and
                                        .writes[inst.dst] == 1 and
                                        .typeOf[inst.dst] == Native.Invalid
        {
            flow.isPlace[inst.dst] = true
        }

        reset(ref flow.holderStart, .graph.regions.count + 1, 0_u32)
        for v in values where .regionOf[v] != NoValue
        {
            .regionOf[v] = .graph.find(.regionOf[v])
            flow.holderStart[.regionOf[v] + 1] += 1
        }

        for ref word in .graph.words where word.use != .Owned and word.use != .None
        {
            flow.holderStart[.graph.find(word.target) + 1] += 1
        }

        for i in .graph.regions.count
        {
            flow.holderStart[i + 1] += flow.holderStart[i]
        }

        flow.next = flow.holderStart.toSlice()
        flow.holders.resize(flow.holderStart[.graph.regions.count])
        for v in values where .regionOf[v] != NoValue
        {
            let region = .regionOf[v]
            flow.holders[flow.next[region]] = cast(u32, v)
            flow.next[region] += 1
        }

        for ref word, w in .graph.words where word.use != .Owned and word.use != .None
        {
            let region = .graph.find(word.target)
            flow.holders[flow.next[region]] = cast(u32, flow.firstWord + w)
            flow.next[region] += 1
        }

        reset(ref flow.eventStart, code.code.count + 2, 0_u32)
        for ref event in .events
        {
            flow.eventStart[event.at + 1] += 1
        }

        for i in code.code.count + 1
        {
            flow.eventStart[i + 1] += flow.eventStart[i]
        }

        flow.next = flow.eventStart.toSlice()
        flow.eventOrder.resize(.events.count)
        for ref event, i in .events
        {
            flow.eventOrder[flow.next[event.at]] = cast(u32, i)
            flow.next[event.at] += 1
        }

        flow.owned.start(.graph.regions.count)
        for ref word in .graph.words where word.use == .Owned
        {
            discard flow.owned.add(.graph.find(word.target))
        }

        flow.indexed.start(.graph.regions.count)
        for value in .indexed
        {
            discard flow.indexed.add(.graph.find(.regionOf[value]))
        }

        // So are the ones where an element has a constant place after the first one.
        for ref inst in code.code where (inst.op == .Load or inst.op == .Store) and .isAddress(inst.a)
        {
            let region = .graph.find(.regionOf[inst.a])
            let first  = .shiftAt(inst.a, inst.imm)
            if first != .foldedAt(region, first, 1)
            {
                discard flow.indexed.add(region)
            }
        }

        .findCases()
        .readTurns()
        .readNewEnds()
        .keepNewObjects()
        flow.isOuter.clear()
        flow.isLeft.clear()
        for i in .moved.count
        {
            let place = .moved[i]
            .climb(place.region, place.first, place.size, [])
            var isOuter: bool
            for root in .climbed where root.flags & .Param and not (root.flags & .Given) or root.flags == .Global
            {
                isOuter = true
            }

            flow.isOuter.add(isOuter and not .movedPlain[i])
            flow.isLeft.add(.movedPlain[i] and not .isExact(ref place))
        }

        flow.isKeptOuter.clear()
        for i in .stales.count
        {
            let place = .stales[i]
            .climb(place.region, place.first, place.size, [])
            var isOuter: bool
            for root in .climbed where root.flags & .Param and not (root.flags & .Given) or root.flags == .Global
            {
                isOuter = true
            }

            flow.isKeptOuter.add(isOuter)
        }
    }

    // A release of a place that a relocation left with bytes releases what another value owns now.
    private mtd checkReleases(at: u32)
    {
        for k in .flow.eventStart[at] until .flow.eventStart[at + 1]
        {
            .checkRelease(at, ref .events[.flow.eventOrder[k]])
        }
    }

    private mtd checkRelease(at: u32, event: *const MemoryEvent)
    {
        for ref place, i in .stales where .flow.isSet(.flow.firstStale + i) and .releases(event, place)
        {
            if not .flow.isNew(.flow.firstStale + i)
            {
                continue
            }

            let name = place.base != NoValue ? .nameOf[place.base] : 0_u32
            if name != 0
            {
                .reportAt(.StrictErrMovedValue, .placeOfRead(at, 0), {"arg", String.from(.program!.names.get(name))})
            }
            else
            {
                .reportAt(.StrictErrMovedValue, .placeOfRead(at, 0))
            }

            .flow.clear(.flow.firstStale + i)
        }
    }

    // Returns whether an event releases what a place has. A move takes it elsewhere, and releases nothing.
    private mtd const releases(event: *const MemoryEvent, place: *const MemoryPlace)->bool
    {
        if event.kind == .Moves
        {
            return false
        }

        let region = .graph.find(place.region)
        if event.place.region != NoValue and
           .graph.find(event.place.region) == region and
           meets(event.place.first, event.place.size, place.first, place.size)
        {
            return true
        }

        return (event.kind == .Drops or event.drops != Native.Invalid or event.isDeleted) and
               Slice.contains(.endedBy(event), region)
    }

    // Returns whether a place is one part of one variable, and not one element among those of a block.
    private mtd isExact(place: *const MemoryPlace)->bool
    {
        let region = .graph.find(place.region)
        return place.first != AnyOffset and
               .graph.isOne(region) and
               not .flow.indexed.contains(region) and
               not .isShared(region, place.first, place.size)
    }

    // Returns whether a region is one place only, so that writing it replaces what was there.
    private mtd isAlone(region: u32)->bool => .graph.isOne(region) and not .flow.indexed.contains(region)

    private mtd applyEvents(at: u32, isEntry: bool)
    {
        for k in .flow.eventStart[at] until .flow.eventStart[at + 1]
        {
            let event = ref .events[.flow.eventOrder[k]]
            if event.isEntry != isEntry
            {
                continue
            }

            let endsContent = .endsContent(event)
            let endsObjects = event.kind == .Class and not endsContent
            var isGoneRead  = false     // `flow.gone` has the regions of this event

            for r in event.firstRegion until event.firstRegion + event.regionCount
            {
                let region = .ended[r]
                for h in .flow.holderStart[region] until .flow.holderStart[region + 1]
                {
                    let holder = .flow.holders[h]
                    if .isEndedWith(event, holder) and
                       not .isOlder(event, holder) and
                       not .flow.fresh.isFresh(holder) and
                       not (endsContent and .flow.fresh.isPlaced(holder)) and
                       not .isRenewed(event, holder) and
                       not (endsObjects and holder >= .flow.firstWord and .isGoneWithOwner(event, cast(u32, holder - .flow.firstWord), ref isGoneRead))
                    {
                        .flow.set(holder)
                    }
                }
            }

            for k in event.firstInner until event.firstInner + event.innerCount where not .isRenewed(event, .flow.inner[k])
            {
                .flow.set(.flow.inner[k])
            }
        }
    }

    // Returns whether a word is in an object that the event at hand ends, and that only views show. Each way to the word goes through one of them,
    // which the event marks, so that the word needs no mark: an object that the function has afterwards is another one.
    private mtd isGoneWithOwner(event: *const MemoryEvent, word: u32, isGoneRead: *bool)->bool
    {
        .readWordOwners()
        let owner = .flow.wordOwner[word]
        if owner == NoValue or
           .graph.regions[owner].flags != .Zero or
           .flow.owned.contains(owner)
        {
            return false
        }

        var at = .graph.regions[owner].firstLink
        while at != NoValue
        {
            let link = .graph.links[at]
            if link.kind == .Inside or link.kind == .Same
            {
                return false
            }

            at = link.next
        }

        // Most events have no such word: the set of their regions is made for the first one.
        if not deref isGoneRead
        {
            deref isGoneRead = true
            .flow.gone.start(.graph.regions.count)
            for region in .endedBy(event)
            {
                discard .flow.gone.add(region)
            }
        }

        return .flow.gone.contains(owner)
    }

    // Keeps the calls that run once, and whose new objects have a region of their own.
    private mtd keepNewObjects()
    {
        if .newObjects.isEmpty()
        {
            return
        }

        .readLoops()
        var kept = 0_u64
        for i in .newObjects.count
        {
            let made   = .newObjects[i]
            let region = .graph.find(made.region)
            var isOnly = .graph.regions[region].flags == .Zero and .codeSearch.loops[made.at] <= made.at
            for k in .graph.regions.count where isOnly and k != made.region
            {
                isOnly = .graph.find(cast(u32, k)) != region
            }

            .graph.steps += .graph.regions.count / 4
            if isOnly
            {
                .newObjects[kept] = {region, made.at}
                kept += 1
            }
        }

        .newObjects.resize(kept)
    }

    // The objects that a call made are new: what the call ended is nothing that they show.
    private mtd renewNew(at: u32)
    {
        for made in .newObjects where made.at == at
        {
            var word = .graph.regions[made.region].firstWord
            while word != NoValue
            {
                .flow.clear(.flow.firstWord + word)
                word = .graph.words[word].next
            }
        }
    }

    // Follows one instruction, and reports what it should not read.
    private mtd follow(at: u32, isLast: bool)
    {
        let code = unwrap .code
        let inst = ref code.code[at]
        if isLast and not .isTrusted[at]
        {
            // Before the reads, so that what releases it is told and not the read that the release makes.
            .checkReleases(at)
        }

        .applyEvents(at, true)
        .applyTurns(at)
        if inst.op == .Call or inst.op == .CallHost or inst.op == .CallIndirect
        {
            // What the call puts in a variable can be there before it ends something.
            .flow.fresh.pass(at)
        }

        if isLast
        {
            .readOperands(at, inst)
        }

        if isLast and
           not .ownViews.isEmpty() and
           (inst.op == .Return or inst.op == .Call or inst.op == .CallIndirect)
        {
            .readOwnViews(at, inst)
        }

        .applyEvents(at, false)
        if isLast and inst.op == .MemCopy and not .isTrusted[at]
        {
            .readTarget(at, inst.a)
        }

        if inst.dst != NoValue and inst.op != .Branch
        {
            .flow.clear(inst.dst)
        }

        switch inst.op
        {
        case .Store, .AtomicStore:
            .renew(at, inst.a, inst.op == .Store ? inst.imm : 0_u64, cast(u64, widthOf(inst.type)))

        case .MemCopy, .MemZero:
            .renew(at, inst.a, 0, inst.imm)

        case .Call, .CallHost, .CallIndirect:
            let closure = .called.tryFind(at)
            let callee  = closure != null ? closure.value : .callees[at]
            if callee != NoValue and inst.imm != 0
            {
                let type = .program!.functions[callee].returnType
                if returnsInMemory(.program, type)
                {
                    .renew(at, code.arguments[inst.b], 0, .program.types.sizeOf(type))
                }
            }

            .renewNew(at)

        default:
            break
        }

        for ref place, i in .moved where .moveAts[i] == at and not .flow.isLeft[i]
        {
            discard place
            .flow.set(.flow.firstMove + i)
        }

        for i in .stales.count where .staleAts[i] == at
        {
            .flow.set(.flow.firstStale + i)
        }

        .flow.fresh.pass(at)

        // An address of the value itself, inside it, came to its new place with the copy.
        for k in .flow.eventStart[at] until .flow.eventStart[at + 1]
        {
            let event = ref .events[.flow.eventOrder[k]]
            for i in event.firstInner until event.firstInner + event.innerCount where event.kind == .Moves and not .flow.fresh.isFresh(.flow.inner[i])
            {
                .flow.set(.flow.inner[i])
            }
        }
    }

    // A value that moves cannot go in what it has inside: the place ends with it.
    private mtd readTarget(at: u32, address: IrValue)
    {
        if not .isAddress(address)
        {
            return
        }

        let region = .graph.find(.regionOf[address])
        for k in .flow.eventStart[at] until .flow.eventStart[at + 1]
        {
            let event = ref .events[.flow.eventOrder[k]]
            if event.kind == .Moves and Slice.contains(.endedBy(event), region)
            {
                .reportEnded(at, region, .nameOf[address], 0)
                return
            }
        }
    }

    // A place receives something: what was wrong with it is over.
    private mtd renew(at: u32, address: IrValue, offset, size: u64)
    {
        if not .isAddress(address)
        {
            return
        }

        let region = .graph.find(.regionOf[address])
        let first = .elementAt(address, offset, size).first
        .refill(at, region, first, size)
        if .isShared(region, first, size)
        {
            return
        }

        for ref place, i in .moved where .graph.find(place.region) == region
        {
            // The language empties what it moved, which gives it no value.
            let code      = ref .code!.code
            let isEmptied = at >= .moveAts[i] and
                            code[at].position == code[.moveAts[i]].position and
                            at - .moveAts[i] < 8
            if not isEmptied and (first == place.first and (size >= place.size or place.type == Native.Invalid) or first != AnyOffset and place.first != AnyOffset and first <= place.first and (place.size == WholeSize ? size == WholeSize : place.first + place.size <= first + #wrap size))
            {
                .flow.clear(.flow.firstMove + i)
            }
        }

        let isWhole = .isWholeVariable(region, first, size)
        if first == AnyOffset or not isWhole and not .isAlone(region)
        {
            return
        }

        var word = .graph.regions[region].firstWord
        while word != NoValue
        {
            let item = ref .graph.words[word]
            if isWhole or item.offset != AnyOffset and item.offset >= first and item.offset < first + #wrap size
            {
                .flow.clear(.flow.firstWord + word)
            }

            word = item.next
        }
    }

    // A place that a relocation left with bytes receives a value: the ones it had are replaced, and not released.
    private mtd refill(at, region: u32, first, size: u64)
    {
        let code = ref .code!.code
        for ref place, i in .stales where .graph.find(place.region) == region
        {
            // The statement that relocates it can fill the bytes that it leaves, which gives it no value.
            let isSameStatement = at >= .staleAts[i] and code[at].position == code[.staleAts[i]].position and at - .staleAts[i] < 8
            if not isSameStatement and
               (first == AnyOffset or
                place.first == AnyOffset or
                first <= place.first and (place.size == WholeSize ? size == WholeSize : place.first + place.size <= first + #wrap size))
            {
                .flow.clear(.flow.firstStale + i)
            }
        }
    }

    // Returns whether a write covers all that a variable of the function has, so that it writes each element, known by its number or not.
    private mtd const isWholeVariable(region: u32, first, size: u64)->bool
    {
        let item = ref .graph.regions[region]
        return first == 0 and
               item.flags == .Local and
               .graph.isOne(region) and
               item.root < .code!.slots.count and
               .code!.slots[item.root].size <= size
    }

    // ------------------------------------------------------------------------------------------------
    // Reads

    private mtd readOperands(at: u32, inst: *const IrInst)
    {
        while .nextUse < .uses.count and .uses[.nextUse].last < at
        {
            .nextUse += 1
        }

        var use = .nextUse
        while use < .uses.count and .uses[use].last == at
        {
            let mark = .uses[use]
            if not .isTrusted[at] or .openUses[use]
            {
                discard .readValue(at, mark.first, mark.position)
                if mark.what != 0
                {
                    .readPlace(at, mark.first, mark.what - 1, 1, mark.position, .canReadAddress(mark.first))
                }
            }

            use += 1
        }

        if .isTrusted[at]
        {
            return
        }

        switch inst.op
        {
        case .Nop, .Const, .SlotAddress, .GlobalAddress, .FuncAddress,
             .HostAddress, .Jump, .Trap, .Breakpoint, .Prefetch, .LoadThread:
            break

        case .Load, .AtomicLoad:
            if not .readValue(at, inst.a, 0)
            {
                .readPlace(at, inst.a, inst.op == .Load ? inst.imm : 0_u64, 1, 0, inst.type == .I64 and .canReadAddress(inst.a))
            }

        case .MemCopy:
            discard .readValue(at, inst.a, 0)
            if not .readValue(at, inst.b, 0)
            {
                .readPlace(at, inst.b, 0, inst.imm, 0)
            }

        case .Branch:
            discard .readValue(at, inst.dst, 0)

        case .Return:

            // The count of a view is a number, good after the end of what the view shows: it was read before.
            if inst.a == NoValue or .pairOf[inst.a] == NoValue
            {
                discard .readValue(at, inst.a, 0)
            }

            .readResult(at)
            for i in .moved.count where .flow.isOuter[i] and .flow.isSet(.flow.firstMove + i)
            {
                .reportMoved(at, cast(u32, i), 0)
            }

            .readKept()

        case .Call, .CallHost, .CallIndirect:
            .readCallArguments(at, inst)

        case .MemZero, .Copy, .Neg, .Not, .Vector, .Packed, .ExtendS, .ExtendU, .Truncate:
            discard .readValue(at, inst.a, 0)

        default:
            discard .readValue(at, inst.a, 0)
            discard .readValue(at, inst.b, 0)
            if inst.op == .Select or inst.op == .AtomicCompare
            {
                discard .readValue(at, cast(u32, inst.imm), 0)
            }
        }
    }

    // The caller releases what is at its places, which a relocation left with what another value owns.
    private mtd readKept()
    {
        for ref place, i in .stales where .flow.isKeptOuter[i] and .flow.isSet(.flow.firstStale + i)
        {
            var isTold: bool
            for ref other, m in .moved where .flow.isOuter[m] and .flow.isSet(.flow.firstMove + m) and .graph.find(other.region) == .graph.find(place.region)
            {
                isTold = true
            }

            if not isTold
            {
                let name = place.base != NoValue ? .nameOf[place.base] : 0_u32
                .reportAt(.StrictErrMovedValue, .placeOfRead(.staleAts[i], 0), {"value", String.from(name != 0 ? .program!.names.get(name) : "this place")})
            }
        }
    }

    // Looks at an address that is read. Returns whether what it shows ended.
    private mtd readValue(at: u32, value: IrValue, position: u32)->bool
    {
        if value >= .flow.firstWord
        {
            return false
        }

        let holder = .pairOf[value] != NoValue ? .pairOf[value] : value
        if .flow.isSet(holder) and .regionOf[holder] != NoValue and .flow.isNew(holder)
        {
            .reportEnded(at, .regionOf[holder], .nameOf[holder], position)
            return true
        }

        return false
    }

    // Looks at what is in a place that is read.
    private mtd readPlace(at: u32, address: IrValue, offset, size: u64, position: u32, hasAddress = true)
    {
        if not .isAddress(address)
        {
            return
        }

        let region = .graph.find(.regionOf[address])
        let place  = .elementAt(address, offset, size)
        .readRegion(at, region, place.first, place.size, .nameOf[address], position, hasAddress)
    }

    // Returns whether what an address shows can have one inside: the number of a union is where another case has a view.
    private mtd canReadAddress(address: IrValue)->bool
    {
        let type = .typeOf[address] != Native.Invalid ? .types.targetOf(.typeOf[address]) : 0_u32
        return type == Native.Invalid or .types.hasWord(type)
    }

    private mtd readRegion(at, region: u32, first, size: u64, name: NameId, position: u32, hasAddress = true)
    {
        if .flow.gathered != Swag.U64.Max
        {
            .gather(region, first, size)
            return
        }

        let isOutlined = .graph.regions[region].outline != NoValue
        let start      = .foldedAt(region, first, size)
        var word       = .graph.regions[region].firstWord
        while word != NoValue and hasAddress
        {
            let item = ref .graph.words[word]
            if .flow.isSet(.flow.firstWord + word) and
               meets(item.offset, item.size, start, size) and
               item.use != .Owned and
               item.use != .None
            {
                if isOutlined ? .flow.isNewIn(region, .flow.firstWord + word) : .flow.isNew(.flow.firstWord + word)
                {
                    .reportEnded(at, .graph.find(item.target), name, position)
                }

                return
            }

            word = item.next
        }

        for ref place, i in .moved where .flow.isSet(.flow.firstMove + i) and
                                         .graph.find(place.region) == region and
                                         meets(place.first, place.size, first, size)
        {
            if .flow.isNew(.flow.firstMove + i)
            {
                .reportMoved(at, cast(u32, i), position)
            }

            return
        }

        // The copy of what was relocated out of a known place can have released it since. An element of a block can be another one than
        // the one that is read.
        for ref place, i in .stales where .flow.isSet(.flow.firstStale + i) and
                                          .graph.find(place.region) == region and
                                          meets(place.first, place.size, first, size) and
                                          .isExact(place) and
                                          not .hasIdentity(place)
        {
            if .flow.isNew(.flow.firstStale + i)
            {
                let name = place.base != NoValue ? .nameOf[place.base] : 0_u32
                if name != 0
                {
                    .reportAt(.StrictErrMovedValue, .placeOfRead(at, position), {"sym", String.from(.program!.names.get(name))})
                }
                else
                {
                    .reportAt(.StrictErrMovedValue, .placeOfRead(at, position))
                }
            }

            return
        }
    }

    // Returns whether a place keeps the identity of its type, which is read to keep it where a value is relocated to.
    private mtd hasIdentity(place: *const MemoryPlace)->bool
    {
        let type = place.type != Native.Invalid ? place.type : .graph.regions[.graph.find(place.region)].type
        return type != Native.Invalid and holdsIdentity(ref .program!.types, type)
    }

    // Adds the bits of a place to the state of the argument that leads there.
    private mtd gather(region: u32, first, size: u64)
    {
        let start  = .flow.gathered * .flow.width
        let folded = .foldedAt(region, first, size)
        var word   = .graph.regions[region].firstWord
        while word != NoValue
        {
            let item = ref .graph.words[word]
            if item.use != .Owned and item.use != .None and meets(item.offset, item.size, folded, size)
            {
                let bit = .flow.firstWord + word
                .flow.reached[start + bit / 64] |= 1_u64 << (bit % 64)
            }

            word = item.next
        }

        for ref place, i in .moved where .graph.find(place.region) == region and meets(place.first, place.size, first, size)
        {
            let bit = .flow.firstMove + i
            .flow.reached[start + bit / 64] |= 1_u64 << (bit % 64)
        }

        for ref place, i in .stales where .graph.find(place.region) == region and meets(place.first, place.size, first, size)
        {
            let bit = .flow.firstStale + i
            .flow.reached[start + bit / 64] |= 1_u64 << (bit % 64)
        }
    }

    // What a function gives is good, once what it put off and the end of its variables ran. What a variable of its own has is an error of
    // the line that gives it.
    private mtd readResult(at: u32)
    {
        if .result == NoValue
        {
            return
        }

        let region = .graph.find(.result)
        if .graph.regions[region].flags != .Result
        {
            return
        }

        var word = .graph.regions[region].firstWord
        while word != NoValue
        {
            let index = word
            let item  = .graph.words[word]
            word = item.next
            if item.use == .Owned or item.use == .None or not .flow.isSet(.flow.firstWord + index)
            {
                continue
            }

            .climb(item.target, 0, WholeSize, [])
            var isOther, isOwn: bool
            for ref root in .climbed
            {
                isOwn   = isOwn or root.flags == .Local and root.shown == NoValue
                isOther = isOther or root.flags & (RegionFlags.Param | RegionFlags.Global) and not (root.flags & .Given and root.shown == NoValue)
            }

            if isOther and not isOwn and .flow.isNew(.flow.firstWord + index)
            {
                .reportEnded(at, .graph.find(item.target), 0, 0)
                return
            }
        }
    }

    // What a function receives is good, with all that it leads to.
    private mtd readCallArguments(at: u32, inst: *const IrInst)
    {
        let callee = .callees[at]
        if .isEnd[at]
        {
            .readEnd(at, inst)
            return
        }

        let program = unwrap .program
        let types   = ref program.types
        let args    = rangeOf(ref .code!.arguments, inst.b, inst.imm)
        if callee != NoValue and program.functions[callee].kind == .View
        {
            // A cast looks in what a dynamic value shows, where the address of an object can be.
            if args.count != 0 and not .readValue(at, args[0], 0) and .isAddress(args[0])
            {
                let type = .graph.regions[.graph.find(.regionOf[args[0]])].type
                .readPlace(at, args[0], 0, 8, 0, type == Native.Invalid or TypeTable.isAddress(types.kindOf(type)))
            }

            return
        }

        if callee != NoValue and .signatures!.of(callee).isRuntime
        {
            return
        }

        if inst.op == .CallIndirect
        {
            discard .readValue(at, inst.a, 0)
        }

        // Where a closure puts its result is not read.
        let closure = callee == NoValue ? .called.tryFind(at) : null
        let unread  = closure != null and returnsInMemory(program, program.functions[closure.value].returnType) ? 1_u64 : 0
        for value in args
        {
            discard .readValue(at, value, 0)
        }

        var isQuiet = true
        for k in .flow.firstWord / 64 until .flow.width
        {
            isQuiet = isQuiet and .flow.low[k] == 0
        }

        if isQuiet
        {
            return
        }

        if callee == NoValue
        {
            for value, i in args where i >= unread and .isAddress(value)
            {
                .readReachable(at, .regionOf[value], .shiftOf[value], WholeSize, .nameOf[value])
            }

            return
        }

        let info = ref program.functions[callee]
        var next = returnsInMemory(program, info.returnType) ? 1_u64 : 0
        for i in info.paramCount
        {
            let type   = types.plainOf(program.params[info.firstParam + i].type)
            let kind   = types.storageKind(type)
            let target = TypeTable.isAggregate(kind) ? type : .types.targetOf(type)
            if next < args.count and .isAddress(args[next])
            {
                let isOne = TypeTable.isAggregate(kind) or kind == .Pointer
                let size  = isOne and target != Native.Invalid and target != Native.Void ? types.sizeOf(target) : WholeSize
                .readReachable(at, .regionOf[args[next]], .shiftOf[args[next]], size, .nameOf[args[next]])
            }

            next += TypeTable.isPair(kind) ? 2_u64 : 1
        }
    }

    // Reads all that an argument leads to. The regions do not change during the walk of the code, so that what it leads to is found once.
    private mtd readReachable(at, start: u32, first, size: u64, name: NameId)
    {
        let key = mixed(mixed(.graph.find(start), first), size)
        var row = .flow.reachedOf.find(key)
        if row == Swag.U64.Max
        {
            row = .flow.reached.count / .flow.width
            .flow.reachedOf.set(key, row)
            .flow.reached.resize(.flow.reached.count + .flow.width)
            Slice.clear(.flow.reached[row * .flow.width until (row + 1) * .flow.width])
            .flow.gathered = row
            .walkReachable(at, start, first, size, name)
            .flow.gathered = Swag.U64.Max
        }

        .graph.steps += .flow.width / 4
        for k in .flow.firstWord / 64 until .flow.width
        {
            if .flow.reached[row * .flow.width + k] & .flow.low[k] != 0
            {
                .walkReachable(at, start, first, size, name)
                return
            }
        }
    }

    private mtd walkReachable(at, start: u32, first, size: u64, name: NameId)
    {
        .readRegion(at, .graph.find(start), first, size, name, 0)
        .flow.readParts.clear()
        .flow.linked.start(.graph.regions.count)
        .flow.known.start(.graph.regions.count)
        .flow.seen.clear()
        discard .flow.known.add(.graph.find(start))
        .flow.seen.add(.graph.find(start))
        var k = 0_u64
        while k < .flow.seen.count
        {
            let region = .flow.seen[k]
            var word   = .graph.regions[region].firstWord
            while word != NoValue
            {
                let item = .graph.words[word]
                let next = .graph.find(item.target)
                word         = item.next
                .graph.steps += 1
                if item.use == .None or k == 0 and not meets(item.offset, item.size, first, size) or .flow.known.contains(next)
                {
                    continue
                }

                discard .flow.known.add(next)
                .flow.seen.add(next)
                .readRegion(at, next, 0, WholeSize, name, 0)
            }

            if k == 0 or .graph.regions[region].isLoose
            {
                .readHolders(at, region, name)
            }

            // What a field shows is a region of its own: it has no word of each object that the function stored there, though it can be any of them.
            var stored = .graph.regions[region].firstLink
            while stored != NoValue
            {
                let link = .graph.links[stored]
                stored = link.next
                if link.kind != .Inside or link.from != StoredPart
                {
                    continue
                }

                let part = .graph.find(link.region)
                if .flow.known.add(part)
                {
                    .graph.steps += 1
                    .flow.seen.add(part)
                    .readRegion(at, part, 0, WholeSize, name, 0)
                }
            }

            // What a call found can be a part of it, with addresses that the code gave this part only.
            for ref part in rangeOf(ref .backLinks, .backStart[region], .backStart[region + 1] - .backStart[region])
            {
                let found = .graph.find(part.region)
                if .graph.regions[found].isLoose and
                   (k != 0 or meets(part.first, part.size, first, size)) and
                   .flow.known.add(found)
                {
                    .graph.steps += 1
                    .flow.seen.add(found)
                    .readRegion(at, found, 0, WholeSize, name, 0)
                }
            }

            k += 1
        }
    }

    // Reads the part of each object that a region found by a call can be: what is there has an address in the object, and not always one in
    // the region.
    private mtd readHolders(at, region: u32, name: NameId)
    {
        let item = ref .graph.regions[region]
        var next = item.isLoose and .flow.linked.add(region) ? item.firstLink : NoValue
        while next != NoValue
        {
            let link   = .graph.links[next]
            let holder = .graph.find(link.region)
            next = link.next

            // The object can be one that a call made, whose views have no place.
            let isPart = link.size != WholeSize or .graph.regions[holder].isMade and .graph.regions[holder].isVaried
            if link.kind != .Inside and link.kind != .Same or not isPart or not .flow.readParts.add(mixed(mixed(holder, link.first), link.size), 1)
            {
                continue
            }

            .graph.steps += 1
            .readRegion(at, holder, link.first, link.size, name, 0)
            var word = .graph.regions[holder].firstWord
            while word != NoValue
            {
                let inner  = .graph.words[word]
                let target = .graph.find(inner.target)
                word = inner.next
                if inner.use != .None and
                   meets(inner.offset, inner.size, link.first, link.size) and
                   .flow.known.add(target)
                {
                    .flow.seen.add(target)
                    .readRegion(at, target, 0, WholeSize, name, 0)
                }
            }

            .readHolders(at, holder, name)
        }
    }

    // ------------------------------------------------------------------------------------------------
    // Reports

    // Returns whether the function that makes this closure can prove that no call of the closure ends what a region has.
    private mtd isLeftToCreator(region: u32)->bool
    {
        var result: bool
        for ref event in .events
        {
            if not Slice.contains(.endedBy(event), region)
            {
                continue
            }

            if not .leaveViewToCreator(event, region)
            {
                return false
            }

            result = true
        }

        return result
    }

    private mtd reportEnded(at, region: u32, name: NameId, position: u32)
    {
        // The event that comes just before it in the source is the one to name.
        var found = NoValue
        var near  = NoValue     // One that ends the value of a case, which a call can have found
        for ref event, i in .events where event.at < at or found == NoValue
        {
            if event.innerCount != 0 and event.at < at
            {
                near = cast(u32, i)
            }

            if Slice.contains(.endedBy(event), region) or event.innerCount != 0 and event.place.region != NoValue and .graph.find(event.place.region) == region
            {
                found = cast(u32, i)
                .canAssume = .canAssume or .hasLost
            }
        }

        found = found != NoValue ? found : near
        if .isLeftToCreator(region)
        {
            return
        }

        let place = .placeOfRead(at, position)
        let what  = found != NoValue ? String.from(.eventName(ref .events[found])) : String.from("this")
        if found != NoValue and
           .events[found].isEntry and
           .events[found].callee == .index and
           .events[found].isGiven
        {
            .reportAt(.StrictErrEndedView, place, {"owner", String.from(.program!.typeName(.events[found].place.type))})
        }
        else
        {
            // What the call ends is hidden: only its own signature can tell that it ends nothing.
            let isHidden = found != NoValue and .events[found].isHidden and .isOfThisModule(.events[found].callee)
            let clause   = found != NoValue ? .apartText(region, ref .events[found]) : String{}
            let symbol   = name != 0 ? String.from(.program!.names.get(name)) : String{}
            if name != 0 and isHidden
            {
                .reportAt(.StrictErrEndedView, place, {"sym", symbol}, {"call", what})
            }
            else if isHidden
            {
                .reportAt(.StrictErrEndedView, place, {"call", what})
            }
            else if name != 0 and not clause.isEmpty()
            {
                .reportAt(.StrictErrEndedView, place, {"sym", symbol}, {"what", what}, {"tok", clause})
            }
            else if name != 0
            {
                .reportAt(.StrictErrEndedView, place, {"sym", symbol}, {"what", what})
            }
            else if not clause.isEmpty()
            {
                .reportAt(.StrictErrEndedView, place, {"what", what}, {"tok", clause})
            }
            else
            {
                .reportAt(.StrictErrEndedView, place, {"what", what})
            }
        }
    }

    // Returns whether a function has a signature that the module can change.
    private mtd const isOfThisModule(function: u32)->bool
    {
        if function == NoValue
        {
            return false
        }

        let info = ref .program!.functions[function]
        return info.kind == .Normal and not info.isClosure and .program.units[info.unit].isOfModule()
    }

    private mtd reportMoved(at, move, position: u32)
    {
        let base    = .moved[move].base
        let capture = .captureOf(ref .moved[move])
        let name    = capture != 0 ? capture : base != NoValue ? .nameOf[base] : 0_u32
        let place   = .placeOfRead(at, position)
        if capture != 0 and .code!.code[at].op == .Return
        {
            .reportAt(.StrictErrMovedValue, .placeOfRead(.moveAts[move], 0), {"capture", String.from(.program!.names.get(name))})
        }
        else if .code!.code[at].op == .Return and .moveAts[move] != at
        {
            // Nothing reads it: its place belongs to the caller, who finds nothing there. The move is what to correct.
            .reportAt(.StrictErrMovedValue, .placeOfRead(.moveAts[move], 0), {"value", String.from(name != 0 ? .program!.names.get(name) : "this place")})
        }
        else if name != 0
        {
            .reportAt(.StrictErrMovedValue, place, {"sym", String.from(.program!.names.get(name))})
        }
        else
        {
            .reportAt(.StrictErrMovedValue, place)
        }
    }

    // Returns the name of the capture of this closure that a place is in, or zero.
    private mtd captureOf(place: *const MemoryPlace)->NameId
    {
        if .captures == NoValue or .graph.find(place.region) != .graph.find(.captures)
        {
            return 0
        }

        let program = unwrap .program
        let info    = unwrap .info
        for ref capture in rangeOf(ref program.closureCaptures, info.firstCapture, info.captureCount)
        {
            if meets(place.first, place.size, capture.offset, capture.isAddress ? 8_u64 : program.types.sizeOf(capture.type))
            {
                return capture.name
            }
        }

        return 0
    }

    private mtd placeOfRead(at, position: u32)->u32
    {
        let unit = ref .program!.units[.info!.unit]
        return position >= unit.base and position - unit.base < unit.source.count() and position != 0 ? position : .positionAt(at)
    }
}
