#global internal
#global namespace Semantic

using Core

// The views that a function has of hidden storage, and the calls that end them.
//
// The first time that a function is judged, nothing is known to end silently: it only notes the fields that it takes as such. The second time,
// only the fields that some function ends silently are looked for.

// Holds a part of an object that a function has a view of, and the types whose objects hide it: another function ends it from one of them.
struct HeldPlace
{
    place:  MemoryPlace
    owners: Array!{TypeId}
}

// Holds the hidden fields around each region of a function, among those that another function ends silently.
struct NearHiders
{
    fields:  Array!{SelfPlace}     // The fields that the function meets, whose number is a bit in each mask
    numbers: MarkTable             // These numbers
    ofLinks: Array!{u32}           // Those of the fields that each link goes through
    starts:  Array!{u32}           // Where the ones of each link start there, plus one, or zero when it has none
    counts:  Array!{u32}
    unknown: Array!{bool}          // By link: some of its fields are not known
    masks:   Array!{u64}           // By region, `width` numbers for each
    width:   u64
    isFar:   Array!{bool}          // By region: some of the objects around it are not known
    orders:  Array!{u32}           // By region, for the walk: when it was met, or zero
    lows:    Array!{u32}           // The first one met of those that it leads to
    isOpen:  Array!{bool}          // It waits for the ones that lead back to it
    waiting: Array!{u32}
    path:    Array!{NearStep}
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
        .shownFrom.start(.graph.regions.count)
        .moduleCalls.clear()
        for ref inst, i in .code!.code where inst.op == .Call or inst.op == .CallHost or inst.op == .CallIndirect
        {
            if .runsModule(cast(u32, i), inst)
            {
                .moduleCalls.add(cast(u32, i))
            }
        }

        if .moduleCalls.isEmpty() or .program!.checksClauses
        {
            return
        }

        if not .signatures!.hidden.isAnySilent()
        {
            .noteHeld()
            return
        }

        .findNearHiders()
        .heldAt.clear()
        var held: Array!{HeldPlace}
        for i in .graph.regions.count where .graph.regions[i].up == i and not .graph.regions[i].isEmpty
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
        for i in .graph.regions.count where .hasUnionAt(cast(u32, i))
        {
            var step = SelfPlace{.program!.types.plainOf(.graph.regions[i].type), 0}
            let base = .program.types.kindOf(step.type) == .Array ? Swag.U64.Max : 0_u64
            if .startStruct(ref step)
            {
                discard .isNearHidden(cast(u32, i), NoValue)
                .addHeldUnions(cast(u32, i), step.type, base, ref held)
            }
        }

        for at in .moduleCalls where not held.isEmpty() and not .isTrusted[at]
        {
            .ownersFound.clear()
            for ref item in held where .canFindAny(at, item)
            {
                .graph.steps += 1
                .events.add(MemoryEvent{at: at, kind: .Ends, place: item.place, callee: .callees[at], isHidden: true})
            }
        }
    }

    private mtd hasUnionAt(region: u32)->bool
    {
        let item = ref .graph.regions[region]
        return item.up == region and item.type != Native.Invalid and .types.hasUnion(item.type)
    }

    // Notes the fields that can hide what the function has a view of. It takes them as ended by no function silently.
    private mtd noteHeld()
    {
        // A region has views inside when a link leads to it.
        .hiddenVisits.start(.graph.regions.count)
        for i in .graph.regions.count where .graph.regions[i].up == i
        {
            var at = .graph.regions[i].firstLink
            while at != NoValue
            {
                let link = ref .graph.links[at]
                .graph.steps += 1
                discard link.kind == .Inside and .hiddenVisits.add(.graph.find(link.region))
                discard link.kind == .Same and .hiddenVisits.add(cast(u32, i))
                at = link.next
            }
        }

        .partsNoted.clear()
        for i in .graph.regions.count where .graph.regions[i].up == i
        {
            var at = .graph.regions[i].firstLink
            while at != NoValue
            {
                let link   = .graph.links[at]
                let holder = .graph.find(link.region)
                let item   = ref .graph.regions[holder]
                at = link.next
                .graph.steps += 1
                if link.kind != .Inside
                {
                    continue
                }

                if item.isVaried or item.type == Native.Invalid
                {
                    .hiders.clear()
                    let isKnown = .addHidersOf(holder, link.first, link.size)
                    .isHeldFar  = .isHeldFar or item.isVaried or not isKnown and .hiddenVisits.contains(cast(u32, i))
                    .noteHiders()
                }
                else
                {
                    .noteHidersIn(item.type, link.first, link.size)
                }
            }

            if .hasUnionAt(cast(u32, i))
            {
                .noteHidersIn(.graph.regions[i].type, 0, WholeSize)
            }
        }
    }

    private mtd noteHidersIn(type: TypeId, first, size: u64)
    {
        if .partsNoted.add(mixed(mixed(cast(u64, type), first), size), 1)
        {
            .hiders.clear()
            .addHiders(type, first, size)
            .noteHiders()
        }
    }

    private mtd noteHiders()
    {
        let types = ref .program!.types
        for ref hider in .hiders
        {
            addHidden(types, ref .hiddenHeld, ref .heldKnown, hider)
        }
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
        near.ofLinks.clear()
        reset(ref near.starts, .graph.links.count, 0_u32)
        reset(ref near.counts, .graph.links.count, 0_u32)
        reset(ref near.unknown, .graph.links.count, false)
        for i in .graph.regions.count where .graph.regions[i].up == i
        {
            var at = .graph.regions[i].firstLink
            while at != NoValue
            {
                let link = .graph.links[at]
                .graph.steps += 1
                if link.kind == .Inside
                {
                    .numberHiders(at, .graph.find(link.region), link.first, link.size)
                }

                at = link.next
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
        for i in count where .graph.regions[i].up == i and near.orders[i] == 0
        {
            .walkNear(cast(u32, i), ref order)
        }
    }

    // Gives a number to each field that a link goes through, when a function ends it silently.
    private mtd numberHiders(at, holder: u32, first, size: u64)
    {
        let near  = ref .near
        let types = ref .program!.types
        .hiders.clear()
        near.unknown[at] = not .addHidersOf(holder, first, size)
        near.starts[at]  = cast(u32, near.ofLinks.count) + 1
        for ref hider in .hiders where .signatures!.hidden.isSilent(types, hider)
        {
            let key    = keyOf(types, hider)
            var number = near.numbers.find(key)
            if number == Swag.U64.Max
            {
                number = near.fields.count
                near.numbers.set(key, number)
                near.fields.add(hider)
            }

            near.ofLinks.add(cast(u32, number))
            near.counts[at] += 1
        }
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
                for i in near.counts[at]
                {
                    let number = near.ofLinks[near.starts[at] - 1 + i]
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

    // Takes the fields around a region as the hiders under judgment. Returns false when nothing can end a view that a link puts there.
    private mtd isNearHidden(region, link: u32)->bool
    {
        let near = ref .near
        .hiders.clear()
        .isFar = near.isFar[region]
        for i in near.width
        {
            var bits = near.masks[region * near.width + i]
            while bits != 0
            {
                .hiders.add(near.fields[i * 64 + Math.trailingZeros(bits)])
                bits &= bits - 1
            }
        }

        return .isFar or .graph.regions[region].isVaried or not .hiders.isEmpty() or link != NoValue and near.counts[link] != 0
    }

    // ------------------------------------------------------------------------------------------------
    // The views of what they hide

    // Adds a part of an object to a list, once, with the types of those that hide it.
    private mtd addHeldPart(held: *Array!{HeldPlace}, part: *const MemoryPlace, owners: #move Array!{TypeId})
        where ends held
    {
        let key   = mixed(mixed(cast(u64, part.region), part.first), part.size)
        let known = .heldAt.find(key)
        if known == Swag.U64.Max
        {
            .heldAt.set(key, held.count)
            held.add(HeldPlace{deref part, #move owners})
            return
        }

        let other = ref held[known]
        for owner in owners where not other.owners.contains(owner)
        {
            other.owners.add(owner)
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
        let place  = MemoryPlace{region: holder, first: link.first, size: link.size, type: .typeAt(type, link.first, link.size)}
        let item   = ref .graph.regions[region]
        var step   = SelfPlace{types.plainOf(type), link.first == AnyOffset ? 0_u64 : link.first}
        if not .isNearHidden(holder, at)
        {
            return
        }

        if type == Native.Invalid
        {
            // Nothing tells which field the view is in, but only what it shows.
            var owners: Array!{TypeId}
            .isFar = .isFar or .graph.regions[holder].isVaried
            if .isEndedSilently(ref step, item.type, ref owners)
            {
                held.add(HeldPlace{place, #move owners})
            }

            return
        }

        if not .startStruct(ref step)
        {
            return
        }

        let isPart = types.plainOf(type) == step.type and link.first != AnyOffset
        discard .addHeldFields(ref place, step.type, isPart ? 0_u64 : Swag.U64.Max, step.offset, link.first == AnyOffset ? WholeSize : link.size,
                               item.isLoose ? item.type : NoType, held)
    }

    // Adds the fields of a struct that a function ends silently, or the ones inside them. `goal` is the type of a view that can show anything
    // in the part of the object, or `NoType`.
    private mtd addHeldFields(place: *const MemoryPlace, type: TypeId, base, first, size: u64, goal: TypeId, held: *Array!{HeldPlace})->bool
        where ends held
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

            let count = .hiders.count
            let here  = SelfPlace{type, field.offset}
            .addHider(type, i)
            var inner   = SelfPlace{types.plainOf(field.type), first > field.offset ? first - field.offset : 0_u64}
            let isArray = types.kindOf(inner.type) == .Array
            var owners:  Array!{TypeId}
            var isAdded = .startStruct(ref inner) and
                          .addHeldFields(place, inner.type, isArray or base == Swag.U64.Max ? Swag.U64.Max : base + field.offset, inner.offset, size, goal, held)
            if not isAdded and .isEndedSilently(ref here, goal, ref owners)
            {
                var part = deref place
                if base != Swag.U64.Max
                {
                    part.first = base + field.offset
                    part.size  = width
                    part.type  = field.type
                }

                .addHeldPart(held, ref part, #move owners)
                isAdded = true
            }

            result = result or isAdded
            .hiders.resize(count)
        }

        return result
    }

    // Adds the fields with a union inside that a function ends silently. `base` is where the struct is in the region, or the greatest number.
    private mtd addHeldUnions(region: u32, type: TypeId, base: u64, held: *Array!{HeldPlace})
        where ends held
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

            let count = .hiders.count
            let here  = SelfPlace{type, field.offset}
            .addHider(type, i)
            var owners: Array!{TypeId}
            if .isEndedSilently(ref here, NoType, ref owners)
            {
                let part = MemoryPlace{region: region, first: base == Swag.U64.Max ? AnyOffset : base + field.offset, size: types.sizeOf(field.type), type: field.type}
                .addHeldPart(held, ref part, #move owners)
            }
            else
            {
                var inner    = SelfPlace{types.plainOf(field.type), 0}
                let isInList = base == Swag.U64.Max or types.kindOf(inner.type) == .Array
                if .startStruct(ref inner)
                {
                    .addHeldUnions(region, inner.type, isInList ? Swag.U64.Max : base + field.offset, held)
                }
            }

            .hiders.resize(count)
        }
    }

    // Returns whether a function ends silently what a field owns, or what a view that shows anything in it can show.
    private mtd isEndedSilently(place: *const SelfPlace, goal: TypeId, owners: *Array!{TypeId})->bool
        where ends owners
    {
        let types  = ref .program!.types
        let hidden = ref .signatures!.hidden
        if .isFar
        {
            // Which fields are around it is not known: each one that hides such a place counts.
            for ref hider in hidden.hidersOf(types, place) where goal == NoType and not owners.contains(hider.type)
            {
                owners.add(hider.type)
            }

            for ref other in hidden.allEnds() where goal != NoType and not owners.contains(other.hider.type)
            {
                let index = fieldAt(types, ref other.place)
                if index == NoValue or .hasInside(types.fields[index].type, goal)
                {
                    owners.add(other.hider.type)
                }
            }

            return not owners.isEmpty()
        }

        for ref hider in .hiders
        {
            var isEnded = goal == NoType and hidden.endsPlace(types, place, hider)
            for ref other in hidden.placesOf(types, hider) where goal != NoType and not isEnded
            {
                let index = fieldAt(types, other)
                isEnded = isEnded or index == NoValue or .hasInside(types.fields[index].type, goal)
            }

            if isEnded and not owners.contains(hider.type)
            {
                owners.add(hider.type)
            }
        }

        return not owners.isEmpty()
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
