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

// Something that the code writes in a place that a call found, by the number of its store.
private struct WayStore
{
    region: u32
    first:  u64
    store:  u32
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
        others:  Array!{u32}       // Those of the place that it can be
        firstOf: MarkTable         // First of these for each offset, or each type
        nextOf:  Array!{u32}       // The next one with the same
        loose:   Array!{u32}       // Those that can be any
        told:    MarkTable         // Stores that are in `stores`, by where and what they write
        isRead:  Array!{bool}      // By region: the code has its address, or the one of something that it leads to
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
        ways.known.clear()
        ways.nearOf.clear()
        ways.nearLinks.clear()
        ways.changes = 0
        ways.isMore  = false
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

        // What is written reaches the places of a region that was only tied to them after it, so this goes on until nothing new comes.
        var known = Swag.U64.Max
        while (ways.isMore or known != ways.known.count) and not .graph.isOver()
        {
            if ways.isMore
            {
                // The ways that were followed did not look at what is read since.
                ways.isMore = false
                ways.known.clear()
            }

            known = ways.known.count
            .addWays()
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

    // Starts from what each region that a call found can be, when the code reads something behind its addresses.
    private mtd addWays()
    {
        for ref region, i in .graph.regions where region.up == i and region.isLoose and .hasRead(cast(u32, i))
        {
            var at = region.firstLink
            while at != NoValue
            {
                let link = ref .graph.links[at]
                if link.kind == .Inside
                {
                    .graph.steps += 1
                    .ways.pairs.add({cast(u32, i), link.region, link.first, link.size})
                }

                at = link.next
            }
        }
    }

    // Returns whether the code has an address of something that a region leads to.
    private mtd const hasRead(region: u32)->bool
    {
        var at = .graph.regions[region].firstWord
        while at != NoValue
        {
            if .graph.words[at].use != .None and .ways.isRead[.graph.find(.graph.words[at].target)]
            {
                return true
            }

            at = .graph.words[at].next
        }

        return false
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
            else if isFirstWay(ref ways.known, pair.region, pair.place, pair.first, pair.size)
            {
                .tieWords(ref pair)
            }
        }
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
            if link.kind == .Inside and ways.isNear[.graph.find(link.region)]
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
                let isNear = ways.isNear[target] or ways.isNear[from]
                let isRead = ways.isRead[target] and ways.isRead[from]
                .joinWord(index, place, source, shift)
                .joinMarks(word.target, isNear, isRead)
                ways.pairs.add({word.target, source, 0, WholeSize})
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
        let ways = ref .ways
        .listWords(pair.place, ref ways.others)

        // The region can also be something that the place owns.
        let type = .graph.regions[pair.region].type
        for other in ways.others where .graph.words[other].use == .Owned or .graph.words[other].use == .Unknown
        {
            let word   = .graph.words[other]
            let target = .graph.find(word.target)
            let held   = .graph.regions[target].type
            if meets(word.offset, 8, pair.first, pair.size) and
               target != pair.region and
               (type == Native.Invalid or held == Native.Invalid or .types.holds(held, type) or .types.ownsInside(held, type))
            {
                ways.pairs.add({pair.region, target, 0, WholeSize})
            }
        }

        .followPlace(pair)

        // The events look by type at what others reach.
        if .outside[pair.place] != OnlyLocal or ways.others.isEmpty()
        {
            return
        }

        .listWords(pair.region, ref ways.own)
        .graph.steps += ways.own.count + ways.others.count
        let isExact = .isWhole(pair)
        .sortWords(pair, isExact)
        for index in ways.own
        {
            let word   = .graph.words[index]
            let target = isExact or type == Native.Invalid or word.offset == AnyOffset ? Native.Invalid : .types.wordAt(type, word.offset).target
            if (isExact ? word.offset == AnyOffset : target == Native.Invalid)
            {
                for other in ways.others where .isSameWord(pair, isExact, word.offset, .graph.words[other].offset, .typeShown(other))
                {
                    .tieTargets(word.target, .graph.words[other].target)
                }

                continue
            }

            for other in ways.loose where isExact or .isSameWord(pair, false, word.offset, .graph.words[other].offset, .typeShown(other))
            {
                .tieTargets(word.target, .graph.words[other].target)
            }

            let first = ways.firstOf.find(isExact ? word.offset : cast(u64, target))
            var next  = first == Swag.U64.Max ? NoValue : cast(u32, first)
            while next != NoValue
            {
                .tieTargets(word.target, .graph.words[ways.others[next]].target)
                next = ways.nextOf[next]
            }
        }
    }

    // Goes to the places that a place can itself be a part of, where its addresses are.
    private mtd followPlace(pair: *const WayPair)
    {
        // Which part of the place it is only matters when another region stands for the same place.
        let ways    = ref .ways
        let key     = keyOfWay(pair.region, ~pair.place, 0, 0)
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

    // Gets ready to find the addresses of a place by their offset, or by their type when nothing tells the offset.
    private mtd sortWords(pair: *const WayPair, isExact: bool)
    {
        let ways = ref .ways
        let held = .graph.regions[pair.place].type
        ways.firstOf.clear()
        ways.loose.clear()
        ways.nextOf.resize(ways.others.count)
        for other, i in ways.others
        {
            let offset = .graph.words[other].offset
            ways.nextOf[i] = NoValue
            if offset == AnyOffset or not isExact and held == Native.Invalid
            {
                ways.loose.add(other)
                continue
            }

            if not isExact and not meets(offset, 8, pair.first, pair.size)
            {
                continue
            }

            let key   = isExact ? offset : cast(u64, .types.wordAt(held, offset).target)
            let first = ways.firstOf.find(key)
            ways.nextOf[i] = first == Swag.U64.Max ? NoValue : cast(u32, first)
            ways.firstOf.set(key, i)
        }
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

        if .graph.regions[one].flags != .Zero and .graph.regions[one].flags != .Fixed
        {
            // Something was written there by the result: the place has it too.
            let isNear = .ways.isNear[one] or .ways.isNear[other]
            let isRead = .ways.isRead[one] and .ways.isRead[other]
            .graph.unite(one, other)
            .joinMarks(one, isNear, isRead)
            return
        }

        if not isFirstWay(ref .ways.known, ~one, ~other, 0, 0)
        {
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

        if .hasRead(.graph.find(one))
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
