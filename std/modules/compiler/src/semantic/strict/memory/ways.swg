#global internal
#global namespace Semantic

using Core

// Ties the addresses that a place found by a call has to those of the places that it can be.
//
// When several ways lead to the type of a result, the result is a part of each place that they lead to, with addresses of its own. What such
// an address shows is then what the same address of one of these places shows. Without this, the end of a local would leave the views
// that were taken by a field of the result.

// Stands for a place that a region can be, and where.
struct WayPair
{
    region: u32     // That a call found
    place:  u32     // That it can be, or be a part of
    first:  u64     // Which part of the place, or [[Compiler.Semantic.AnyOffset]]
    size:   u64
}

// Holds a region that owns another one.
struct WayOwner
{
    region: u32
    next:   u32     // Next one that owns the same
}

// Holds the addresses of a place in the order that a search wants, as long as the place has no other one.
struct WaySorted
{
    first:      u32     // Of all of them in `entries`
    after:      u32
    firstOwn:   u32     // Those that own what they show, and those that can, in `owned`
    afterOwn:   u32
    time:       u32      // When they were read
    hasLoose:   bool     // One of them can be at any offset, or show any type
}

struct WayEntry
{
    word:    u32
    next:    u32      // Next one with the same offset, or the same type
    isLoose: bool     // It can be at any offset, or show any type
}

// Holds what a place owns of one type.
struct WayGroup
{
    type:  TypeId
    first: u32     // In `items`
    next:  u32     // Next type of the same place
}

struct WayItem
{
    target: u32
    next:   u32
}

// Holds what [[Compiler.Semantic.MemoryChecker.tieWays]] has to look at.
struct WayTable
{
    known:   MarkTable         // Ways that were already followed, and when for those of a store
    changed: Array!{u32}       // By region: when it, or what its addresses show, last became something else, as this time began
    own:     Array!{u32}       // Addresses of the region being looked at
    reads:   u64               // Regions that the code reads
    others:  Array!{u32}       // Those of the place that it can be
    sorted:  Array!{WaySorted}
    entries: Array!{WayEntry}
    owned:   Array!{u32}
    met:     MarkTable         // Regions of the list being made
    fitsOf:  MarkTable
    groups:  Array!{WayGroup}
    groupOf: MarkTable         // By type, for the place being read
    items:   Array!{WayItem}
    sortOf:  MarkTable         // By place, and by what its addresses are: its number in `sorted`
    firstOf: MarkTable         // By this number, and by offset or type: the first of them in `entries`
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
}

impl MemoryChecker
{
    // Follows each region that a call found, and then what its addresses show.
    private mtd tieWays()
    {
        let ways = ref .ways
        ways.nearOf.clear()
        ways.nearLinks.clear()
        ways.changes = 0
        ways.known.clear()
        .cover.tied.clear()
        .written.joined.clear()
        reset(ref ways.changed, .graph.regions.count, 0_u32)
        .forgetLists()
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

        // What is tied leads further, and what is written reaches the places that a region was only tied to after it. Each turn finds the
        // sets again and only adds ties, so this ends, with the same ties whatever the order.
        var state = Swag.U64.Max
        while not .graph.isOver()
        {
            let now = mixed(mixed(mixed(.graph.unions, .graph.links.count), ways.reads), ways.changes)
            if now == state
            {
                break
            }

            state = now
            .forgetLists()
            .findChanged()
            .tieCover()
            .tieWritten()
        }
    }

    // Finds when each region, or what its addresses show, last became something else.
    private mtd findChanged()
    {
        let ways = ref .ways
        for ref region, i in .graph.regions where region.up == i
        {
            var last = region.changed
            var at   = region.firstWord
            while at != NoValue
            {
                last = Math.max(last, .graph.regions[.graph.find(.graph.words[at].target)].changed)
                at   = .graph.words[at].next
            }

            ways.changed[i] = last
        }

        .graph.steps += .graph.regions.count
    }




    // Forgets the lists that the ways made.
    private mtd forgetLists()
    {
        let ways = ref .ways
        ways.sorted.clear()
        ways.entries.clear()
        ways.owned.clear()
        ways.sortOf.clear()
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
            .graph.touch(found)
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
            .graph.touch(found)
            .ways.reads += 1
            .ways.queue.add(found)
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
        var sorted = WaySorted{first: cast(u32, ways.entries.count), firstOwn: cast(u32, ways.owned.count), time: .graph.clock}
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

        let key   = keyOfWay(~one, ~other, 0, 0)
        let known = .ways.known.find(key)
        if known != Swag.U64.Max and Math.max(.graph.regions[one].changed, .graph.regions[other].changed) <= known
        {
            return
        }

        .ways.known.set(key, .graph.clock)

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
    }
}

private func keyOfWay(region, place: u32, first, size: u64)->u64 => mixed(mixed(cast(u64, region) << 32 | place, first), size)

// Returns whether a way was not followed yet, and remembers it.
private func isFirstWay(known: *MarkTable, region, place: u32, first, size: u64)->bool
{
    return known.add(keyOfWay(region, place, first, size), 1)
}
