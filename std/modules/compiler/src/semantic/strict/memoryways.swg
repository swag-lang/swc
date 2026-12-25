#global internal
#global namespace Semantic

using Core

// Ties the addresses that a place found by a call has to those of the places that it can be.
//
// When several ways lead to the type of a result, the result is a part of each place that they lead to, with addresses of its own. What such
// an address shows is then what the same address of one of these places shows. Without this, the end of a local would leave the views
// that were taken by a field of the result.

// Stands for a place that a region can be, and where.
private struct WayPair
{
    region: u32     // That a call found
    place:  u32     // That it can be, or be a part of
    first:  u64     // Which part of the place, or [[Compiler.Semantic.AnyOffset]]
    size:   u64
}

// Holds a region that owns another one.
private struct WayOwner
{
    region: u32
    next:   u32     // Next one that owns the same
}

// Holds the addresses of a place in the order that a search wants, as long as the place has no other one.
private struct WaySorted
{
    first:      u32     // Of all of them in `entries`
    after:      u32
    firstOwn:   u32     // Those that own what they show, and those that can, in `owned`
    afterOwn:   u32
    hasLoose:   bool     // One of them can be at any offset, or show any type
}

private struct WayEntry
{
    word:    u32
    next:    u32      // Next one with the same offset, or the same type
    isLoose: bool     // It can be at any offset, or show any type
}

// Something that the code writes in a place that a call found, by the number of its store.
private struct WayStore
{
    region: u32
    first:  u64
    store:  u32
}

// Holds three lists of what addresses show, one after the other in `shown`, each region once in each list.
private struct WaySide
{
    first:      u32
    afterFree:  u32     // Those that can be any address
    afterBlank: u32     // Those of a type that is not known
    afterPlain: u32     // The others
    firstKind:  u32     // What these others are, in `kinds`
    afterKind:  u32
}

impl WaySide
{
    // Ends the list of a number.
    private mtd closeList(kind, after: u32)
    {
        .afterFree  = kind == 0 ? after : .afterFree
        .afterBlank = kind == 1 ? after : .afterBlank
        .afterPlain = kind == 2 ? after : .afterPlain
    }
}

// Holds what a place owns of one type.
private struct WayGroup
{
    type:  TypeId
    first: u32     // In `items`
    next:  u32     // Next type of the same place
}

private struct WayItem
{
    target: u32
    next:   u32
}

// What an address is, its offset or its type, and what it shows.
private struct WayKind
{
    what:   u64
    target: u32
}

// Holds what [[Compiler.Semantic.MemoryChecker.tieWays]] has to look at.
struct WayTable
{
    private
    {
        pairs:   Array!{WayPair}
        waiting: Array!{WayPair}   // Those whose place leads to none of the function yet
        waits:   MarkTable         // The ways of these
        stores:  Array!{WayStore}
        known:   MarkTable         // Ways that were already followed
        own:     Array!{u32}       // Addresses of the region being looked at
        shown:   Array!{u32}       // What the addresses of regions and places show
        kinds:   Array!{WayKind}
        sides:   Array!{WaySide}
        sideOf:  MarkTable
        reads:   u64               // Regions that the code reads
        others:  Array!{u32}       // Those of the place that it can be
        sorted:  Array!{WaySorted}
        entries: Array!{WayEntry}
        owned:   Array!{u32}
        met:     MarkTable         // Regions of the list being made
        fits:    Array!{u32}       // What places own, by the type of the region that it can be
        fitsOf:  MarkTable
        groups:  Array!{WayGroup}
        groupOf: MarkTable         // By type, for the place being read
        items:   Array!{WayItem}
        sortOf:  MarkTable         // By place, and by what its addresses are: its number in `sorted`
        firstOf: MarkTable         // By this number, and by offset or type: the first of them in `entries`
        told:    MarkTable         // Stores that are in `stores`, by where and what they write
        toldNear: MarkTable        // Stores that went to each place of a list in `nearLinks`
        isRead:  Array!{bool}      // By region: the code has its address, or the one of something that it leads to
        readOf:  Array!{u32}       // By region: how many of its addresses showed such a one when its ways were followed
        isNear:  Array!{bool}      // By region: it can be a part of a place that only the function reaches
        ownerOf: Array!{u32}       // By region: the first that owns it, in `owners`
        owners:  Array!{WayOwner}
        queue:   Array!{u32}

        nearOf:    MarkTable               // By region and its first link: its places in `nearLinks`
        nearLinks: Array!{RegionLink}
        nearFrom:  u64                     // Those of the region being looked at
        nearUntil: u64
        changes:   u64                     // Of the regions that are near
        isMore:    bool                    // The code has an address in more regions than when the ways were followed
    }
}

impl MemoryChecker
{
    // Follows each region that a call found, and then what its addresses show.
    private mtd tieWays()
    {
        let ways = ref .ways
        ways.pairs.clear()
        ways.waiting.clear()
        ways.waits.clear()
        ways.stores.clear()
        ways.nearOf.clear()
        ways.nearLinks.clear()
        ways.changes = 0
        ways.isMore  = false
        .forgetWays()
        .graph.trim()

        // Most functions have no such region.
        var hasWays = false
        for ref region, i in .graph.regions where region.up == i and region.isLoose and .graph.hasWords(cast(u32, i))
        {
            hasWays = true
            break
        }

        if not hasWays
        {
            return
        }

        .readOutside()
        .findRead()
        .findNear()

        // What is written reaches the places of a region that was only tied to them after it, so this goes on until nothing new comes. The
        // last time starts again with nothing known, since what two regions became can have ways that each one alone did not have.
        reset(ref ways.readOf, .graph.regions.count, 0_u32)
        var known = 0_u64
        var state = Swag.U64.Max
        while not .graph.isOver()
        {
            let isMore = ways.isMore
            ways.isMore = false
            if not isMore and known == ways.known.count
            {
                let now = mixed(mixed(.graph.unions, .graph.links.count), ways.reads)
                if now == state
                {
                    break
                }

                state = now
                .forgetWays()
            }

            // The ways that were followed did not look at what is read since: only the regions that lead to it start again.
            known = isMore ? known : ways.known.count
            .addWays(isMore)
            var kept = 0_u64
            for i in ways.waiting.count
            {
                let pair = ways.waiting[i]
                if ways.isNear[.graph.find(pair.place)]
                {
                    ways.pairs.add(pair)
                }
                else
                {
                    ways.waiting[kept] = pair
                    kept += 1
                }
            }

            ways.waiting.resize(kept)
            .followPairs()
            ways.told.clear()
            for ref store, i in .stores where .graph.regions[.graph.find(store.target.region)].isLoose and not .graph.isFixed(store.source)
            {
                .graph.steps += 1
                if isFirstWay(ref ways.told, .graph.find(store.target.region), .graph.find(store.source), store.target.first, store.first)
                {
                    ways.stores.add({store.target.region, store.target.first, cast(u32, i)})
                }
            }

            while not ways.stores.isEmpty() and not .graph.isOver()
            {
                let store = ways.stores.popBack()
                .tieStore(ref store)
                .followPairs()
            }
        }
    }

    // Forgets the ways that were followed, and the lists that they made.
    private mtd forgetWays()
    {
        let ways = ref .ways
        ways.known.clear()
        ways.toldNear.clear()
        ways.sorted.clear()
        ways.entries.clear()
        ways.owned.clear()
        ways.shown.clear()
        ways.kinds.clear()
        ways.sides.clear()
        ways.sideOf.clear()
        ways.sortOf.clear()
        ways.fits.clear()
        ways.fitsOf.clear()
        ways.groups.clear()
        ways.items.clear()
        ways.firstOf.clear()
    }

    // Tells the words that a region has from those that it had. The lists of what they show stay when only one of these joins another
    // region: the last time that the ways are followed makes them again.
    private mtd const keyOfWords(region: u32)->u64
    {
        let item = ref .graph.regions[region]
        return mixed(cast(u64, region) << 32 | item.firstWord, cast(u64, item.wordCount) << 32 | item.type)
    }

    // Starts from what each region that a call found can be, when the code reads something behind its addresses. With `isMore`, only
    // those behind which it reads more than the last time.
    private mtd addWays(isMore: bool)
    {
        let ways = ref .ways
        for ref region, i in .graph.regions where region.up == i and region.isLoose
        {
            let count = .countRead(cast(u32, i))
            let isOld = count == ways.readOf[i]
            ways.readOf[i] = count
            if count == 0 or isMore and isOld
            {
                continue
            }

            var at = region.firstLink
            while at != NoValue
            {
                let link = ref .graph.links[at]
                if link.kind == .Inside
                {
                    .graph.steps += 1
                    ways.pairs.add({cast(u32, i), link.region, link.first, link.size})
                }

                at = link.next
            }
        }
    }

    // Returns how many addresses of a region show something that the code has an address of.
    private mtd const countRead(region: u32)->u32
    {
        var result: u32
        var at = .graph.regions[region].firstWord
        while at != NoValue
        {
            if .graph.words[at].use != .None and .ways.isRead[.graph.find(.graph.words[at].target)]
            {
                result += 1
            }

            at = .graph.words[at].next
        }

        return result
    }

    private mtd followPairs()
    {
        let ways = ref .ways
        while not ways.pairs.isEmpty() and not .graph.isOver()
        {
            var pair = ways.pairs.popBack()
            pair.region = .graph.find(pair.region)
            pair.place  = .graph.find(pair.place)
            .graph.steps += 1
            if pair.region == pair.place
            {
                continue
            }

            if not ways.isNear[pair.place]
            {
                // Each way waits once.
                if isFirstWay(ref ways.waits, pair.region, pair.place, pair.first, pair.size)
                {
                    ways.waiting.add(pair)
                }
            }
            else if isFirstWay(ref ways.known, pair.region, pair.place, mixed(pair.first, ways.readOf[pair.region]), pair.size)
            {
                .tieWords(ref pair)
            }
        }
    }

    // Returns whether a place has an address of something that it does not own, which a store can change.
    private mtd const hasOther(region: u32)->bool
    {
        var at = .graph.regions[region].firstWord
        while at != NoValue
        {
            if .graph.words[at].use != .Owned
            {
                return true
            }

            at = .graph.words[at].next
        }

        return false
    }

    // Lists the places near the function that a region can be a part of, for all the stores in it.
    private mtd listNear(region: u32)
    {
        let ways  = ref .ways
        let key   = mixed(cast(u64, region) << 32 | .graph.regions[region].firstLink, ways.changes)
        let known = ways.nearOf.find(key)
        if known != Swag.U64.Max
        {
            ways.nearFrom  = known >> 32
            ways.nearUntil = known & 0xFFFFFFFF
            return
        }

        ways.nearFrom = ways.nearLinks.count
        var at = .graph.regions[region].firstLink
        while at != NoValue
        {
            let link = .graph.links[at]
            at = link.next
            .graph.steps += 1
            if link.kind == .Inside and ways.isNear[.graph.find(link.region)] and .hasOther(.graph.find(link.region))
            {
                ways.nearLinks.add(link)
            }
        }

        ways.nearUntil = ways.nearLinks.count
        ways.nearOf.set(key, ways.nearFrom << 32 | ways.nearUntil)
    }

    // Finds the regions that lead to an address of the code. What others show matters to nobody.
    private mtd findRead()
    {
        let ways = ref .ways
        reset(ref ways.isRead, .graph.regions.count, false)
        ways.queue.clear()
        for region in .regionOf where region != NoValue
        {
            .addRead(region)
        }

        for ref event in .events where event.place.region != NoValue
        {
            .addRead(event.place.region)
        }

        .spreadRead()
    }

    // Finds the places that only the function reaches, and those that can be a part of one. The events look by type at the others.
    private mtd findNear()
    {
        let ways  = ref .ways
        let count = .graph.regions.count
        reset(ref ways.isNear, count, false)
        reset(ref ways.ownerOf, count, NoValue)
        ways.owners.clear()
        for ref region, i in .graph.regions where region.up == i
        {
            var at = region.firstWord
            while at != NoValue
            {
                let word = ref .graph.words[at]
                if word.use == .Owned or word.use == .Unknown
                {
                    let target = .graph.find(word.target)
                    ways.owners.add({cast(u32, i), ways.ownerOf[target]})
                    ways.ownerOf[target] = cast(u32, ways.owners.count) - 1
                }

                at = word.next
            }
        }

        for i in count where .graph.regions[i].up == i and .outside[i] == OnlyLocal and .graph.hasWords(cast(u32, i))
        {
            .addNear(cast(u32, i))
        }

        .spreadNear()
    }

    // Goes from each region of the queue to those that can be a part of it, or that own it.
    private mtd spreadNear()
    {
        let ways = ref .ways
        while not ways.queue.isEmpty()
        {
            let region = ways.queue.popBack()
            for i in .leadingStart[region] until .leadingStart[region + 1] where .leading[i] % 2 == 0
            {
                .addNear(.leading[i] / 2)
            }

            var at = ways.ownerOf[region]
            while at != NoValue
            {
                .addNear(ways.owners[at].region)
                at = ways.owners[at].next
            }
        }
    }

    private mtd addNear(region: u32)
    {
        let found = .graph.find(region)
        if not .ways.isNear[found]
        {
            .ways.isNear[found] = true
            .ways.queue.add(found)
        }
    }

    // Tells what is known of a region that two others became.
    private mtd joinMarks(region: u32, isNear, isRead: bool)
    {
        let ways  = ref .ways
        let found = .graph.find(region)
        ways.changes += 1
        ways.isNear[found] = isNear
        ways.isRead[found] = isRead
        if not isRead
        {
            ways.isMore = true
            .addRead(found)
            .spreadRead()
        }
    }

    // Goes from each region of the queue to those that lead to it.
    private mtd spreadRead()
    {
        let ways = ref .ways
        while not ways.queue.isEmpty()
        {
            var at = .graph.regions[ways.queue.popBack()].firstLink
            while at != NoValue
            {
                .addRead(.graph.links[at].region)
                at = .graph.links[at].next
            }
        }
    }

    private mtd addRead(region: u32)
    {
        let found = .graph.find(region)
        if not .ways.isRead[found]
        {
            .ways.isRead[found] = true
            .ways.reads += 1
            .ways.queue.add(found)
        }
    }

    // Leaves what the code writes in a region in each place that this region can be.
    private mtd tieStore(store: *const WayStore)
    {
        let ways   = ref .ways
        let region = .graph.find(store.region)
        let source = .stores[store.store].source
        let shift  = .stores[store.store].first
        .listNear(region)
        if not isFirstWay(ref ways.toldNear, cast(u32, ways.nearFrom), store.store, store.first, region)
        {
            return
        }

        for i in ways.nearFrom until ways.nearUntil
        {
            let link  = ways.nearLinks[i]
            let place = .graph.find(link.region)
            .graph.steps += 1
            if place == region or not isFirstWay(ref ways.known, ~region, place, store.first, cast(u64, store.store) + 1)
            {
                continue
            }

            let pair    = WayPair{region, place, link.first, link.size}
            let isExact = .isWhole(ref pair)
            .listWords(place, ref ways.others)
            for index in ways.others
            {
                let word = .graph.words[index]
                if word.use == .Owned or not .isSameWord(ref pair, isExact, store.first, word.offset, .typeShown(index))
                {
                    continue
                }

                let target = .graph.find(word.target)
                let from   = .graph.find(source)
                if target != from
                {
                    let isNear = ways.isNear[target] or ways.isNear[from]
                    let isRead = ways.isRead[target] and ways.isRead[from]
                    let links  = .graph.links.count
                    .joinWord(index, place, source, shift)
                    if .graph.links.count != links or .graph.find(target) != target or .graph.find(from) != from or isNear and not ways.isNear[target]
                    {
                        .joinMarks(word.target, isNear, isRead)
                    }

                    ways.pairs.add({word.target, source, 0, WholeSize})
                }

                if .graph.regions[.graph.find(place)].isLoose
                {
                    ways.stores.add({place, word.offset, store.store})
                }
            }
        }
    }

    // Returns whether a region is the whole place, and not perhaps a part of it.
    private mtd const isWhole(pair: *const WayPair)->bool
    {
        let type = .graph.regions[pair.place].type
        return pair.first == 0 and type != Native.Invalid and .graph.regions[pair.region].type == type
    }

    // Returns whether an address at an offset of a region can be the one at an offset of a place.
    private mtd isSameWord(pair: *const WayPair, isExact: bool, own, other: u64, shown: TypeId)->bool
    {
        if isExact
        {
            return own == other or own == AnyOffset or other == AnyOffset
        }

        if not meets(other, 8, pair.first, pair.size)
        {
            return false
        }

        let type = .graph.regions[pair.region].type
        let held = .graph.regions[pair.place].type
        if type == Native.Invalid or own == AnyOffset
        {
            return true
        }

        // The two have the same type in the source. What a closure captured has none.
        let target = .types.wordAt(type, own).target
        if held != Native.Invalid and other != AnyOffset
        {
            return target == .types.wordAt(held, other).target
        }

        // Nothing tells the type of the place. When its address leads to such regions, the region is there, and not in the place itself.
        return target != Native.Invalid or shown != type
    }

    // Ties each address of a region to the ones that a place has there.
    private mtd tieWords(pair: *const WayPair)
    {
        let ways    = ref .ways
        let isExact = .isWhole(pair)
        let number  = .sortWords(pair.place, isExact)
        let sorted  = ways.sorted[number]

        // The region can also be something that the place owns.
        let type = .graph.regions[pair.region].type
        let fits = .listFits(pair, number, type)
        .graph.steps += fits & 0xFFFFFFFF
        for target in rangeOf(ref ways.fits, cast(u32, fits >> 32), fits & 0xFFFFFFFF) where target != pair.region
        {
            ways.pairs.add({pair.region, target, 0, WholeSize})
        }

        .followPlace(pair)

        // The events look by type at what others reach.
        if .outside[pair.place] != OnlyLocal or sorted.first == sorted.after
        {
            return
        }

        // Nothing is tied to what the code never has an address of.
        let own = .readOwnSide(pair.region, isExact)
        if own.first == own.afterPlain
        {
            return
        }

        for i in own.firstKind until own.afterKind
        {
            let kind  = ways.kinds[i]
            let first = ways.firstOf.find(mixed(kind.what, number))
            var next  = first == Swag.U64.Max ? NoValue : cast(u32, first)
            .graph.steps += 1
            while next != NoValue
            {
                let other = .graph.words[ways.entries[next].word]
                if isExact or meets(other.offset, 8, pair.first, pair.size)
                {
                    .tieTargets(kind.target, other.target)
                }

                .graph.steps += 1
                next = ways.entries[next].next
            }
        }

        if own.first == own.afterBlank and not sorted.hasLoose
        {
            return
        }

        let other = .readPlaceSide(pair, number, isExact)
        .tieSides(own.first, own.afterFree, other.first, other.afterFree)
        .tieSides(own.afterFree, own.afterBlank, other.afterFree, other.afterBlank)
        .tieSides(own.afterBlank, own.afterPlain, other.afterBlank, other.afterPlain)
    }

    // Lists what the addresses of a region show, and that the code reads: those that can be any address, those of a type that is not
    // known, and the others. What an address can be in a place depends on this only, and all the places share the lists.
    private mtd readOwnSide(region: u32, isExact: bool)->WaySide
    {
        let ways  = ref .ways
        let key   = mixed(mixed(.keyOfWords(region), isExact ? 1_u64 : 0), ways.readOf[region])
        let known = ways.sideOf.find(key)
        if known != Swag.U64.Max
        {
            return ways.sides[known]
        }

        let type = .graph.regions[region].type
        .listWords(region, ref ways.own)
        .graph.steps += ways.own.count
        var side: WaySide
        side.first     = cast(u32, ways.shown.count)
        side.firstKind = cast(u32, ways.kinds.count)
        for kind in 3_u32
        {
            ways.met.clear()
            for index in ways.own
            {
                let word  = .graph.words[index]
                let found = .graph.find(word.target)
                if not ways.isRead[word.target] and not ways.isRead[found]
                {
                    continue
                }

                let isFree  = word.offset == AnyOffset or not isExact and type == Native.Invalid
                let target  = isExact or isFree ? Native.Invalid : .types.wordAt(type, word.offset).target
                let isBlank = not isFree and not isExact and target == Native.Invalid
                if kind != (isFree ? 0_u32 : isBlank ? 1 : 2)
                {
                    continue
                }

                .addShown(found)
                if kind == 2
                {
                    let what = isExact ? word.offset : cast(u64, target)
                    let same = mixed(mixed(what, found), 1)
                    if not ways.met.contains(same)
                    {
                        ways.met.set(same, 1)
                        ways.kinds.add({what, found})
                    }
                }
            }

            side.closeList(kind, cast(u32, ways.shown.count))
        }

        side.afterKind = cast(u32, ways.kinds.count)
        ways.sideOf.set(key, ways.sides.count)
        ways.sides.add(side)
        return side
    }

    // Lists what the addresses of a place show, where a region of a type can be: all of them, those that an address of a type that is not
    // known can be, and those that can be any address.
    private mtd readPlaceSide(pair: *const WayPair, number: u32, isExact: bool)->WaySide
    {
        let ways  = ref .ways
        let type  = .graph.regions[pair.region].type
        let key   = mixed(mixed(~(cast(u64, number) << 32 | type), pair.first), pair.size)
        let known = ways.sideOf.find(key)
        if known != Swag.U64.Max
        {
            return ways.sides[known]
        }

        let sorted = ways.sorted[number]
        .graph.steps += sorted.after - sorted.first
        var side: WaySide
        side.first = cast(u32, ways.shown.count)
        for kind in 3_u32
        {
            ways.met.clear()
            for i in sorted.first until sorted.after
            {
                let word = ref .graph.words[ways.entries[i].word]
                if (isExact or meets(word.offset, 8, pair.first, pair.size)) and (kind != 1 or .canBeBlank(pair, word)) and (kind != 2 or ways.entries[i].isLoose)
                {
                    .addShown(.graph.find(word.target))
                }
            }

            side.closeList(kind, cast(u32, ways.shown.count))
        }

        ways.sideOf.set(key, ways.sides.count)
        ways.sides.add(side)
        return side
    }

    // Returns whether an address of the region whose type is not known can be this one of the place.
    private mtd canBeBlank(pair: *const WayPair, other: *const RegionWord)->bool
    {
        let held = .graph.regions[pair.place].type
        return held != Native.Invalid and other.offset != AnyOffset
               ? .types.wordAt(held, other.offset).target == Native.Invalid
               : .graph.regions[.graph.find(other.target)].type != .graph.regions[pair.region].type
    }

    // Adds a region to the list being made, once.
    private mtd addShown(region: u32)
    {
        let ways = ref .ways
        if not ways.met.contains(region)
        {
            ways.met.set(region, 1)
            ways.shown.add(region)
        }
    }

    // Ties each region of a list to each one of another list.
    private mtd tieSides(first, after, otherFirst, otherAfter: u32)
    {
        for i in first until after
        {
            for k in otherFirst until otherAfter
            {
                .tieTargets(.ways.shown[i], .ways.shown[k])
            }
        }
    }

    // Lists what a part of a place owns by type, each region once. Returns the first type in `groups`, or `NoValue`.
    private mtd groupOwned(pair: *const WayPair, number: u32)->u32
    {
        let ways  = ref .ways
        let key   = mixed(mixed(cast(u64, number), pair.first), ~pair.size)
        let known = ways.fitsOf.find(key)
        if known != Swag.U64.Max
        {
            return cast(u32, known)
        }

        let sorted = ways.sorted[number]
        .graph.steps += sorted.afterOwn - sorted.firstOwn
        ways.met.clear()
        ways.groupOf.clear()
        var result = NoValue
        for i in sorted.firstOwn until sorted.afterOwn
        {
            let word   = .graph.words[ways.owned[i]]
            let target = .graph.find(word.target)
            if ways.met.contains(target) or not meets(word.offset, 8, pair.first, pair.size)
            {
                continue
            }

            ways.met.set(target, 1)
            let type  = .graph.regions[target].type
            let found = ways.groupOf.find(type)
            let group = found == Swag.U64.Max ? cast(u32, ways.groups.count) : cast(u32, found)
            if found == Swag.U64.Max
            {
                ways.groupOf.set(type, group)
                ways.groups.add({type, NoValue, result})
                result = group
            }

            ways.items.add({target, ways.groups[group].first})
            ways.groups[group].first = cast(u32, ways.items.count) - 1
        }

        ways.fitsOf.set(key, result)
        return result
    }

    // Lists what a part of a place owns and that a region of a type can be, for all the regions of this type. Returns the first of them in
    // `fits`, and how many follow.
    private mtd listFits(pair: *const WayPair, number: u32, type: TypeId)->u64
    {
        let ways  = ref .ways
        let key   = mixed(mixed(cast(u64, number) << 32 | type, pair.first), pair.size)
        let known = ways.fitsOf.find(key)
        if known != Swag.U64.Max
        {
            return known
        }

        let first = ways.fits.count
        var group = .groupOwned(pair, number)
        while group != NoValue
        {
            let kind = ways.groups[group]
            .graph.steps += 1
            if type == Native.Invalid or kind.type == Native.Invalid or .types.holds(kind.type, type) or .types.ownsInside(kind.type, type)
            {
                var at = kind.first
                while at != NoValue
                {
                    ways.fits.add(ways.items[at].target)
                    .graph.steps += 1
                    at = ways.items[at].next
                }
            }

            group = kind.next
        }

        let result = first << 32 | ways.fits.count - first
        ways.fitsOf.set(key, result)
        return result
    }

    // Goes to the places that a place can itself be a part of, where its addresses are.
    private mtd followPlace(pair: *const WayPair)
    {
        // Which part of the place it is only matters when another region stands for the same place.
        let ways    = ref .ways
        let key     = keyOfWay(pair.region, ~pair.place, ways.readOf[pair.region], 0)
        let isFirst = not ways.known.contains(key)
        if not isFirst and ways.known.find(key) == 0
        {
            return
        }

        var hasSame: u64
        var at = .graph.regions[pair.place].firstLink
        while at != NoValue
        {
            let link = .graph.links[at]
            at = link.next
            .graph.steps += 1
            if link.kind == .Inside and isFirst
            {
                ways.pairs.add({pair.region, link.region, link.first, link.size})
            }
            else if link.kind == .Same
            {
                hasSame = 1
                ways.pairs.add({pair.region, link.region, pair.first, pair.size})
            }
        }

        ways.known.set(key, hasSame)
    }

    // Gets ready to find the addresses of a place by their offset, or by their type when nothing tells the offset. Returns their number in
    // `sorted`. A region that has the same ones is read once.
    private mtd sortWords(place: u32, isExact: bool)->u32
    {
        let ways   = ref .ways
        let region = ref .graph.regions[place]
        let held   = region.type
        let key    = mixed(.keyOfWords(place), isExact ? 1_u64 : 0)
        let known  = ways.sortOf.find(key)
        if known != Swag.U64.Max
        {
            return cast(u32, known)
        }

        let number = cast(u32, ways.sorted.count)
        var sorted = WaySorted{first: cast(u32, ways.entries.count), firstOwn: cast(u32, ways.owned.count)}
        .listWords(place, ref ways.others)
        .graph.steps += ways.others.count
        for other in ways.others
        {
            let word = ref .graph.words[other]
            var next = NoValue
            if word.use == .Owned or word.use == .Unknown
            {
                ways.owned.add(other)
            }

            let isLoose = word.offset == AnyOffset or not isExact and held == Native.Invalid
            sorted.hasLoose = sorted.hasLoose or isLoose
            if not isLoose
            {
                let same  = mixed(isExact ? word.offset : cast(u64, .types.wordAt(held, word.offset).target), number)
                let first = ways.firstOf.find(same)
                next = first == Swag.U64.Max ? NoValue : cast(u32, first)
                ways.firstOf.set(same, ways.entries.count)
            }

            ways.entries.add({other, next, isLoose})
        }

        sorted.after      = cast(u32, ways.entries.count)
        sorted.afterOwn   = cast(u32, ways.owned.count)
        ways.sortOf.set(key, number)
        ways.sorted.add(sorted)
        return number
    }

    private mtd typeShown(word: u32)->TypeId => .graph.regions[.graph.find(.graph.words[word].target)].type

    private mtd listWords(region: u32, words: *Array!{u32})
    {
        words.clear()
        var at = .graph.regions[region].firstWord
        while at != NoValue
        {
            if .graph.words[at].use != .None and .graph.words[at].offset != HeadOffset
            {
                words.add(at)
            }

            at = .graph.words[at].next
        }
    }

    // Returns whether a region is the code of a closure, which never ends.
    private mtd const isCode(region: u32)->bool => .graph.regions[region].flags == .Fixed and .graph.regions[region].firstCode != NoValue

    private mtd joinRegions(one, other: u32)
    {
        let isNear = .ways.isNear[one] or .ways.isNear[other]
        let isRead = .ways.isRead[one] and .ways.isRead[other]
        .graph.unite(one, other)
        .joinMarks(one, isNear, isRead)
    }

    private mtd tieTargets(first, second: u32)
    {
        let one   = .graph.find(first)
        let other = .graph.find(second)
        .graph.steps += 1
        if not .ways.isRead[first] and not .ways.isRead[one] or
           one == other or .graph.isFixed(one) or .graph.isFixed(other) or .isCode(one) or .isCode(other)
        {
            return
        }

        let isWritten = .graph.regions[one].flags != .Zero and .graph.regions[one].flags != .Fixed
        if isWritten
        {
            // Something was written there by the result: the place has it too.
            .joinRegions(one, other)
            return
        }

        if not isFirstWay(ref .ways.known, ~one, ~other, 0, 0)
        {
            return
        }

        if .ways.known.contains(keyOfWay(~other, ~one, 0, 0)) and .graph.regions[one].type == .graph.regions[other].type
        {
            // Each one can be the other: what ends one ends the other, and nothing tells them apart any more.
            .joinRegions(one, other)
            return
        }

        .graph.putInside(one, {kind: .Inside, region: other, first: 0, size: WholeSize})
        .graph.regions[.graph.find(one)].isLoose = true
        if .ways.isNear[.graph.find(other)] and not .ways.isNear[.graph.find(one)]
        {
            .ways.changes += 1
            .addNear(one)
            .spreadNear()
        }

        if .countRead(.graph.find(one)) != 0
        {
            .ways.pairs.add({one, other, 0, WholeSize})
        }
    }
}

private func keyOfWay(region, place: u32, first, size: u64)->u64 => mixed(mixed(cast(u64, region) << 32 | place, first), size)

// Returns whether a way was not followed yet, and remembers it.
private func isFirstWay(known: *MarkTable, region, place: u32, first, size: u64)->bool
{
    let key = keyOfWay(region, place, first, size)
    if known.contains(key)
    {
        return false
    }

    known.set(key, 1)
    return true
}
