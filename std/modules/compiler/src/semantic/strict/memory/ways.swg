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
    known:   MarkTable         // By the two regions of a tie: when it was made
    own:     Array!{u32}       // Addresses of the region being looked at
    reads:   u64               // Regions that the code reads
    others:  Array!{u32}       // Those of the place that it can be
    met:     MarkTable         // Regions of the list being made
    ownedOf: MarkTable         // By a part of a place: the first type of what it owns, in `groups`
    groups:  Array!{WayGroup}
    groupOf: MarkTable         // By type, for the place being read
    items:   Array!{WayItem}
    isRead:  Array!{bool}      // By region: the code has its address, or the one of something that it leads to
    isNear:  Array!{bool}      // By region: it can be a part of a place that only the function reaches
    ownerOf: Array!{u32}       // By region: the first that owns it, in `owners`
    owners:  Array!{WayOwner}
    queue:   Array!{u32}
    isGiven: Array!{bool}      // By region: a call can read it by one of its arguments
    given:   Array!{u32}       // Those whose addresses are still to be followed

    nearOf:    MarkTable               // By region and its first link: its places in `nearLinks`
    nearLinks: Array!{RegionLink}
    nearFrom:  u64                     // Those of the region being looked at
    nearUntil: u64
    changes:   u64                     // Of the regions that are near
}

impl MemoryChecker
{
    // Finds what each region that a call found can be, and ties what its addresses show.
    private mtd tieWays()
    {
        let ways = ref .ways
        ways.nearOf.clear()
        ways.nearLinks.clear()
        ways.changes = 0
        ways.known.clear()
        .forgetLists()
        .graph.trim()

        // Most functions have no such region.
        var hasWays = false
        for ref region, i in .graph.regions where .graph.ups[i] == i and region.isLoose and .graph.hasWords(cast(u32, i))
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
            .tieCover()
            .tieCasts()
            .tieWritten()
        }
    }

    // Forgets the lists that the ways made.
    private mtd forgetLists()
    {
        let ways = ref .ways
        ways.ownedOf.clear()
        ways.groups.clear()
        ways.items.clear()
    }

    // Tells whether an address of a region shows something that the code has an address of.
    private mtd const leadsToRead(region: u32)->bool
    {
        var at = .graph.regions[region].firstWord
        while at != NoValue
        {
            let target = .graph.find(.graph.words[at].target)
            if .graph.words[at].use != .None and (.ways.isRead[target] or .ways.isGiven[target])
            {
                return true
            }

            at = .graph.words[at].next
        }

        return false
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
            let place = .graph.find(link.region)
            if link.kind == .Inside and ways.isNear[place] and (.graph.regions[place].isLoose or .hasOther(place))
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
        .addGiven()
    }

    // Finds what the arguments of the calls lead to: a function called reads there what this one never does.
    private mtd addGiven()
    {
        let ways = ref .ways
        let code = unwrap .code
        reset(ref ways.isGiven, .graph.regions.count, false)
        ways.given.clear()
        for ref inst, i in code.code where inst.op == .Call or inst.op == .CallIndirect
        {
            let callee = .callees[i]
            if callee != NoValue and .signatures!.of(callee).isRuntime
            {
                continue
            }

            for value in rangeOf(ref code.arguments, inst.b, inst.imm) where .regionOf[value] != NoValue
            {
                .addGivenRegion(.regionOf[value])
            }
        }

        .spreadGiven()
    }

    private mtd addGivenRegion(region: u32)
    {
        let found = .graph.find(region)
        if not .ways.isGiven[found]
        {
            .ways.isGiven[found] = true
            .ways.given.add(found)
        }
    }

    private mtd spreadGiven()
    {
        let ways = ref .ways
        while not ways.given.isEmpty()
        {
            var word = .graph.regions[ways.given.popBack()].firstWord
            .graph.steps += 1
            while word != NoValue
            {
                let item = .graph.words[word]
                word = item.next
                if item.use != .None
                {
                    .addGivenRegion(item.target)
                }
            }
        }
    }

    // Finds the places that only the function reaches, and those that can be a part of one. The events look by type at the others.
    private mtd findNear()
    {
        let ways  = ref .ways
        let count = .graph.regions.count
        reset(ref ways.isNear, count, false)
        reset(ref ways.ownerOf, count, NoValue)
        ways.owners.clear()
        for ref region, i in .graph.regions where .graph.ups[i] == i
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

        for i in count where .graph.ups[i] == i and .outside[i] == OnlyLocal and .graph.hasWords(cast(u32, i))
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
    private mtd joinMarks(region: u32, isNear, isRead, isGiven: bool)
    {
        let ways  = ref .ways
        let found = .graph.find(region)
        ways.changes += 1
        ways.isNear[found] = isNear
        ways.isRead[found] = isRead
        ways.isGiven[found] = ways.isGiven[found] or isGiven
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
    private mtd groupOwned(place: u32, first, size: u64)->u32
    {
        let ways  = ref .ways
        let key   = mixed(mixed(place, first), size)
        let known = ways.ownedOf.find(key)
        if known != Swag.U64.Max
        {
            return cast(u32, known)
        }

        .listWords(place, ref ways.others)
        .graph.steps += ways.others.count
        ways.met.clear()
        ways.groupOf.clear()
        var result = NoValue
        for index in ways.others where .graph.words[index].use == .Owned or .graph.words[index].use == .Unknown
        {
            let word   = .graph.words[index]
            let target = .graph.find(word.target)
            if ways.met.contains(target) or not meets(word.offset, 8, first, size)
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

        ways.ownedOf.set(key, result)
        return result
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
        let isGiven = .ways.isGiven[one] or .ways.isGiven[other]
        .graph.unite(one, other)
        .joinMarks(one, isNear, isRead, isGiven)
    }

    private mtd tieTargets(first, second: u32)
    {
        let one   = .graph.find(first)
        let other = .graph.find(second)
        .graph.steps += 1
        let isRead = .ways.isRead[first] or .ways.isRead[one]
        if not isRead and not .ways.isGiven[first] and not .ways.isGiven[one] or
           one == other or .graph.isFixed(one) or .graph.isFixed(other) or .isCode(one) or .isCode(other)
        {
            return
        }

        if not isRead
        {
            // The code has no address of it. Only a call can read it there.
            if .ways.known.contains(mixed(one, other))
            {
                return
            }

            .ways.known.set(mixed(one, other), .graph.clock)
            .graph.readTies.add({one, other})
            return
        }

        let isWritten = .graph.regions[one].flags != .Zero and .graph.regions[one].flags != .Fixed
        if isWritten
        {
            // Something was written there by the result: the place has it too.
            .joinRegions(one, other)
            return
        }

        let key   = mixed(one, other)
        let known = .ways.known.find(key)
        if known != Swag.U64.Max and Math.max(.graph.regions[one].changed, .graph.regions[other].changed) <= known
        {
            return
        }

        .ways.known.set(key, .graph.clock)

        if .ways.known.contains(mixed(other, one)) and .graph.regions[one].type == .graph.regions[other].type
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
