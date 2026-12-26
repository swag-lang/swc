#global internal
#global namespace Semantic

using Core

// The views that a function has of hidden storage, and the calls that end them.
//
// The first time that a function is judged, nothing is known to end silently: it only notes the fields that it takes as such. The second time,
// only the fields that some function ends silently are looked for.

// Holds a part of an object that a function has a view of, and that another function ends from an object that hides it.
struct HeldPlace
{
    place:     MemoryPlace
    owners:    u32               // The types of these objects, in [[NearHiders.ends]] plus one
    firstLink: u32 = NoValue     // The links that put a view there, in [[MemoryChecker.heldLinks]]
}

// Refers to a link that puts a view in such a part.
struct HeldLink
{
    region: u32     // The one inside
    link:   u32
    next:   u32
}

// Refers to a call that ends some of these parts.
struct HeldEnd
{
    key:   u64     // Of the parts
    event: u64
}

// Holds the hidden fields around each region of a function, among those that another function ends silently.
struct NearHiders
{
    fields:  Array!{SelfPlace}     // The fields that the function meets, whose number is a bit in each mask
    numbers: MarkTable             // These numbers
    ofParts: Array!{u32}           // Those of the fields that each part of a type goes through
    parts:   MarkTable             // By type and part: its numbers there
    ofLinks: Array!{u64}           // By link: the same
    unknown: Array!{bool}          // By link: some of its fields are not known
    masks:   Array!{u64}           // By region, `width` numbers for each
    width:   u64
    isFar:   Array!{bool}          // By region: some of the objects around it are not known
    orders:  Array!{u32}           // By region, for the walk: when it was met, or zero
    lows:    Array!{u32}           // The first one met of those that it leads to
    isOpen:  Array!{bool}          // It waits for the ones that lead back to it
    waiting: Array!{u32}
    path:    Array!{NearStep}
    set:     Array!{u64}           // The fields under judgment, one bit for each
    sets:    MarkTable             // By content: the number of a set that was met
    asked:   MarkTable             // By set and field, or type of a view: the types that end it, in the next list plus one, or zero
    ends:    Array!{NearRange}
    owners:  Array!{TypeId}
    fits:    Array!{HeldFit}       // What a set ends in the parts of a type
    fitsOf:  MarkTable             // By set, type and part: these
}

// Holds a part of the objects of a type that a function has a view of.
struct HeldPart
{
    type:  TypeId
    first: u64
    size:  u64
}

// Refers to some elements of a list.
struct NearRange
{
    first: u32
    count: u32
}

// Holds a field that ends in a part of a struct.
struct HeldFit
{
    isWhole: bool     // The field can be anywhere in the part
    first:   u64
    size:    u64
    type:    TypeId
    owners:  u32
}

// Refers to a region that the walk is in, and to the next link to follow.
struct NearStep
{
    region: u32
    link:   u32
}

impl MemoryChecker
{
    // Finds the calls that can come back to the module, and ends at each one the views of hidden storage that the function has.
    private mtd readModuleCalls()
    {
        .hasSilentEnd = false
        .shownFrom.clear()
        .shownAround.clear()
        .aroundSeen.clear()
        .regionHides.clear()
        .moduleCalls.clear()
        for ref inst, i in .code!.code where inst.op == .Call or inst.op == .CallHost or inst.op == .CallIndirect
        {
            if .runsModule(cast(u32, i), inst)
            {
                .moduleCalls.add(cast(u32, i))
            }
        }

    }

    // Returns whether the function has a call that can end a view that it has, as far as is known.
    private mtd const canEndHeld()->bool => not .moduleCalls.isEmpty() and
                                            not .program!.checksClauses and
                                            .signatures!.hidden.isAnySilent()

    // Ends at each of these calls the views of hidden storage that the function has. The regions are the last ones.
    private mtd endHeld()
    {
        if not .canEndHeld()
        {
            if not .moduleCalls.isEmpty() and not .program!.checksClauses
            {
                .noteHeld()
            }

            return
        }

        .findNearHiders()
        .heldAt.clear()
        .heldLinks.clear()
        .heldCases.clear()
        .heldLink = NoValue
        var held: Array!{HeldPlace}
        for i in .graph.regions.count where .graph.ups[i] == i and not .graph.regions[i].isEmpty
        {
            var at = .graph.regions[i].firstLink
            while at != NoValue
            {
                let link = ref .graph.links[at]
                let next = link.next
                .graph.steps += 1
                if link.kind == .Inside and not .isToldWhole(link)
                {
                    .addHeld(cast(u32, i), at, ref held)
                }

                at = next
            }
        }

        // The value of a union is in the object itself: no link tells that an address leads there.
        .heldLink = NoValue
        for i in .graph.regions.count where .hasUnionAt(cast(u32, i))
        {
            .addHeldUnions(cast(u32, i), ref held)
        }

        var ends: Array!{HeldEnd}
        for at in .moduleCalls where not held.isEmpty() and not .isTrusted[at] and not .graph.isOver()
        {
            .endAt(at, ref held, ref ends)
        }
    }

    // Ends the held parts that a call can find. Several calls often end the same ones.
    private mtd endAt(at: u32, held: *const Array!{HeldPlace}, ends: *Array!{HeldEnd})
        where ends ends
    {
        var found: Array!{u32}
        var key:   u64
        .ownersFound.clear()
        .readFoundBy(at)
        for ref item, i in held
        {
            .graph.steps += 1
            if .canFindAny(at, item)
            {
                found.add(cast(u32, i))
                key = mixed(key, i + 1)
            }
        }

        if found.isEmpty()
        {
            return
        }

        for ref known in ends where known.key == key
        {
            var event = .events[known.event]
            event.at     = at
            event.callee = .callees[at]
            .events.add(event)
            return
        }

        var event = MemoryEvent{at: at, kind: .Ends, callee: .callees[at], isHidden: true}
        event.place.region = NoValue
        .stamp += 1
        .queue.clear()
        .releasedItems.clear()
        .firstFound     = cast(u32, .foundParts.count)
        event.firstPart = .firstFound
        event.firstCase = cast(u32, .heldCases.count)
        for index in found
        {
            let item  = ref held[index]
            let place = ref item.place
            let step  = MemoryRoot{region: place.region, first: place.first, size: place.size}
            .pushWords(place.region, place.first, place.size, ref event)
            var next = item.firstLink
            while next != NoValue
            {
                let known = .heldLinks[next]
                var back  = .graph.links[known.link]
                back.region = known.region
                next        = known.next
                .graph.steps += 1
                .pushPart(ref step, ref back, place.region, place.type, false)
            }

            if place.type != Native.Invalid and .types.hasUnion(place.type)
            {
                .heldCases.add(deref place)
            }
        }

        event.caseCount = cast(u32, .heldCases.count) - event.firstCase
        .spreadDown(ref event)
        event.partCount = cast(u32, .foundParts.count) - event.firstPart
        ends.add({key, .events.count})
        .events.add(event)
    }

    // Finds the regions that a call can find from its arguments and from the variables of the program.
    private mtd readFoundBy(at: u32)
    {
        let inst = ref .code!.code[at]
        .foundBy.start(.graph.regions.count)
        .isAllFound = inst.op != .Call or .callees[at] == NoValue
        .isOwnFound = true
        if .isAllFound
        {
            return
        }

        // What an argument leads to can be anywhere in what comes from elsewhere, but not in another variable of the function.
        var ways: Array!{u32}
        for ref known in .globalList where .foundBy.add(.graph.find(known.region))
        {
            ways.add(.graph.find(known.region))
        }

        for value in rangeOf(ref .code.arguments, inst.b, inst.imm) where .isAddress(value) and .foundBy.add(.graph.find(.regionOf[value]))
        {
            ways.add(.graph.find(.regionOf[value]))
        }

        while not ways.isEmpty() and not .isAllFound
        {
            let region = ways.popBack()
            let item   = ref .graph.regions[region]
            .graph.steps += 1
            .isOwnFound = .isOwnFound and .reachAtCall(region, at) == OnlyLocal
            .isAllFound = item.isVaried or item.type != Native.Invalid and .types.isOpaque(item.type)
            var word = item.firstWord
            while word != NoValue
            {
                let known = ref .graph.words[word]
                let next  = .graph.find(known.target)
                if known.use != .None and .foundBy.add(next)
                {
                    ways.add(next)
                }

                word = known.next
            }

            for i in .backStart[region] until .backStart[region + 1] where .foundBy.add(.backLinks[i].region)
            {
                ways.add(.backLinks[i].region)
            }
        }
    }

    private mtd hasUnionAt(region: u32)->bool
    {
        let item = ref .graph.regions[region]
        return .graph.ups[region] == region and item.type != Native.Invalid and .types.hasUnion(item.type)
    }

    // Notes the fields that can hide what the function has a view of. It takes them as ended by no function silently.
    //
    // A region that stands for too many objects does not tell them all: what the views show is noted too, and any object that owns it counts.
    private mtd noteHeld()
    {
        let isFar = ref .near.isFar
        reset(isFar, .graph.regions.count, false)
        .queue.clear()
        for i in .graph.regions.count where .graph.ups[i] == i and .graph.regions[i].isVaried and not .isAllKnown(cast(u32, i))
        {
            .addInside(cast(u32, i), .Inside)
        }

        while not .queue.isEmpty()
        {
            let region = .queue.popBack()
            .addInside(region, .Inside)
            .addInside(region, .Same)
        }

        .partsNoted.clear()
        .goalsNoted.clear()
        .ownersFound.clear()
        for i in .graph.regions.count where .graph.ups[i] == i
        {
            let inner = ref .graph.regions[i]
            var at    = inner.firstLink
            while at != NoValue
            {
                let link   = ref .graph.links[at]
                let holder = .graph.find(link.region)
                let item   = ref .graph.regions[holder]
                at = link.next
                .graph.steps += 1
                if link.kind != .Inside
                {
                    continue
                }

                let isTyped = item.type != Native.Invalid and not inner.isLoose
                let isWide  = isFar[holder] or item.isVaried and not .isAllKnown(holder)
                if isWide and not isTyped and not inner.isEmpty and not .isToldWhole(link)
                {
                    if .goalsNoted.add(inner.type, 1)
                    {
                        .heldGoals.add(inner.type)
                    }
                }

                if not item.isVaried
                {
                    .noteHidersIn(item.type, link.first, link.size, isFar[holder])
                    continue
                }

                var known = item.firstType
                while known != NoValue
                {
                    .noteHidersIn(.graph.regionTypes[known].type, link.first, link.size, false)
                    known = .graph.regionTypes[known].next
                }
            }

            if .hasUnionAt(cast(u32, i))
            {
                .noteHidersIn(inner.type, 0, WholeSize, isFar[i])
            }
        }

        for at in .moduleCalls where not .isTrusted[at]
        {
            let callee = .isEnd[at] ? NoValue : .callees[at]
            if .goalsNoted.add((1_u64 << 32) | callee, 1)
            {
                .heldCallees.add(callee)
            }
        }
    }

    // Adds the regions that are inside another one, or the same one, to those around which an object is not known.
    private mtd addInside(region: u32, kind: LinkKind)
    {
        for i in .backStart[region] until .backStart[region + 1] where .backLinks[i].kind == kind
        {
            let inner = .graph.find(.backLinks[i].region)
            .graph.steps += 1
            if not .near.isFar[inner]
            {
                .near.isFar[inner] = true
                .queue.add(inner)
            }
        }
    }

    // Returns whether a region tells the types of all the objects that it stands for. A view of what one without a type hides comes from
    // elsewhere, and a function that gives it shows it.
    private mtd isAllKnown(region: u32)->bool
    {
        let item = ref .graph.regions[region]
        return not item.isVaried or item.firstType != NoValue
    }

    // Returns whether one of the calls of a function that was judged ends silently something that its views show, now that all of it is known.
    // The parts and the types are the ones that it noted, for the places around which it does not know every object.
    mtd isFarEnded(callees: [..] const u32, parts: [..] const HeldPart, goals: [..] const TypeId)->bool
    {
        for goal in goals where .canEndAny(callees, .endersOfAny(goal))
        {
            return true
        }

        for ref part in parts where .canEndAny(callees, .endersOfPart(part))
        {
            return true
        }

        return false
    }

    private mtd canEndAny(callees: [..] const u32, enders: u32)->bool
    {
        if enders == 0
        {
            return false
        }

        let known = .farEnds[enders - 1]
        for callee in callees
        {
            if callee == NoValue
            {
                return true
            }

            for i in known.first until known.first + known.count
            {
                let owner = .farOwners[i]
                let key   = mixed(callee, owner)
                var found = .calleesFind.find(key)
                if found == Swag.U64.Max
                {
                    found = .canFindOwner(callee, owner) ? 1_u64 : 0
                    .calleesFind.set(key, found)
                }

                if found == 1
                {
                    return true
                }
            }
        }

        return false
    }

    // Returns the types whose objects end silently something that a view of a type can show.
    private mtd endersOfAny(goal: TypeId)->u32
    {
        let known = .farAsked.find(goal)
        if known != Swag.U64.Max
        {
            return cast(u32, known)
        }

        let first = .farOwners.count
        for ref item in .signatures!.hidden.allHiders() where .canEndGoal(item, goal)
        {
            .farOwners.add(item.type)
        }

        return .keepFar(goal, first)
    }

    // Does the same for the fields that a part of a type meets.
    private mtd endersOfPart(part: *const HeldPart)->u32
    {
        let key   = mixed(mixed(cast(u64, part.type), part.first), part.size)
        let known = .farAsked.find(key)
        if known != Swag.U64.Max
        {
            return cast(u32, known)
        }

        let first = .farOwners.count
        let types = ref .program!.types
        var step  = SelfPlace{types.plainOf(part.type), part.first == AnyOffset ? 0_u64 : part.first}
        let isAll = part.first == AnyOffset or types.kindOf(step.type) == .Array and part.size > 1
        if .startStruct(ref step)
        {
            .addFarIn(step.type, isAll ? 0_u64 : step.offset, isAll ? WholeSize : part.size)
        }

        return .keepFar(key, first)
    }

    private mtd addFarIn(type: TypeId, first, size: u64)
    {
        let types  = ref .program!.types
        let layout = types.structOf(type)
        for i in layout.firstField until layout.firstField + layout.fieldCount
        {
            let field = ref types.fields[i]
            if not meets(field.offset, types.sizeOf(field.type), first, size)
            {
                continue
            }

            let place = SelfPlace{type, field.offset}
            for ref hider in .signatures!.hidden.hidersOf(types, place)
            {
                .farOwners.add(hider.type)
            }

            var inner = SelfPlace{types.plainOf(field.type), first > field.offset ? first - field.offset : 0_u64}
            let isAll = types.kindOf(inner.type) == .Array and size > 1
            if .startStruct(ref inner)
            {
                .addFarIn(inner.type, isAll ? 0_u64 : inner.offset, isAll ? WholeSize : size)
            }
        }
    }

    private mtd keepFar(key, first: u64)->u32
    {
        if .farOwners.count == first
        {
            .farAsked.set(key, 0)
            return 0
        }

        .farEnds.add(NearRange{cast(u32, first), cast(u32, .farOwners.count - first)})
        .farAsked.set(key, .farEnds.count)
        return cast(u32, .farEnds.count)
    }

    private mtd noteHidersIn(type: TypeId, first, size: u64, isFar: bool)
    {
        if isFar and .goalsNoted.add(mixed(mixed(mixed(cast(u64, type), first), size), 7), 1)
        {
            .heldParts.add(HeldPart{type, first, size})
        }

        let part = .hidersOfPart(type, first, size)
        if part & Swag.U32.Max != 0 and .partsNoted.add(part, 1)
        {
            .hiddenHeld.add(part)
        }
    }

    // Returns whether one of the calls of a function that was judged ends silently what a field hides, among the ones around its views.
    mtd isHeldEnded(callees: [..] const u32, parts: [..] const u64)->bool
    {
        for part in parts where .canEndAny(callees, .endersOfList(part))
        {
            return true
        }

        return false
    }

    // Returns the types of the objects that end silently what one of these fields hides.
    private mtd endersOfList(part: u64)->u32
    {
        let key   = mixed(part, 5)
        let known = .farAsked.find(key)
        if known != Swag.U64.Max
        {
            return cast(u32, known)
        }

        let first = .farOwners.count
        for ref hider in rangeOf(ref .partHiders, cast(u32, part >> 32), cast(u32, part & Swag.U32.Max)) where .signatures!.hidden.isSilent(ref .program!.types, hider)
        {
            .farOwners.add(hider.type)
        }

        return .keepFar(key, first)
    }

    // Finds the fields that can hide what a part of a type owns, among those of [[MemoryChecker.partHiders]]. They are the same for all the
    // functions.
    private mtd hidersOfPart(type: TypeId, first, size: u64)->u64
    {
        let key    = mixed(mixed(cast(u64, type), first), size)
        var result = .partsKnown.find(key)
        if result == Swag.U64.Max
        {
            let start = .partHiders.count
            .hiders.clear()
            .addHiders(type, first, size)
            .partHiders.add(.hiders.toSlice())
            result = (start << 32) | (.partHiders.count - start)
            .partsKnown.set(key, result)
        }

        return result
    }

    // ------------------------------------------------------------------------------------------------
    // The hidden fields around a region

    // Finds them for all the regions at once: the ones of a region are the fields that its links go through, and the ones of the objects that it
    // is inside. Regions that are inside each other have the same ones, and the walk meets each link once.
    private mtd findNearHiders()
    {
        let near = ref .near
        near.fields.clear()
        near.numbers.clear()
        near.ofParts.clear()
        near.parts.clear()
        near.sets.clear()
        near.asked.clear()
        near.ends.clear()
        near.owners.clear()
        near.fits.clear()
        near.fitsOf.clear()
        reset(ref near.ofLinks, .graph.links.count, 0_u64)
        reset(ref near.unknown, .graph.links.count, false)
        for i in .graph.regions.count where .graph.ups[i] == i
        {
            var at = .graph.regions[i].firstLink
            while at != NoValue
            {
                let link = .graph.links[at]
                .graph.steps += 1
                if link.kind == .Inside
                {
                    let holder = .graph.find(link.region)
                    let item   = ref .graph.regions[holder]
                    near.unknown[at] = not .isAllKnown(holder)
                    near.ofLinks[at] = item.isVaried
                                       ? .numberParts(item.firstType, link.first, link.size)
                                       : .numberPart(item.type, link.first, link.size)
                }

                at = link.next
            }

            if .hasUnionAt(cast(u32, i))
            {
                discard .numberPart(.graph.regions[i].type, 0, WholeSize)
            }
        }

        let count = .graph.regions.count
        near.width = (near.fields.count + 63) / 64
        near.waiting.clear()
        reset(ref near.masks, count * near.width, 0_u64)
        reset(ref near.isFar, count, false)
        reset(ref near.orders, count, 0_u32)
        reset(ref near.lows, count, 0_u32)
        reset(ref near.isOpen, count, false)
        var order: u32
        for i in count where .graph.ups[i] == i and near.orders[i] == 0
        {
            .walkNear(cast(u32, i), ref order)
        }
    }

    // Returns the numbers of the fields that a part of a type goes through, for those that a function ends silently.
    private mtd numberPart(type: TypeId, first, size: u64)->u64
    {
        let key   = mixed(mixed(cast(u64, type), first), size)
        let known = .near.parts.find(key)
        if known != Swag.U64.Max
        {
            return known
        }

        let part   = .hidersOfPart(type, first, size)
        let result = .numberHiders(rangeOf(ref .partHiders, cast(u32, part >> 32), cast(u32, part & Swag.U32.Max)))
        .near.parts.set(key, result)
        return result
    }

    // Does the same for the types that a region stands for.
    private mtd numberParts(firstType: u32, first, size: u64)->u64
    {
        let near = ref .near
        var at   = firstType
        .numbered.clear()
        while at != NoValue
        {
            let item  = .graph.regionTypes[at]
            let known = .numberPart(item.type, first, size)
            at = item.next
            for number in rangeOf(ref near.ofParts, cast(u32, known >> 32), cast(u32, known & Swag.U32.Max))
            {
                .numbered.add(number)
            }
        }

        let start = near.ofParts.count
        near.ofParts.add(.numbered.toSlice())
        return (start << 32) | .numbered.count
    }

    private mtd numberHiders(hiders: [..] const SelfPlace)->u64
    {
        let near  = ref .near
        let types = ref .program!.types
        let first = near.ofParts.count
        for ref hider in hiders where .signatures!.hidden.isSilent(types, hider)
        {
            let key    = keyOf(types, hider)
            var number = near.numbers.find(key)
            if number == Swag.U64.Max
            {
                number = near.fields.count
                near.numbers.set(key, number)
                near.fields.add(hider)
            }

            near.ofParts.add(cast(u32, number))
        }

        return (first << 32) | (near.ofParts.count - first)
    }

    // Walks from a region to the objects that it is inside, and joins what is around those that lead back to each other.
    private mtd walkNear(start: u32, order: *u32)
    {
        let near = ref .near
        .openNear(start, order)
        while not near.path.isEmpty()
        {
            let step   = ref near.path[near.path.count - 1]
            let region = step.region
            let at     = step.link
            if at == NoValue
            {
                .closeNear(region)
                discard near.path.popBack()
                if not near.path.isEmpty()
                {
                    let outer = near.path[near.path.count - 1].region
                    near.lows[outer] = Math.min(near.lows[outer], near.isOpen[region] ? near.lows[region] : near.lows[outer])
                    .joinNear(outer, region)
                }

                continue
            }

            let link = .graph.links[at]
            step.link = link.next
            .graph.steps += 1
            if link.kind != .Inside and link.kind != .Same
            {
                continue
            }

            if link.kind == .Inside
            {
                near.isFar[region] = near.isFar[region] or near.unknown[at]
                let known = near.ofLinks[at]
                for number in rangeOf(ref near.ofParts, cast(u32, known >> 32), cast(u32, known & Swag.U32.Max))
                {
                    near.masks[region * near.width + number / 64] |= 1_u64 << (number % 64)
                }
            }

            let next = .graph.find(link.region)
            if near.orders[next] == 0
            {
                .openNear(next, order)
            }
            else if near.isOpen[next]
            {
                near.lows[region] = Math.min(near.lows[region], near.orders[next])
            }
            else
            {
                .joinNear(region, next)
            }
        }
    }

    private mtd openNear(region: u32, order: *u32)
    {
        let near = ref .near
        deref order += 1
        near.orders[region] = deref order
        near.lows[region]   = deref order
        near.isOpen[region] = true
        near.waiting.add(region)
        near.path.add(NearStep{region, .graph.regions[region].firstLink})
    }

    // Ends the walk of a region. When it leads to none that was met before, those that wait after it lead back to it.
    private mtd closeNear(region: u32)
    {
        let near = ref .near
        if near.lows[region] != near.orders[region]
        {
            return
        }

        var first = near.waiting.count - 1
        while near.waiting[first] != region
        {
            .joinNear(region, near.waiting[first])
            first -= 1
        }

        for i in first until near.waiting.count
        {
            let other = near.waiting[i]
            .joinNear(other, region)
            near.isOpen[other] = false
        }

        near.waiting.resize(first)
    }

    private mtd joinNear(region, other: u32)
    {
        let near = ref .near
        near.isFar[region] = near.isFar[region] or near.isFar[other]
        for i in near.width
        {
            near.masks[region * near.width + i] |= near.masks[other * near.width + i]
        }
    }

    // ------------------------------------------------------------------------------------------------
    // The views of what they hide

    // Returns the number of the set of the fields around a region and of those of a part, or `NoValue` when no function ends anything there.
    private mtd setOf(region: u32, part: u64, isUnknown: bool)->u32
    {
        let near  = ref .near
        let isFar = near.isFar[region] or isUnknown
        near.set.clear()
        near.set.add(cast(u64, isFar))
        for i in near.width
        {
            near.set.add(near.masks[region * near.width + i])
        }

        for number in rangeOf(ref near.ofParts, cast(u32, part >> 32), cast(u32, part & Swag.U32.Max))
        {
            near.set[1 + number / 64] |= 1_u64 << (number % 64)
        }

        var key:     u64
        var isEmpty: bool = true
        for word in near.set
        {
            key     = mixed(key, word)
            isEmpty = isEmpty and word == 0
        }

        if isEmpty
        {
            return NoValue
        }

        discard near.sets.add(key, near.sets.count)
        return cast(u32, near.sets.find(key))
    }

    private mtd const isInSet(number: u64)->bool => .near.set[1 + number / 64] & (1_u64 << (number % 64)) != 0

    // Returns the types whose objects end silently what a field owns, from a field of the set under judgment.
    private mtd endersOfPlace(set: u32, place: *const SelfPlace)->u32
    {
        let near   = ref .near
        let types  = ref .program!.types
        let key    = mixed(2 * cast(u64, set), keyOf(types, place))
        let known  = near.asked.find(key)
        if known != Swag.U64.Max
        {
            return cast(u32, known)
        }

        let first = near.owners.count
        for ref hider in .signatures!.hidden.hidersOf(types, place)
        {
            let number = near.numbers.find(keyOf(types, hider))
            if near.set[0] != 0 or number != Swag.U64.Max and .isInSet(number)
            {
                near.owners.add(hider.type)
            }
        }

        return .keepEnders(key, first)
    }

    // Returns the types whose objects end silently something that a view of a type can show, from a field of the set under judgment.
    private mtd endersOfGoal(set: u32, goal: TypeId)->u32
    {
        let near  = ref .near
        let key   = mixed(2 * cast(u64, set) + 1, goal)
        let known = near.asked.find(key)
        if known != Swag.U64.Max
        {
            return cast(u32, known)
        }

        let first = near.owners.count
        if near.set[0] != 0
        {
            // Which fields are around it is not known: each one that hides such a place counts.
            let enders = .endersOfAny(goal)
            if enders != 0
            {
                let found = .farEnds[enders - 1]
                near.owners.add(rangeOf(ref .farOwners, found.first, found.count))
            }
        }
        else
        {
            for ref hider, i in near.fields where .isInSet(i) and .canEndGoal(hider, goal)
            {
                near.owners.add(hider.type)
            }
        }

        return .keepEnders(key, first)
    }

    private mtd keepEnders(key, first: u64)->u32
    {
        let near = ref .near
        if near.owners.count == first
        {
            near.asked.set(key, 0)
            return 0
        }

        near.ends.add(NearRange{cast(u32, first), cast(u32, near.owners.count - first)})
        near.asked.set(key, near.ends.count)
        return cast(u32, near.ends.count)
    }

    // Returns whether a function ends silently, from an object that hides it by a field, something that a view of a type can show. The answer
    // is a fact of the module.
    private mtd canEndGoal(hider: *const SelfPlace, goal: TypeId)->bool
    {
        let types = ref .program!.types
        let key   = mixed(keyOf(types, hider), goal)
        let known = .goalsEnded.find(key)
        if known != Swag.U64.Max
        {
            return known == 1
        }

        var result: bool
        for ref place in .signatures!.hidden.placesOf(types, hider) where not result
        {
            let index = fieldAt(types, place)
            result = index == NoValue or .hasInside(types.fields[index].type, goal)
        }

        .goalsEnded.set(key, result ? 1_u64 : 0)
        return result
    }

    // Adds a part of an object to a list, once for the same types.
    private mtd addHeldPart(held: *Array!{HeldPlace}, part: *const MemoryPlace, owners: u32)
        where ends held
    {
        let key   = mixed(mixed(mixed(cast(u64, part.region), part.first), part.size), owners)
        let known = .heldAt.find(key)
        let index = known != Swag.U64.Max ? known : held.count
        if known == Swag.U64.Max
        {
            .heldAt.set(key, index)
            held.add(HeldPlace{deref part, owners})
        }

        if .heldLink != NoValue
        {
            .heldLinks.add(HeldLink{.heldRegion, .heldLink, held[index].firstLink})
            held[index].firstLink = cast(u32, .heldLinks.count - 1)
        }
    }

    // Adds the parts of an object that a region is inside, or belongs to, and that a function ends silently.
    private mtd addHeld(region, at: u32, held: *Array!{HeldPlace})
        where ends held
    {
        let link   = .graph.links[at]
        let holder = .graph.find(link.region)
        let types  = ref .program!.types
        let type   = .graph.regions[holder].type
        let item   = ref .graph.regions[region]
        let set    = .setOf(holder, .near.ofLinks[at], .near.unknown[at])
        if set == NoValue
        {
            return
        }

        .heldRegion = region
        .heldLink   = at
        let place = MemoryPlace{region: holder, first: link.first, size: link.size, type: .typeAt(type, link.first, link.size)}
        if type == Native.Invalid or item.isLoose
        {
            // Nothing tells which field the view is in, but only what it shows.
            let owners = .endersOfGoal(set, item.type)
            if owners != 0
            {
                .addHeldPart(held, ref place, owners)
            }

            return
        }

        var step = SelfPlace{types.plainOf(type), link.first == AnyOffset ? 0_u64 : link.first}
        if not .startStruct(ref step)
        {
            return
        }

        let isPart = types.plainOf(type) == step.type and link.first != AnyOffset
        let size   = link.first == AnyOffset ? WholeSize : link.size
        let key    = mixed(mixed(mixed(cast(u64, set) << 32 | step.type, isPart ? 1_u64 : 0), step.offset), size)
        if not .near.fitsOf.contains(key)
        {
            let first = .near.fits.count
            discard .addFits(set, step.type, isPart ? 0_u64 : Swag.U64.Max, step.offset, size)
            .near.fitsOf.set(key, (first << 32) | (.near.fits.count - first))
        }

        .addHeldFits(ref place, .near.fitsOf.find(key), held)
    }

    private mtd addHeldFits(place: *const MemoryPlace, known: u64, held: *Array!{HeldPlace})
        where ends held
    {
        for fit in rangeOf(ref .near.fits, cast(u32, known >> 32), cast(u32, known & Swag.U32.Max))
        {
            var part = deref place
            if not fit.isWhole
            {
                part.first = fit.first
                part.size  = fit.size
                part.type  = fit.type
            }

            .graph.steps += 1
            .addHeldPart(held, ref part, fit.owners)
        }
    }

    // Finds the fields of a struct that a function ends silently, or the ones inside them. `base` is where the struct is in the part, or the
    // greatest number.
    private mtd addFits(set: u32, type: TypeId, base, first, size: u64)->bool
    {
        let types  = ref .program!.types
        let layout = types.structOf(type)
        var result: bool
        for i in layout.firstField until layout.firstField + layout.fieldCount
        {
            let field = ref types.fields[i]
            let width = types.sizeOf(field.type)
            .graph.steps += 1
            if not meets(field.offset, width, first, size)
            {
                continue
            }

            var inner   = SelfPlace{types.plainOf(field.type), first > field.offset ? first - field.offset : 0_u64}
            let isArray = types.kindOf(inner.type) == .Array
            var isAdded = .startStruct(ref inner) and
                          .addFits(set, inner.type, isArray or base == Swag.U64.Max ? Swag.U64.Max : base + field.offset, inner.offset, size)
            if not isAdded
            {
                let here   = SelfPlace{type, field.offset}
                let owners = .endersOfPlace(set, ref here)
                isAdded = owners != 0
                if isAdded
                {
                    .near.fits.add(HeldFit{base == Swag.U64.Max, base == Swag.U64.Max ? 0_u64 : base + field.offset, width, field.type, owners})
                }
            }

            result = result or isAdded
        }

        return result
    }

    // Adds the fields of a region with a union inside that a function ends silently.
    private mtd addHeldUnions(region: u32, held: *Array!{HeldPlace})
        where ends held
    {
        let types = ref .program!.types
        let type  = .graph.regions[region].type
        let set   = .setOf(region, .numberPart(type, 0, WholeSize), false)
        var step  = SelfPlace{types.plainOf(type), 0}
        if set == NoValue or not .startStruct(ref step)
        {
            return
        }

        let isPart = types.plainOf(type) == step.type
        let key    = mixed(mixed(cast(u64, set) << 32 | step.type, isPart ? 3_u64 : 2), 0)
        if not .near.fitsOf.contains(key)
        {
            let first = .near.fits.count
            .addUnionFits(set, step.type, isPart ? 0_u64 : Swag.U64.Max)
            .near.fitsOf.set(key, (first << 32) | (.near.fits.count - first))
        }

        let place = MemoryPlace{region: region, first: AnyOffset, size: 1, type: step.type}
        .addHeldFits(ref place, .near.fitsOf.find(key), held)
    }

    private mtd addUnionFits(set: u32, type: TypeId, base: u64)
    {
        let types  = ref .program!.types
        let layout = types.structOf(type)
        for i in layout.firstField until layout.firstField + layout.fieldCount
        {
            let field = ref types.fields[i]
            .graph.steps += 1
            if not .types.hasUnion(field.type)
            {
                continue
            }

            let here   = SelfPlace{type, field.offset}
            let owners = .endersOfPlace(set, ref here)
            if owners != 0
            {
                .near.fits.add(HeldFit{base == Swag.U64.Max, base == Swag.U64.Max ? 0_u64 : base + field.offset, types.sizeOf(field.type), field.type, owners})
                continue
            }

            var inner    = SelfPlace{types.plainOf(field.type), 0}
            let isInList = base == Swag.U64.Max or types.kindOf(inner.type) == .Array
            if .startStruct(ref inner)
            {
                .addUnionFits(set, inner.type, isInList ? Swag.U64.Max : base + field.offset)
            }
        }
    }

    // Returns whether what a field owns has a value of type `goal`.
    private mtd hasInside(type, goal: TypeId)->bool
    {
        let types  = ref .program!.types
        let item   = types.plainOf(type)
        let record = types.get(item)
        let isView = record.kind == .Pointer or record.kind == .BlockPointer or record.kind == .Slice
        return .types.holds(isView ? record.element : item, goal)
    }

    // Returns whether a function of the module made a view from a whole object. It is no view of what a field hides there: this function
    // would show it, and then a clause is owed. Where the object is itself, its own links tell.
    private mtd isToldWhole(link: *const RegionLink)->bool
    {
        if link.told == 0
        {
            return false
        }

        let types = ref .program!.types
        let place = .tolds[link.told - 1]
        let type  = .graph.regions[.graph.find(place.region)].type
        return place.first == 0 and type != Native.Invalid and place.type != Native.Invalid and types.plainOf(place.type) == types.plainOf(type)
    }
}
