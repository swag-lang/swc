#global internal
#global namespace Semantic

using Core

// Finds what the regions that a call found can be, all of them at once.
//
// A region that is inside a place is inside each place that this one is inside, and it can be what such a place owns. That is one question
// of what leads where, so each part of a place has one set of regions, with one bit for each, and a set goes along a link in one step
// whatever the number of regions in it. Nothing is tied before all the sets are known: they only grow, and their end does not depend on
// the order. Each address of a place is then tied once to those of the regions that can have it.

// Stands for a part of a place, and for the regions that can be there.
private struct CoverPart
{
    place:    u32     // In `places`
    first:    u64
    size:     u64
    next:     u32     // Next part of the same place
    set:      u64     // Its regions
    fresh:    u64     // Those that did not go further yet
    isQueued: bool
}

private struct CoverPlace
{
    region:    u32
    bit:       u32     // Its own number, or `NoValue`
    firstPart: u32
    set:       u64     // The regions of all its parts
}

// Holds what an address of a region shows, with the number of this region.
private struct CoverShown
{
    bit:    u32
    target: u32
    next:   u32
}

// Holds the regions that have an address of one kind.
private struct CoverKind
{
    first: u32     // In `shown`
    set:   u64
}

// Holds the regions of one type.
private struct CoverType
{
    type: TypeId
    set:  u64
}

struct WayCover
{
    private
    {
        width:   u64                // Words of a set
        bits:    Array!{u64}        // The sets, one after the other
        regions: Array!{u32}        // By bit
        bitOf:   Array!{u32}        // By region
        placeOf: Array!{u32}        // By region: its number in `places`
        places:  Array!{CoverPlace}
        parts:   Array!{CoverPart}
        partOf:  MarkTable
        queue:   Array!{u32}
        types:   Array!{CoverType}
        typeOf:  MarkTable
        fitOf:   MarkTable          // By type of what a place owns: the regions that it can be
        shown:   Array!{CoverShown}
        kinds:   Array!{CoverKind}
        kindOf:  MarkTable
    }
}

private const KindFree  = 0_u64     // An address that can be any other
private const KindBlank = 1_u64     // One of a type that is not known
private const KindPlain = 2_u64     // Any other
private const KindTyped = 3_u64     // One of a given type
private const KindAt    = 4_u64     // One at a given offset of a given type
private const KindIn    = 5_u64     // Any one of a given type

private func kindKey(kind, type: u64, offset: u64 = 0)->u64 => mixed(mixed(kind, type), offset)

impl WayCover
{
    private mtd addSet()->u64
    {
        let result = .bits.count
        for .width
        {
            .bits.add(0)
        }

        return result
    }

    private mtd putBit(set: u64, bit: u32)
    {
        .bits[set + (bit >> 6)] |= 1_u64 << (bit & 63)
    }

    private mtd const hasBit(set: u64, bit: u32)->bool => .bits[set + (bit >> 6)] >> (bit & 63) & 1 != 0

    private mtd const isShared(set, other: u64)->bool
    {
        for i in .width where .bits[set + i] & .bits[other + i] != 0
        {
            return true
        }

        return false
    }

    private mtd placeFor(region: u32)->u32
    {
        if .placeOf[region] == NoValue
        {
            .placeOf[region] = cast(u32, .places.count)
            let set = .addSet()
            .places.add({region, .bitOf[region], NoValue, set})
        }

        return .placeOf[region]
    }

    private mtd partFor(region: u32, first, size: u64)->u32
    {
        let key   = mixed(mixed(region, first), size)
        let known = .partOf.find(key)
        if known != Swag.U64.Max
        {
            return cast(u32, known)
        }

        let place  = .placeFor(region)
        let result = cast(u32, .parts.count)
        let set    = .addSet()
        let fresh  = .addSet()
        .parts.add({place, first, size, .places[place].firstPart, set, fresh, false})
        .places[place].firstPart = result
        .partOf.set(key, result)
        return result
    }

    // Gives the regions of a set to a part, those of `mask` only when there is one.
    private mtd give(part: u32, set, mask: u64, isNear: bool)
    {
        let item  = .parts[part]
        let bit   = .places[item.place].bit
        var isNew = false
        for i in .width
        {
            var added = .bits[set + i] & ~.bits[item.set + i]
            if mask != Swag.U64.Max
            {
                added &= .bits[mask + i]
            }

            // Nothing is inside itself.
            if bit != NoValue and bit >> 6 == i
            {
                added &= ~(1_u64 << (bit & 63))
            }

            if added != 0
            {
                .bits[item.set + i]   |= added
                .bits[item.fresh + i] |= added
                isNew = true
            }
        }

        if isNew and isNear and not item.isQueued
        {
            .parts[part].isQueued = true
            .queue.add(part)
        }
    }

    private mtd addShown(key: u64, bit, target: u32)
    {
        let known = .kindOf.find(key)
        var kind  = cast(u32, known)
        if known == Swag.U64.Max
        {
            kind = cast(u32, .kinds.count)
            let set = .addSet()
            .kinds.add({NoValue, set})
            .kindOf.set(key, kind)
        }

        let first = .kinds[kind].first
        if first != NoValue and .shown[first].bit == bit and .shown[first].target == target
        {
            return
        }

        .shown.add({bit, target, first})
        .kinds[kind].first = cast(u32, .shown.count) - 1
        .putBit(.kinds[kind].set, bit)
    }
}

impl MemoryChecker
{
    // Ties the addresses of each place to those of the regions that can be there.
    private mtd tieCover()
    {
        let cover = ref .cover
        cover.bits.clear()
        cover.regions.clear()
        cover.places.clear()
        cover.parts.clear()
        cover.partOf.clear()
        cover.queue.clear()
        cover.types.clear()
        cover.typeOf.clear()
        cover.fitOf.clear()
        cover.shown.clear()
        cover.kinds.clear()
        cover.kindOf.clear()
        for ref region, i in .graph.regions where region.up == i and region.isLoose and .countRead(cast(u32, i)) != 0
        {
            cover.regions.add(cast(u32, i))
        }

        .graph.steps += .graph.regions.count
        if cover.regions.isEmpty()
        {
            return
        }

        cover.width = cover.regions.count + 63 >> 6
        reset(ref cover.bitOf, .graph.regions.count, NoValue)
        reset(ref cover.placeOf, .graph.regions.count, NoValue)
        for region, bit in cover.regions
        {
            cover.bitOf[region] = cast(u32, bit)
        }

        for region, bit in cover.regions
        {
            .readShownBy(region, cast(u32, bit))
        }

        .spreadCover()
        for i in cover.places.count where not .graph.isOver()
        {
            .tiePlace(cover.places[i])
        }
    }

    // Reads what the addresses of a region show, by each kind of address that a place can have for them.
    private mtd readShownBy(region, bit: u32)
    {
        let cover = ref .cover
        let type  = .graph.regions[region].type
        let known = cover.typeOf.find(type)
        var index = known
        if known == Swag.U64.Max
        {
            index = cover.types.count
            let set = cover.addSet()
            cover.types.add({type, set})
            cover.typeOf.set(type, index)
        }

        cover.putBit(cover.types[index].set, bit)
        .listWords(region, ref .ways.own)
        .graph.steps += .ways.own.count
        for i in .ways.own
        {
            let word   = .graph.words[i]
            let target = .graph.find(word.target)
            if not .ways.isRead[word.target] and not .ways.isRead[target]
            {
                continue
            }

            if type == Native.Invalid or word.offset == AnyOffset
            {
                cover.addShown(KindFree, bit, target)
            }
            else
            {
                let shown = .types.wordAt(type, word.offset).target
                cover.addShown(shown == Native.Invalid ? KindBlank : KindPlain, bit, target)
                cover.addShown(shown == Native.Invalid ? KindBlank : kindKey(KindTyped, shown), bit, target)
            }

            if type != Native.Invalid
            {
                cover.addShown(kindKey(KindAt, type, word.offset), bit, target)
                cover.addShown(kindKey(KindIn, type), bit, target)
            }
        }
    }

    // Finds the regions of each part, until none receives another one.
    private mtd spreadCover()
    {
        let cover = ref .cover
        let one   = cover.addSet()
        for region, bit in cover.regions
        {
            for i in cover.width
            {
                cover.bits[one + i] = 0
            }

            cover.putBit(one, cast(u32, bit))
            var at = .graph.regions[region].firstLink
            while at != NoValue
            {
                let link = .graph.links[at]
                at = link.next
                .graph.steps += 1
                if link.kind == .Inside
                {
                    .givePart(link.region, link.first, link.size, one, Swag.U64.Max)
                }
            }
        }

        let further = cover.addSet()
        let fresh   = cover.addSet()
        while not cover.queue.isEmpty()
        {
            let index = cover.queue.popBack()
            cover.parts[index].isQueued = false
            let part  = cover.parts[index]
            let place = cover.places[part.place]
            var isFurther = false
            for i in cover.width
            {
                let added = cover.bits[part.fresh + i]
                cover.bits[part.fresh + i] = 0
                cover.bits[fresh + i]      = added
                cover.bits[further + i]    = added & ~cover.bits[place.set + i]
                cover.bits[place.set + i] |= added
                isFurther = isFurther or cover.bits[further + i] != 0
            }

            // Which part of the place it is only matters when another region stands for the same place.
            var at = .graph.regions[place.region].firstLink
            while at != NoValue
            {
                let link = .graph.links[at]
                at = link.next
                .graph.steps += 1
                if link.kind == .Same
                {
                    .givePart(link.region, part.first, part.size, fresh, Swag.U64.Max)
                }
                else if link.kind == .Inside and isFurther
                {
                    .givePart(link.region, link.first, link.size, further, Swag.U64.Max)
                }
            }

            // The region can also be something that the place owns.
            let pair  = WayPair{place.region, place.region, part.first, part.size}
            var group = .groupOwned(ref pair, .sortWords(place.region, false))
            while group != NoValue
            {
                let kind = .ways.groups[group]
                let fits = .fitsFor(kind.type)
                group = kind.next
                if not cover.isShared(fresh, fits)
                {
                    continue
                }

                var item = kind.first
                while item != NoValue
                {
                    .givePart(.ways.items[item].target, 0, WholeSize, fresh, fits)
                    item = .ways.items[item].next
                }
            }
        }
    }

    private mtd givePart(place: u32, first, size, set, mask: u64)
    {
        let region = .graph.find(place)
        .graph.steps += 1
        .cover.give(.cover.partFor(region, first, size), set, mask, .ways.isNear[region])
    }

    // Returns the regions whose type can be what something of this type is or owns.
    private mtd fitsFor(type: TypeId)->u64
    {
        let cover = ref .cover
        let known = cover.fitOf.find(type)
        if known != Swag.U64.Max
        {
            return known
        }

        let result = cover.addSet()
        for item in cover.types
        {
            .graph.steps += 1
            if item.type == Native.Invalid or type == Native.Invalid or .types.holds(type, item.type) or .types.ownsInside(type, item.type)
            {
                for i in cover.width
                {
                    cover.bits[result + i] |= cover.bits[item.set + i]
                }
            }
        }

        cover.fitOf.set(type, result)
        return result
    }

    // Ties the addresses of a place that only the function reaches. The events look by type at what others reach.
    private mtd tiePlace(place: CoverPlace)
    {
        let cover = ref .cover
        if .outside[place.region] != OnlyLocal
        {
            return
        }

        let held  = .graph.regions[place.region].type
        let same  = held == Native.Invalid ? Swag.U64.Max : cover.typeOf.find(held)
        let exact = cover.addSet()
        let other = cover.addSet()
        if same != Swag.U64.Max
        {
            // One that starts where the place starts and has its type has the same addresses at the same offsets.
            var part = place.firstPart
            while part != NoValue
            {
                let item = cover.parts[part]
                for i in cover.width where item.first == 0
                {
                    cover.bits[exact + i] |= cover.bits[item.set + i] & cover.bits[cover.types[same].set + i]
                }

                part = item.next
            }
        }

        var words: Array!{u32}
        .listWords(place.region, ref words)
        .graph.steps += words.count
        for index in words where not .graph.isOver()
        {
            let word = .graph.words[index]
            if same != Swag.U64.Max
            {
                .tieKind(kindKey(word.offset == AnyOffset ? KindIn : KindAt, held, word.offset == AnyOffset ? 0_u64 : word.offset), exact, index)
                if word.offset != AnyOffset
                {
                    .tieKind(kindKey(KindAt, held, AnyOffset), exact, index)
                }
            }

            let isLoose = held == Native.Invalid or word.offset == AnyOffset
            let shown   = isLoose ? Native.Invalid : .types.wordAt(held, word.offset).target
            for i in cover.width
            {
                cover.bits[other + i] = 0
            }

            var part = place.firstPart
            while part != NoValue
            {
                let item = cover.parts[part]
                part = item.next
                .graph.steps += 1
                if meets(word.offset, 8, item.first, item.size)
                {
                    for i in cover.width
                    {
                        let whole = item.first == 0 and same != Swag.U64.Max ? cover.bits[cover.types[same].set + i] : 0_u64
                        cover.bits[other + i] |= cover.bits[item.set + i] & ~whole
                    }
                }
            }

            .tieKind(KindFree, other, index)
            if not isLoose
            {
                .tieKind(shown == Native.Invalid ? KindBlank : kindKey(KindTyped, shown), other, index)
                continue
            }

            .tieKind(KindPlain, other, index)

            // Nothing tells the type of the place. When its address leads to such regions, the region is there, and not in the place itself.
            let type = cover.typeOf.find(.typeShown(index))
            for i in cover.width where type != Swag.U64.Max
            {
                cover.bits[other + i] &= ~cover.bits[cover.types[type].set + i]
            }

            .tieKind(KindBlank, other, index)
        }
    }

    // Ties an address to those of one kind of the regions of a set.
    private mtd tieKind(key, set: u64, word: u32)
    {
        let cover = ref .cover
        let known = cover.kindOf.find(key)
        .graph.steps += 1
        if known == Swag.U64.Max or not cover.isShared(set, cover.kinds[known].set)
        {
            return
        }

        var at = cover.kinds[known].first
        while at != NoValue
        {
            let item = cover.shown[at]
            at = item.next
            .graph.steps += 1
            if cover.hasBit(set, item.bit)
            {
                .tieTargets(item.target, .graph.words[word].target)
            }
        }
    }
}
