#global internal
#global namespace Semantic

using Core

// What each event ends, where each place comes from, and whether the signature says what the body does.

// Steps from which the ties of a function are worth a copy of its regions.
private const KeptSteps = 1_000_u64

// Holds the regions of the functions of a source once they are tied, for those that are judged again.
struct TiedGraphs
{
    graphs: Array!{TiedGraph}
}

struct TiedGraph
{
    function: u32
    graph:    RegionGraph
}

impl TiedGraphs
{
    mtd find(function: u32)->maybe *TiedGraph
        where result from me
    {
        for ref item in .graphs where item.function == function
        {
            return item
        }

        return null
    }

    // Forgets the regions of a function.
    mtd forget(function: u32)
        where ends .graphs
        where ends any TiedGraph
    {
        for i in .graphs.count where .graphs[i].function == function
        {
            .graphs.removeAt(i)
            return
        }
    }
}

impl MemoryChecker
{
    // Ends the first walk: the regions are the last ones from here.
    private mtd finish()
    {
        .tieRegions()
        .climbLists.clear()
        .climbKept.clear()
        .isSettled = true
        .hasRoots  = false
        .findNamed()
        .hasLeading = false
        .lentOut.clear()
        .madeOut.clear()
        if .events.isEmpty() and
           .stores.isEmpty() and
           .items.isEmpty() and
           .graph.codes.isEmpty() and
           not .canEndHeld()
        {
            // Nothing ends, and nothing is written: only the reads of what the caller has are left, which ask none of this.
            reset(ref .outside, .graph.regions.count, OnlyLocal)
            reset(ref .backStart, .graph.regions.count + 1, 0_u32)
        }
        else
        {
            .readBackLinks()
            .readOutside()
            .readLentOut()
            .readMadeOut()
        }

        .foundParts.clear()
        .flow.wordOwner.clear()
        for i in .events.count where not .graph.isOver()
        {
            let event = .events.opIndexPtr(i)
            if .isOfCaller(event)
            {
                event.isGiven = true
                continue
            }

            .spread(event)
        }
    }

    // Ties the regions, or takes those of the last time that the function was judged: what the fields show of their own object only
    // counts from here.
    private mtd tieRegions()
    {
        if let kept = .tied.find(.index)
        {
            .graph = kept.graph
            return
        }

        let steps = .graph.steps
        .settleChoices()
        .joinGiven()
        .joinLoose()
        .tieWays()
        .graph.trim()
        if .graph.steps - steps > KeptSteps and not .graph.isOver()
        {
            .tied.graphs.add({.index, .graph})
        }
    }

    // Lists, by region, those that can be a part of it.
    private mtd readBackLinks()
    {
        let count = .graph.regions.count
        reset(ref .backStart, count + 1, 0_u32)
        for ref region, i in .graph.regions where .graph.ups[i] == i
        {
            var at = region.firstLink
            while at != NoValue
            {
                let link = ref .graph.links[at]
                if link.kind == .Inside or link.kind == .Same
                {
                    .backStart[.graph.find(link.region) + 1] += 1
                }

                at = link.next
            }
        }

        for tie in .graph.readTies
        {
            .backStart[.graph.find(tie.place) + 1] += 1
        }

        for i in count
        {
            .backStart[i + 1] += .backStart[i]
        }

        let next = ref .nextOf
        next.opSet(.backStart.toSlice())
        .backLinks.resize(.backStart[count])
        for ref region, i in .graph.regions where .graph.ups[i] == i
        {
            var at = region.firstLink
            while at != NoValue
            {
                let link = deref ref .graph.links[at]
                if link.kind == .Inside or link.kind == .Same
                {
                    let goal = .graph.find(link.region)
                    var back = link
                    back.region = cast(u32, i)
                    .backLinks[next[goal]] = back
                    next[goal]  += 1
                }

                at = link.next
            }
        }

        for tie in .graph.readTies
        {
            let goal = .graph.find(tie.place)
            .backLinks[next[goal]] = {kind: .Read, region: .graph.find(tie.region), size: WholeSize}
            next[goal]             += 1
        }
    }

    // Lists the regions with a name that keep the words of an outline, or that did.
    private mtd findNamed()
    {
        .named.clear()
        for ref region, i in .graph.regions where .graph.ups[i] == i and region.isOutline
        {
            var at = region.firstLink
            while at != NoValue
            {
                var link = .graph.links[at]
                at = link.next
                if link.kind == .Same and .graph.regions[.graph.find(link.region)].flags != .Zero
                {
                    link.next = cast(u32, i)
                    .named.add(link)
                }
            }
        }
    }

    // Two regions of the same type can be the same object when one of them can be any part of something. What they show is then
    // the same too.
    private mtd joinLoose()
    {
        .looseTypes.clear()
        for ref region, i in .graph.regions where .graph.ups[i] == i and region.isLoose and .graph.hasWords(cast(u32, i))
        {
            .looseTypes.set(region.type, 1)
        }

        if .looseTypes.count == 0
        {
            return
        }

        .graph.steps += .graph.words.count + .graph.links.count
        .wordTargets.clear()
        for ref word in .graph.words where (word.use != .Owned or word.isItem) and word.use != .None
        {
            .wordTargets.set(mixed(.graph.find(word.target), word.offset), 1)
        }

        .shownFirst.clear()
        .joined.clear()
        for ref region, i in .graph.regions where .graph.ups[i] == i
        {
            var at = region.firstLink
            while at != NoValue
            {
                let link = ref .graph.links[at]
                at = link.next
                let holder = ref .graph.regions[.graph.find(link.region)]
                if link.kind != .Shown and not (holder.isOwner and link.kind == .Inside)
                {
                    continue
                }

                if holder.flags & .Local or
                   not .looseTypes.contains(holder.type) or
                   not .wordTargets.contains(mixed(i, link.first))
                {
                    continue
                }

                let key   = mixed(holder.type, link.first)
                let known = .shownFirst.find(key)
                if known == Swag.U64.Max
                {
                    .shownFirst.set(key, i)
                }
                else if known != i
                {
                    .joined.add(known << 32 | i)
                }
            }
        }

        for pair in .joined
        {
            .graph.merge(cast(u32, pair >> 32), cast #wrap (u32, pair))
        }
    }

    // ------------------------------------------------------------------------------------------------
    // Where a place comes from

    // Finds the variables and the parameters that a part of a region belongs to, or that show it, in `climbed`. The ways that go
    // through one of the `allowed` places are left out. `base` is the value that led to the region.
    mtd climb(region: u32, first, size: u64, allowed: [..] const MemoryPlace, base = NoValue)
    {
        .climbed.clear()
        .roots.clear()
        var start   = MemoryRoot{region: .graph.find(region), first: first, size: size}
        let asParam = base == NoValue ? NoValue : .isSettled ? .paramOf(.sourceOf(base), 0) : .paramOf(base, 0)
        for ref param, i in .paramPlace where i == asParam
        {
            // The parameter itself, whatever another variable that shows it can also show.
            if not .isInClass(ref start, .graph.regions[start.region].type)
            {
                .addClimbed(ref start, param.isHeld ? .Param | .Given : .Param, cast(u32, i), allowed)
            }

            return
        }

        if .isSettled and allowed.count == 0 and not .isJudging
        {
            let found = .climbOnce(ref start, 0)
            .climbed.clear()
            .addKeptClimb(ref start, found)
            return
        }

        .search(ref start, allowed)
    }

    // Adds what a search from a place found: the first of it in `climbKept`, and how many follow. What shows the place shows all of it.
    private mtd addKeptClimb(place: *const MemoryRoot, found: u64)
    {
        let first = .climbed.count
        .climbed.add(rangeOf(ref .climbKept, cast(u32, found >> 32), found & 0xFFFFFFFF))
        .graph.steps += found & 0xFFFFFFFF
        for i in first until .climbed.count
        {
            let root = ref .climbed[i]
            root.far += place.far
            if place.shown != NoValue
            {
                root.shown  = place.shown
                root.from   = place.from
                root.length = place.length
                root.hops   += place.hops
            }
        }
    }

    // Returns what a search from a place finds, kept since the views of a function often come from the same places. The regions no longer
    // change.
    //
    // The answer is the one of each place that holds or shows this one, with the nearest first: what they have in common is followed once.
    private mtd climbOnce(place: *const MemoryRoot, depth: u32)->u64
    {
        const MaxDepth = 8_u32
        var asked = 8 * cast(u64, place.region) + (place.shown != NoValue ? 4_u64 : 0) + cast(u8, .climbGoal)
        asked = mixed(mixed(asked, place.first), place.size)
        let known = .climbLists.find(asked)
        if known != Swag.U64.Max
        {
            return known
        }

        var start = deref place
        start.hops = 0
        start.far  = 0
        if .climbGoal != .All or depth == MaxDepth or not .joinClimbs(ref start, depth)
        {
            .climbed.clear()
            .roots.clear()
            .search(ref start, [])
        }

        let result = .climbKept.count << 32 | .climbed.count
        .climbKept.add(.climbed.toSlice())
        if not .graph.isOver()
        {
            .climbLists.set(asked, result)
        }

        return result
    }

    // Finds what a place without a name comes from by what the few places that hold or show it come from. Returns false when it has a name,
    // or too many of them.
    private mtd joinClimbs(start: *const MemoryRoot, depth: u32)->bool
    {
        const MaxWays = 8
        let item = .graph.regions[start.region]
        if item.flags != .Zero
        {
            return false
        }

        var ways: [MaxWays] MemoryRoot
        var ends: [MaxWays] u64
        var count = 0_u64
        var at    = item.firstLink
        while at != NoValue
        {
            if count == MaxWays
            {
                return false
            }

            let part = .graph.links[at]
            ways[count] = .stepTo(start, ref part)
            count       += 1
            at          = part.next
        }

        for i in count
        {
            ends[i] = .climbOnce(ref ways[i], depth + 1)
        }

        .climbed.clear()
        for i in count
        {
            .addKeptClimb(ref ways[i], ends[i])
        }

        .keepNearest()
        return true
    }

    // Puts what was found in the order of its distance, each root once.
    private mtd keepNearest()
    {
        var furthest = 0_u32
        for ref root in .climbed
        {
            if root.far > furthest
            {
                furthest = root.far
            }
        }

        .nearest.clear()
        .nearestSeen.clear()
        for far in furthest + 1
        {
            for ref root in .climbed where root.far == far
            {
                let place = 2_u64 * root.region + (root.shown != NoValue ? 1_u64 : 0)
                let name  = cast(u64, root.index) << 32 | cast(u32, root.flags)
                if .nearestSeen.add(mixed(mixed(mixed(place, name), root.first), root.size), 1)
                {
                    .nearest.add(root)
                }
            }
        }

        .climbed.clear()
        .climbed.add(.nearest.toSlice())
        .graph.steps += .nearest.count
    }

    // Returns the place that a link leads to.
    private mtd stepTo(step: *const MemoryRoot, part: *const RegionLink)->MemoryRoot
    {
        var next = deref step
        next.region = .graph.find(part.region)
        next.far    += 1
        if part.kind != .Same
        {
            next.first = part.first
            next.size  = part.size
            next.hops  = step.shown != NoValue ? step.hops + 1 : 0_u32
        }

        let isBehind = part.kind == .Shown or .isJudging and part.kind == .Inside and .isKeptItem(next.region, step.region)
        if isBehind and next.shown == NoValue
        {
            next.shown  = step.region
            next.from   = step.first
            next.length = step.size
        }

        return next
    }

    // Follows the links of a place, the nearest ones first, up to what has a name.
    private mtd search(start: *const MemoryRoot, allowed: [..] const MemoryPlace)
    {
        .roots.add(deref start)
        .climbs.start(.graph.regions.count)
        .climbCount.resize(.graph.regions.count)
        .climbParts.clear()
        .climbWhole.start(2 * .graph.regions.count)
        .followed.start(2 * .graph.regions.count)
        var first = deref start
        discard .addPlace(ref first)
        var at = 0_u64
        while at < .roots.count and not .graph.isOver() and not .hasClimbGoal()
        {
            .graph.steps += 1
            let step = .roots[at]
            let item = deref ref .graph.regions[step.region]
            at += 1
            if .isInClass(ref step, item.type)
            {
                continue
            }

            if item.flags != .Zero
            {
                .addClimbed(ref step, item.flags, item.root, allowed)
                var other = item.firstAlias
                while other != NoValue
                {
                    let named = .graph.aliases[other]
                    .addClimbed(ref step, named.flags, named.root, allowed)
                    other = named.next
                }
            }

            // Where a region is does not depend on which part of it is asked, unless the way itself is.
            let canSkip    = allowed.count == 0 and (not item.isOutline or not .isJudging or .classes.isEmpty())
            let isFollowed = canSkip and not .followed.add(2 * step.region + (step.shown != NoValue ? 1_u32 : 0))
            if isFollowed and item.isOutline
            {
                // Its regions were followed too. Only those with a name tell which part it is.
                for ref link in .named where link.next == step.region
                {
                    var next = step
                    next.region  = .graph.find(link.region)
                    .graph.steps += 1
                    if .addPlace(ref next)
                    {
                        .roots.add(next)
                    }
                }
            }

            var link = isFollowed ? NoValue : item.firstLink
            while link != NoValue
            {
                let part = ref .graph.links[link]
                if part.kind == .Shown and .climbGoal == .Own
                {
                    link = part.next
                    continue
                }

                // The search has all of this region: most links lead to one.
                let isView = step.shown != NoValue or part.kind == .Shown
                if (isView or part.kind != .Inside or not .isJudging) and .climbWhole.contains(2 * .graph.find(part.region) + (isView ? 1_u32 : 0))
                {
                    .graph.steps += 1
                    link         = part.next
                    continue
                }

                if part.kind != .Same and .isStatedWay(ref step, part, allowed)
                {
                    link = part.next
                    continue
                }

                var next = .stepTo(ref step, part)
                .graph.steps += 1
                if .addPlace(ref next)
                {
                    .roots.add(next)
                }

                link = part.next
            }
        }
    }

    // Returns whether the search has what it looked for. The roots come in the order of their distance.
    private mtd const hasClimbGoal()->bool
    {
        if .climbGoal == .All
        {
            return false
        }

        for ref root in .climbed
        {
            let isOwn = root.flags & .Local or root.flags & .Given
            if .climbGoal == .Own ? isOwn : not (root.flags & .Local) and root.flags != .Fixed
            {
                return true
            }
        }

        return false
    }

    // Remembers a place that the search found, which becomes all of its region past a few parts. Returns false when it was there.
    private mtd addPlace(place: *MemoryRoot)->bool
    {
        const MaxPlaces = 8
        if .climbs.add(place.region)
        {
            .climbCount[place.region] = 0
        }

        let start = 2 * place.region + (place.shown != NoValue ? 1_u32 : 0)
        if .climbWhole.contains(start)
        {
            return false
        }

        let isWhole = place.first == 0 and place.size == WholeSize
        if not isWhole and not .climbParts.add(mixed(mixed(start, place.first), place.size), 1)
        {
            return false
        }

        if .climbCount[place.region] > MaxPlaces
        {
            // Too many parts of it to tell apart: all of it.
            place.first = 0
            place.size  = WholeSize
        }

        .climbCount[place.region] += 1
        if place.first == 0 and place.size == WholeSize
        {
            discard .climbWhole.add(start)
        }

        return true
    }

    // Adds a root of a region, unless one of the `allowed` places is in it and covers the step.
    //
    // The region can stand for several ones: a clause that names one of them says nothing of the others.
    private mtd addClimbed(step: *const MemoryRoot, flags: RegionFlags, index: u32, allowed: [..] const MemoryPlace)
    {
        for ref place in allowed where place.holder == NoValue and place.root == index and place.flags & flags != .Zero
        {
            if .covers(place, step)
            {
                return
            }
        }

        var root = deref step
        root.flags = flags
        root.index = index
        .climbed.add(root)
    }

    // Searches what a result shows, outside of the places that its clauses name, which `said` has as the clauses say them.
    private mtd climbResult(region: u32, first, size: u64, places: [..] const MemoryPlace, said: #move Array!{StrictPlace}, base: IrValue = NoValue)
    {
        let ended = #move .allowedPlace
        .allowedPlace = #move said
        .climb(region, first, size, places, base)
        .allowedPlace = #move ended
    }

    // Returns whether each object that the way of a clause goes through is the one that the clause names.
    //
    // A region can stand for the objects of two parameters, or of two fields, when a variable has the one or the other.
    private mtd isOnlyWay(index: u32)->bool
    {
        let said = ref .allowedPlace[index]
        if said.root != .Param and said.root != .Global
        {
            return true
        }

        let start  = said.root == .Global ? .globalRegion(said.index) : .paramPlace[said.index].region
        var region = .graph.find(start)
        var first  = said.root == .Global ? 0_u64 : .paramPlace[said.index].first
        var holder = NoValue
        var from   = 0_u64
        for k in said.count - 1
        {
            if holder == NoValue ? not .areNamesSaid(region, said) : not .isOnlyIn(region, holder, from)
            {
                return false
            }

            first = shifted(first, said.steps[k].first)
            let word = ref .graph.words[.graph.wordAt(region, first, ref .types)]
            holder = region
            from   = word.offset
            region = .graph.find(word.target)
            first  = word.shift
        }

        return true
    }

    // Returns whether the clauses say the same part of each parameter and global that a region stands for.
    private mtd areNamesSaid(region: u32, said: *const StrictPlace)->bool
    {
        var other = .graph.regions[region].firstAlias
        if other == NoValue
        {
            return true
        }

        if not .isNameSaid(.graph.regions[region].flags, .graph.regions[region].root, said)
        {
            return false
        }

        while other != NoValue
        {
            let named = .graph.aliases[other]
            if not .isNameSaid(named.flags, named.root, said)
            {
                return false
            }

            other = named.next
        }

        return true
    }

    private mtd isNameSaid(flags: RegionFlags, root: u32, said: *const StrictPlace)->bool
    {
        if not (flags & .Param) and not (flags & .Global)
        {
            return true
        }

        let goal = flags & .Global ? PlaceRoot.Global : .Param
        for ref place in .allowedPlace where place.root == goal and place.index == root and place.count == said.count
        {
            if startsPlace(place, said)
            {
                return true
            }
        }

        return false
    }

    // Returns whether only one place has the objects of a region, whatever the variables of the function that show them.
    private mtd const isOnlyIn(region, holder: u32, from: u64)->bool
    {
        let item = ref .graph.regions[region]
        if item.firstAlias != NoValue or item.flags & .Param or item.flags & .Global
        {
            return false
        }

        var link = item.firstLink
        while link != NoValue
        {
            let part  = ref .graph.links[link]
            let other = .graph.find(part.region)
            link = part.next
            if .graph.regions[other].flags == .Local or other == holder and (part.first == from or from == AnyOffset)
            {
                continue
            }

            return false
        }

        return true
    }

    // Returns whether a link is the one that leads to one of the `allowed` places.
    private mtd isStatedWay(step: *const MemoryRoot, link: *const RegionLink, allowed: [..] const MemoryPlace)->bool
    {
        for ref place, i in allowed where place.holder != NoValue and (place.from == link.first or place.from == AnyOffset)
        {
            if .graph.find(place.holder) == .graph.find(link.region) and
               .covers(place, step) and
               .isOnlyWay(cast(u32, i))
            {
                return true
            }
        }

        return false
    }

    // Returns whether a part of a region is in a place.
    private mtd covers(place: *const MemoryPlace, step: *const MemoryRoot)->bool
    {
        if .graph.find(place.region) != step.region or .isJudging and step.shown != NoValue and not .isView(place, step)
        {
            return false
        }

        return place.size == WholeSize or
               step.first != AnyOffset and
               step.first >= place.first and
               step.size != WholeSize and
               step.first + step.size <= place.first + place.size
    }

    // Returns whether a place is an address, and names the object that it shows. Any other place names only what it owns.
    private mtd const isView(place: *const MemoryPlace, step: *const MemoryRoot)->bool
    {
        let kind = .program!.types.storageKind(place.type)
        return place.type == Native.Invalid or step.hops == 0 and place.size != WholeSize and (TypeTable.isAddress(kind) or TypeTable.isPair(kind))
    }

    // Returns whether the function says that it ends a part of every object of a type that has this part of a region.
    private mtd isInClass(step: *const MemoryRoot, type: TypeId)->bool
    {
        if type == Native.Invalid
        {
            return false
        }

        for ref known in .classes where .isJudging
        {
            let isSame = .types.endsWith(known.type, type)
            if known.count == 0 and isSame
            {
                return true
            }

            if known.count != 0
            {
                let field = known.steps[0]
                let isIn  = startsWith(ref .program!.types, type, known.type) and
                            step.first != AnyOffset and
                            step.first >= field.first and
                            step.size != WholeSize and
                            step.first + step.size <= field.first + field.size
                let held = .typeAt(known.type, field.first, field.size)
                if isIn or held != Native.Invalid and .types.ownsInside(held, type)
                {
                    return true
                }
            }
        }

        return false
    }

    // ------------------------------------------------------------------------------------------------
    // What an event ends

    private mtd push(region: u32)
    {
        let index = .graph.find(region)
        if .stamps[index] != .stamp and not .graph.isFixed(index)
        {
            .stamps[index] = .stamp
            .queue.add(index)
        }
    }

    // Lists the regions that an event ends.
    private mtd spread(event: *MemoryEvent)
    {
        .stamp += 1
        .queue.clear()
        .releasedItems.clear()
        .firstGuess = 0
        .lastGuess  = 0
        let place = event.place
        event.isWholeList = event.kind != .Ends and
                            event.kind != .Class and
                            .signatures!.structs.hasLists and
                            not .isListAlone(ref place)
        .firstFound     = cast(u32, .foundParts.count)
        event.firstPart = .firstFound
        defer event.partCount = cast(u32, .foundParts.count) - event.firstPart
        // A variable that holds for a block goes, and the block keeps what it has.
        if event.kind == .Leaves and event.isStay
        {
            .push(place.region)
            event.firstRegion = cast(u32, .ended.count)
            for region in .queue
            {
                .ended.add(region)
            }

            event.regionCount = cast(u32, .ended.count) - event.firstRegion
            return
        }

        if event.kind == .Class
        {
            let held = event.isStorage ? place.type : .typeAt(place.type, place.first, place.size)
            let isSaid = .isSaidAny(event)
            .graph.steps += .graph.regions.count / 4
            for i in .graph.regions.count where .graph.ups[i] == i and
                                                not .graph.isFixed(cast(u32, i)) and
                                                not (isSaid and .isCallerView(cast(u32, i)))
            {
                let type = .graph.regions[i].type
                if .graph.regions[i].isLoose and .graph.regions[i].flags != .Zero
                {
                    .foundParts.add({cast(u32, i), held})
                }

                if .graph.regions[i].flags & .Local and type == Native.Invalid
                {
                    continue
                }

                // What hangs from a variable of the function without such an object ends with this variable only.
                if event.isStorage and not .canBeIn(cast(u32, i), held, 0)
                {
                    // Nobody releases a variable of the function, but the call can end what such an object owns there.
                    if .graph.regions[i].flags & .Local and .types.holds(type, held)
                    {
                        .pushWords(cast(u32, i), 0, WholeSize, event)
                    }

                    continue
                }

                if .endsRegion(held, cast(u32, i), event.isStorage)
                {
                    .push(cast(u32, i))
                }
            }
        }
        else
        {
            let region = .graph.find(place.region)
            if event.isStorage
            {
                .push(region)
            }

            .pushWords(region, place.first, place.size, event)
            let owned = .queue.count
            .pushParts(region, place.first, place.size, place.type)
            .firstGuess = .queue.count
            .pushOthers(region, place.type, owned, event)
            .lastGuess = .queue.count
            if not .classes.isEmpty()
            {
                .pushGiven(region, ref place)
            }
        }

        .spreadDown(event)
    }

    // Adds the parameters that can be a part of what ends, when only a clause `ends any` says this end. A call keeps apart from what such a clause
    // ends the texts and the slices that it gives, and what it moves, but not the objects: these can be the very ones that the function ends.
    private mtd pushGiven(region: u32, place: *const MemoryPlace)
    {
        let types = ref .program!.types
        let type  = .graph.regions[region].type
        for ref known in .classes
        {
            let field = known.steps[0]
            let held  = known.count == 0 ? known.type : .typeAt(known.type, field.first, field.size)
            let isIts = known.count != 0 and
                        type != Native.Invalid and
                        startsWith(types, type, known.type) and
                        meets(place.first, place.size, field.first, field.size)
            if held == Native.Invalid or not isIts and not (known.count == 0 ? .types.holds(held, type) : .types.ownsInside(held, type))
            {
                continue
            }

            .graph.steps += .graph.regions.count / 4
            for i in .graph.regions.count where .graph.ups[i] == i and .graph.regions[i].flags & .Param
            {
                let given = cast(u32, i)
                if given != region and not .isCallerView(given) and .endsRegion(held, given, known.count == 0) and not .isHolderOf(given, region)
                {
                    .push(given)
                }
            }
        }
    }

    // Returns whether a region is what a text or a slice of the caller shows, or a value that the caller gave up.
    private mtd const isCallerView(region: u32)->bool
    {
        let item = ref .graph.regions[region]
        let info = unwrap .info
        if item.flags & .Given
        {
            return true
        }

        if item.flags != .Param or item.firstAlias != NoValue or item.root >= info.paramCount
        {
            return false
        }

        // Another object can show it too, but it is in none.
        var at = item.firstLink
        while at != NoValue
        {
            if .graph.links[at].kind != .Shown
            {
                return false
            }

            at = .graph.links[at].next
        }

        let types = ref .program!.types
        return TypeTable.isPair(types.storageKind(types.plainOf(.program.params[info.firstParam + item.root].type)))
    }

    // Returns whether a region is a part of an object, in it or behind what it owns. Each region is seen once: in a dense graph, the paths are too
    // many to follow each one.
    private mtd isHolderOf(holder, region: u32)->bool
    {
        const MaxDepth = 8_u32
        if region == holder
        {
            return true
        }

        var found: Array!{u32}
        found.add(region)
        var first = 0_u64
        for _ in MaxDepth
        {
            let last = found.count
            if first == last
            {
                break
            }

            for i in first until last
            {
                var at = .graph.regions[found[i]].firstLink
                while at != NoValue
                {
                    let link = .graph.links[at]
                    at = link.next
                    if link.kind != .Inside
                    {
                        continue
                    }

                    let next = .graph.find(link.region)
                    if next == holder
                    {
                        return true
                    }

                    if not found.contains(next)
                    {
                        found.add(next)
                    }
                }
            }

            first = last
        }

        return false
    }

    // Returns whether a part is one that a call found in an object without a type, and that the ended type cannot own. The caller asks it for an
    // object that ends only because this type may own it: what is in such an object is in the content too, so that only what the type owns ends
    // there. That the part has a value of the ended type does not put it there. A part that trusted code made from bytes stays.
    private mtd isStranger(event: *const MemoryEvent, region, part: u32)->bool
    {
        let held = .graph.regions[part].type
        let type = event.place.type
        return type != Native.Invalid and
               held != Native.Invalid and
               .graph.regions[part].isLoose and
               .graph.regions[region].type == Native.Invalid and
               not .graph.regions[part].isCarved and
               not .types.ownsInside(type, held)
    }

    // Adds what the regions found so far own, and gives them all to the event.
    private mtd spreadDown(event: *MemoryEvent)
    {
        var at = 0_u64
        while at < .queue.count
        {
            let region = .queue[at]
            at += 1
            .graph.steps += 1
            .pushWords(region, 0, WholeSize, event)
            let isAll   = .endsItems(event) or not .hasItem(region)
            let isGuess = at > .firstGuess and at <= .lastGuess
            for i in .backStart[region] until .backStart[region + 1]
            {
                let part = .backLinks[i].region
                if (isAll or not .isItemOf(region, part)) and not (isGuess and .isStranger(event, region, part))
                {
                    .push(part)
                }
            }
        }

        if event.drops != Native.Invalid
        {
            .keepStorage(event)
        }

        // Constants stay, whatever the variable that also shows them.
        event.firstRegion = cast(u32, .ended.count)
        for region in .queue.toSlice() where not .graph.regions[.graph.find(region)].isSealed
        {
            .ended.add(region)
        }

        event.regionCount = cast(u32, .ended.count) - event.firstRegion
        event.hasItems    = event.isList or not .releasedItems.isEmpty()
    }

    // Returns whether a region can be an object that ends with the content of a type, or with an object of this type itself.
    private mtd endsRegion(held: TypeId, region: u32, isStorage: bool)->bool
    {
        let item = ref .graph.regions[region]
        var link = item.isCarved ? item.firstLink : NoValue
        while link != NoValue
        {
            // Its type does not tell where it is: what it was made from does.
            let part = ref .graph.links[link]
            let type = .graph.regions[.graph.find(part.region)].type
            if part.kind == .Inside and (.types.holds(type, held) or .types.holds(held, type))
            {
                return true
            }

            link = part.next
        }

        if item.firstType == NoValue
        {
            return isStorage ? .types.endsWith(held, item.type) : .types.ownsInside(held, item.type)
        }

        var at = item.firstType
        while at != NoValue
        {
            let known = .graph.regionTypes[at]
            if isStorage ? .types.endsWith(held, known.type) : .types.ownsInside(held, known.type)
            {
                return true
            }

            at = known.next
        }

        return false
    }

    // Leaves out the places that have the values whose content ends: another value comes there.
    private mtd keepStorage(event: *const MemoryEvent)
    {
        var count = 0_u64
        for region in .queue.toSlice()
        {
            let type = .graph.regions[region].type
            if type == Native.Invalid or .types.ownsInside(event.drops, type) or .releasedItems.contains(region) or event.isList and .types.endsWith(event.drops, type)
            {
                .queue[count] = region
                count         += 1
            }
        }

        .queue.resize(count)
        for i in event.firstPart until .foundParts.count
        {
            .foundParts[i].type = event.drops
        }
    }

    // Returns whether `drops` says what an event ends: what a value of a generic type owns, in what the function receives.
    private mtd isDropSaid(event: *const MemoryEvent)->bool
    {
        let type = event.effectType != Native.Invalid ? event.effectType : event.drops != Native.Invalid ? event.drops : event.kind == .Drops or event.kind == .Moves ? event.place.type : 0_u32
        if type == Native.Invalid
        {
            return false
        }

        for ref clause in .signatures!.of(.index).clauses where clause.kind == .Drops
        {
            if .program!.types.plainOf(.program.clausePlaces[clause.firstPlace].type) == .program.types.plainOf(type)
            {
                return true
            }
        }

        return false
    }

    // Does the same for the place that the caller knows. A parameter of the type itself is one value, and the clause says nothing of what
    // it leads to.
    private mtd isDropSaidIn(event: *const MemoryEvent, root: *const MemoryRoot)->bool
    {
        let info  = unwrap .info
        let types = ref .program!.types
        if root.flags & .Param and root.index < info.paramCount
        {
            let given = types.plainOf(.program.params[info.firstParam + root.index].type)
            if TypeTable.isAddress(types.kindOf(given))
            {
                for ref clause in .signatures!.of(.index).clauses where clause.kind == .Drops
                {
                    if types.plainOf(.program.clausePlaces[clause.firstPlace].type) == given
                    {
                        return false
                    }
                }
            }
        }

        return .isDropSaid(event)
    }

    // Returns whether `drops` names the type of a union that gets another case, or a type around it.
    private mtd isCaseSaid(event: *const MemoryEvent)->bool
    {
        for ref clause in .signatures!.of(.index).clauses where clause.kind == .Drops
        {
            let type = .program!.types.plainOf(.program.clausePlaces[clause.firstPlace].type)
            if type == event.place.type or .types.holds(type, event.place.type)
            {
                return true
            }
        }

        return false
    }

    // Returns whether a region can be an object of a type that a call releases, or a part of one.
    private mtd canBeIn(region: u32, goal: TypeId, depth: u32)->bool
    {
        const MaxDepth = 8_u32
        let item = ref .graph.regions[region]
        if .graph.isOne(region) and (item.flags == .Local or item.flags == .Result)
        {
            return false
        }

        if depth == MaxDepth or
           item.isMixed or
           item.isLost or
           item.firstAlias != NoValue or
           item.flags != .Zero or
           .outside[region] != OnlyLocal or
           not .graph.hasPlace(region) or
           .types.holds(item.type, goal)
        {
            return true
        }

        var at = item.firstLink
        while at != NoValue
        {
            let link = .graph.links[at]
            at = link.next
            if link.kind == .Same and .canBeIn(.graph.find(link.region), goal, depth)
            {
                return true
            }

            if link.kind == .Inside
            {
                let holder = .graph.find(link.region)
                if item.isLoose and .types.ownsInside(.graph.regions[holder].type, goal) or .canBeIn(holder, goal, depth + 1)
                {
                    return true
                }
            }
        }

        return false
    }

    private mtd pushWords(region: u32, first, size: u64, event: *const MemoryEvent)
    {
        var at = .graph.regions[region].firstWord
        while at != NoValue
        {
            let word = .graph.words[at]
            if word.isItem and .endsItems(event) and meets(word.offset, 8, first, size)
            {
                .pushItem(event, region, .graph.find(word.target))
            }
            else if not word.isItem and
                    (word.use == .Owned or word.use == .Unknown) and
                    meets(word.offset, 8, first, size)
            {
                .push(word.target)
            }

            at = word.next
        }
    }

    // Adds what can be a part of the content that ends, and that calls gave without saying where it is.
    private mtd pushParts(region: u32, first, size: u64, type: TypeId)
    {
        let steps = ref .partSteps
        steps.clear()
        steps.add(MemoryRoot{region: region, first: first, size: size})
        .partSeen.start(.graph.regions.count)
        discard .partSeen.add(region)
        .outlineSeen.clear()
        .partAsked.start(4 * .graph.regions.count)
        .visits.start(.graph.regions.count)
        var isLoose: bool
        var at = 0_u64
        while at < steps.count and not .graph.isOver()
        {
            let step = steps[at]
            .graph.steps += .backStart[step.region + 1] - .backStart[step.region] + 1
            for i in .backStart[step.region] until .backStart[step.region + 1]
            {
                if .backLinks[i].kind != .Same
                {
                    .pushPart(ref step, ref .backLinks[i], region, type, isLoose)
                    continue
                }

                let outline = .backLinks[i].region
                let part    = mixed(mixed(2 * cast(u64, outline) + (isLoose ? 1_u64 : 0), step.first), step.size)
                if .outlineSeen.contains(part)
                {
                    continue
                }

                .outlineSeen.set(part, 1)
                .graph.steps += .backStart[outline + 1] - .backStart[outline]
                for k in .backStart[outline] until .backStart[outline + 1]
                {
                    .pushPart(ref step, ref .backLinks[k], region, type, isLoose)
                }
            }

            isLoose = isLoose or .graph.regions[step.region].isLoose
            var link = .graph.regions[step.region].firstLink
            while link != NoValue
            {
                let part = .graph.links[link]
                let goal = .graph.find(part.region)
                if part.kind == .Inside and .partSeen.add(goal)
                {
                    steps.add(MemoryRoot{region: goal, first: part.first, size: part.size})
                }
                else if part.kind == .Same and .partSeen.add(goal)
                {
                    steps.add(MemoryRoot{region: goal, first: step.first, size: step.size})
                }

                link = part.next
            }

            at += 1
        }
    }

    // Adds one of these parts, which belongs to the place of a step.
    private mtd pushPart(step: *const MemoryRoot, back: *const RegionLink, region: u32, type: TypeId, isLoose: bool)
    {
        if not meets(back.first, back.size, step.first, step.size)
        {
            return
        }

        // Many links lead to the same part, and the answer is the same for each.
        let part = back.region
        if not .partAsked.add(4 * part + (isLoose ? 1_u32 : 0) + (part == step.region ? 2_u32 : 0))
        {
            return
        }

        if part == step.region and .graph.regions[part].isLoose
        {
            // It stands for what a call found inside it too.
            // Many ways lead to the same part, one after the other.
            var isKnown: bool
            for known in rangeOf(ref .foundParts, .firstFound, cast(u32, .foundParts.count) - .firstFound)
            {
                isKnown = isKnown or known.region == part and known.type == type
            }

            if not isKnown
            {
                .foundParts.add({part, type})
            }
        }

        if part != region and .graph.regions[part].isCarved
        {
            .push(part)
        }
        else if part != region and .graph.regions[part].isLoose
        {
            let held = .graph.regions[part].type
            if .types.ownsInside(type, held)
            {
                .push(part)
            }
            else if .types.holds(type, held) or .types.holds(held, type)
            {
                // A part of the place, or more than it: only what it owns ends.
                .pushInside(part, region, type, true)
            }
        }

        if isLoose
        {
            .pushInside(part, region, type, false)
        }
    }

    // Adds the regions of a content that a type can have, from `start` down. The region of the event can stand for several objects.
    private mtd pushInside(start, event: u32, type: TypeId, isAny: bool)
    {
        if not .visits.add(start)
        {
            return
        }

        var seen: Array!{u32}
        seen.add(start)
        var at = 0_u64
        while at < seen.count
        {
            let region = seen[at]
            at += 1
            .graph.steps += .backStart[region + 1] - .backStart[region] + 1
            let isEvent = region == event and not isAny and not .graph.regions[region].isLoose
            if not isEvent and
               not .graph.regions[region].isOutline and
               .types.ownsInside(type, .graph.regions[region].type)
            {
                .push(region)
            }

            for i in .backStart[region] until .backStart[region + 1]
            {
                let part = .backLinks[i].region
                if .visits.add(part)
                {
                    seen.add(part)
                }
                else if isAny and part == event and .types.ownsInside(type, .graph.regions[event].type)
                {
                    .push(event)
                }
            }
        }
    }

    // Returns whether a region is only in an object that one of the first `owned` regions of the queue has: an owner is not in itself, so that this
    // region is none of them.
    private mtd isBelow(region: u32, owned: u64, depth: u32)->bool
    {
        const MaxDepth = 6_u32
        let item = ref .graph.regions[region]
        if depth == MaxDepth or
           item.flags != .Zero or
           item.isLoose or
           item.isLost or
           item.isOutline or
           item.firstAlias != NoValue
        {
            return false
        }

        var isKnown: bool
        var at = item.firstLink
        while at != NoValue
        {
            let link   = .graph.links[at]
            let holder = .graph.find(link.region)
            at = link.next
            .graph.steps += 1
            if link.kind == .Shown
            {
                // A view does not tell where the object is.
                continue
            }

            if link.kind != .Inside or not Slice.contains(.queue.toSlice()[0 until owned], holder) and not .isBelow(holder, owned, depth + 1)
            {
                return false
            }

            isKnown = true
        }

        return isKnown
    }

    // Adds what others can show of the content that ends.
    private mtd pushOthers(region: u32, type: TypeId, owned: u64, event: *MemoryEvent)
    {
        let kind = Slice.contains(.lentOut.toSlice(), region) ? OfOthers : .reachAt(region, event)
        if kind == OnlyLocal
        {
            .pushOwnViews(region)
            return
        }

        .listHolders(region)
        .graph.steps += .graph.regions.count / 4
        for i in .graph.regions.count where .graph.ups[i] == i and not .graph.regions[i].isShowing
        {
            if .reachAt(cast(u32, i), event) + kind > 2 and
               .endsRegion(type, cast(u32, i), false) and
               (i != region or kind == OfOthers) and
               not .isApart(cast(u32, i), 0, event) and
               not .isSaidApart(cast(u32, i), event) and
               not .isBelow(cast(u32, i), owned, 0)
            {
                event.hasLost = event.hasLost or .canSay and .isAssumedApart(cast(u32, i), event)
                .hasLost      = .hasLost or event.hasLost
                .push(cast(u32, i))
            }
        }
    }

    // ------------------------------------------------------------------------------------------------
    // Signature against body

    // Compares what the function ends with its clauses.
    private mtd judgeEvents()
    {
        .isJudging = true
        defer .isJudging = false
        for i in .events.count
        {
            let event = .events[i]
            if event.isGiven or event.isHidden
            {
                continue
            }

            if not .judgeItemEnd(ref event)
            {
                continue
            }

            if event.kind == .Drops and
               event.place.base != NoValue and
               .slotOf[event.place.base] != NoValue
            {
                // A variable of the function ends with what it owns, whatever can show it.
                continue
            }

            if event.kind == .Class
            {
                if not .isHandedOver(event.effect)
                {
                    .judgeClass(ref event)
                }

                continue
            }

            if .isNewObject(event.place.base) and .graph.find(.regionOf[event.place.base]) == .graph.find(event.place.region)
            {
                continue
            }

            var first = event.place.first
            var size  = event.place.size
            if event.kind == .Ends and event.place.indexedSize != 0 and not .isInferred() and event.place.base != NoValue
            {
                let root = .paramOf(.sourceOf(event.place.base), 0)
                if root < .paramPlace.count and .graph.find(.paramPlace[root].region) == .graph.find(event.place.region)
                {
                    // The clause must cover every possible element. The event itself still ends an unknown element.
                    first = event.place.indexedFirst
                    size  = event.place.indexedSize
                }
            }

            .climb(event.place.region, first, size, .allowed.toSlice(), event.place.base)
            let isWhole = .isInWhole(event.place.region)
            var isFound, isFirstHeld: bool
            for ref root in .climbed
            {
                if isWhole and root.shown == NoValue and root.flags & .Param and .climbed.count > 1
                {
                    // The part has nothing of the whole struct, which its type names.
                    continue
                }

                let isOwn = root.flags == .Local or
                            root.flags == .Fixed or
                            root.flags == .Result or
                            root.flags & .Given
                if isOwn and (root.shown == NoValue or not (root.flags & .Param))
                {
                    continue
                }

                if root.flags & .Param and root.shown == NoValue and .isDropSaidIn(ref event, root)
                {
                    continue
                }

                if event.effect != NoValue and (.isHanded(root) or .isDropSaidIn(ref event, root)) or root.flags == .Global and (.takesItsLock(root.index) or event.given != NoValue and .isShared(event.at, root.index))
                {
                    continue
                }

                // A value of a generic type can be a union: `drops` says that this value ends.
                if event.isCase and .isInferred() and .isCaseSaid(ref event)
                {
                    continue
                }

                if event.kind == .Moves and not .hasOwned(ref event.place)
                {
                    continue
                }

                if .isInferred()
                {
                    // The place can be that of one parameter or of another one: the callers have to know each of them. A view of what
                    // the first one owns is no other place. One that is too far from what they give is as in any other function.
                    let isHeld = .isHolder(root)
                    if not isFound or isHeld or not isFirstHeld and root.hops == 0
                    {
                        var place = .factOf(root, true)

                        // The callers find by themselves what a union of their own object shows.
                        let isKnown = place.root == .Param and place.count == 2 and place.type == Native.Invalid
                        if .program!.checksClauses and not isKnown and .isVague(root)
                        {
                            .nameEnded(ref event, root, ref place)
                        }

                        let isFar = place.root == .Class or .program.checksClauses
                        if isFar and .endSilently(ref event)
                        {
                            .hasSilentEnd = true
                        }
                        else
                        {
                            .addFound(StrictFact{kind: .Ends, place: place, origin: place.root == .Class ? .originOf(root) : StrictOrigin{}})
                        }
                    }

                    isFirstHeld = isFound ? isFirstHeld : isHeld
                    isFound     = true
                    continue
                }

                if .isToldByOwner()
                {
                    break
                }

                let isSilent = .endSilently(ref event)
                if not isSilent or .isFirstTime()
                {
                    let known = .findings!.count
                    let text  = .placeText(root)
                    .report(.StrictErrMissingClause, event.at, {"value", String.from(.eventName(ref event))}, {"what", Format.toString("ends %", text)})
                    .keepSilent(isSilent, known)
                }

                break
            }

            if isFound
            {
                .addFurther(ref event)
            }
        }
    }

    // Tells what an event ends in the objects of a chain: the function follows it, and its callers only know the first one by its place.
    private mtd addFurther(event: *const MemoryEvent)
    {
        let base    = event.place.base
        let isFirst = base != NoValue and .paramOf(.sourceOf(base), 0) != NoValue
        if isFirst or event.place.region == NoValue or not .isInCircle(.graph.find(event.place.region))
        {
            return
        }

        var place: StrictPlace
        .nameEnded(event, MemoryRoot{shown: event.place.region}, ref place)
        if place.root == .Class and place.type != Native.Invalid and not .addSecond(event, place.type)
        {
            .addFound(StrictFact{kind: .Ends, place: place})
        }
    }

    // Tells what an event ends in the object that a field of a parameter shows, or in a parameter that this field received, and returns whether
    // it can be nothing else.
    private mtd addSecond(event: *const MemoryEvent, type: TypeId)->bool
    {
        const MaxStores = 8_u64
        let isCalled = event.wayFirst != AnyOffset
        let way      = isCalled ? MemoryPlace{region: event.wayRegion, first: event.wayAt, size: 8, base: event.wayBase} : .wayOf(event.place.base, 0)
        if way.base == NoValue or
           way.first == AnyOffset or
           event.place.first == AnyOffset or
           event.place.size == WholeSize or
           .isShared(way.region, way.first, way.size)
        {
            return false
        }

        // An object that the function made only shows what it received.
        let owner = .paramOf(.sourceOf(way.base), 0)
        if owner == NoValue and not .isNewObject(way.base)
        {
            return false
        }

        let region = .graph.find(way.region)
        var given: Array!{u32}
        for ref store in .stores where .graph.find(store.target.region) == region and
                                       meets(store.target.first, store.target.size, way.first, way.size)
        {
            var origin = NoSource
            if store.callee != NoValue
            {
                origin = store.named
            }
            else if store.base != NoValue and store.first == 0
            {
                origin = .sourceOf(store.base)
            }

            let param = origin != NoSource ? .paramOf(origin, 0) : NoValue
            if param == NoValue or given.count == MaxStores
            {
                return false
            }

            given.add(param)
        }

        let part = StrictStep{event.place.first, event.place.size}
        for param in given
        {
            var place = StrictPlace{root: .Param, index: param, type: type, count: 1}
            place.steps[0] = part
            .addFound(StrictFact{kind: .Ends, place: place})
        }

        if owner != NoValue
        {
            var place = StrictPlace{root: .Param, index: owner, type: type, count: 2}
            place.steps[0] = {way.first, way.size}
            place.steps[1] = part
            .addFound(StrictFact{kind: .Ends, place: place})
        }

        return true
    }

    // Returns the field of a parameter that a value was read from, directly or by a variable that receives one value, or a place without a base.
    private mtd wayOf(value: u32, depth: u32)->MemoryPlace
    {
        const MaxDepth = 4_u32
        if value == NoValue or depth > MaxDepth or not .isAddress(value)
        {
            return {}
        }

        .findWriters()
        let base = .sourceValue(value)
        let at   = .writers[base]
        if .writes[base] != 1 or at == NoValue
        {
            return {}
        }

        let inst = ref .code!.code[at]
        if inst.op != .Load or .shiftOf[base] != 0 or not .isAddress(inst.a)
        {
            return {}
        }

        let place = .placeAt(inst.a, inst.imm, 8)
        if place.base != NoValue and .paramOf(.sourceOf(place.base), 0) != NoValue
        {
            return place
        }

        let owner = .graph.find(place.region)
        if .graph.regions[owner].flags != .Local or not .graph.isOne(owner) or place.first == AnyOffset
        {
            return {}
        }

        var from = NoValue
        for ref store in .stores where .graph.find(store.target.region) == owner and meets(store.target.first, store.target.size, place.first, 8)
        {
            if from != NoValue or store.base == NoValue or store.callee != NoValue
            {
                return {}
            }

            from = store.base
        }

        return .wayOf(from, depth + 1)
    }

    // Returns whether the addresses of an object lead to another one of the same region.
    private mtd isInCircle(region: u32)->bool
    {
        const MaxRegions = 32_u64
        .stamp += 1
        .queue.clear()
        .queue.add(region)
        var at = 0_u64
        while at < .queue.count and at < MaxRegions
        {
            var word = .graph.regions[.queue[at]].firstWord
            at += 1
            while word != NoValue
            {
                let item = .graph.words[word]
                word         = item.next
                .graph.steps += 1
                if item.use == .None or item.use == .Owned
                {
                    continue
                }

                if .graph.find(item.target) == region
                {
                    return true
                }

                .push(item.target)
            }
        }

        return false
    }

    // Returns whether the parameter or the global that a place was found from owns this place, rather than shows it.
    private mtd isHolder(root: *const MemoryRoot)->bool
    {
        if root.shown == NoValue
        {
            return true
        }

        if root.hops != 0
        {
            return .isInList(root)
        }

        let isParam = root.flags & .Param and root.index < .info!.paramCount
        let type    = isParam ? .paramPlace[root.index].type : root.flags & .Global ? .program!.symbols[root.index].type : Native.Invalid
        return type != Native.Invalid and
               root.first != AnyOffset and
               .types.wordAt(type, root.first).use == .Owned
    }

    // Returns whether a value came to the function with `#move`, in `region`. The call says to the caller what its end does.
    private mtd isHandedOver(region: u32)->bool
    {
        if region == NoValue
        {
            return false
        }

        .climb(region, 0, WholeSize, [])
        for ref root in .climbed where not .isHanded(root)
        {
            return false
        }

        return not .climbed.isEmpty()
    }

    private mtd const isHanded(root: *const MemoryRoot)->bool
    {
        let info = unwrap .info
        return root.flags & .Given and
               root.index < info.paramCount and
               .program!.params[info.firstParam + root.index].isMove
    }

    private mtd judgeClass(event: *const MemoryEvent)
    {
        if .isOwn(event) or .isSaidAny(event)
        {
            return
        }

        var place = StrictPlace{root: .Class, type: event.place.type}
        if not event.isStorage
        {
            place.count    = 1
            place.steps[0] = {event.place.first, event.place.size}
        }

        let isSilent = .endSilently(event)
        if isSilent
        {
            .hasSilentEnd = true
            if .isInferred() or not .isFirstTime()
            {
                return
            }
        }

        if .isInferred()
        {
            .addFound(StrictFact{kind: .Ends, place: place, origin: .originBefore(event)})
            return
        }

        if .isToldByOwner()
        {
            return
        }

        let known = .findings!.count
        .report(.StrictErrMissingClause, event.at, {"value", String.from(.eventName(event))}, {"what", Format.toString("ends any %", .classText(ref place))})
        .keepSilent(isSilent, known)
    }

    // Returns whether a call ends a hidden field of every object of a type, which a clause does not have to say.
    private mtd isHiddenAny(event: *const MemoryEvent)->bool => not event.isStorage and .hiddenIn(event.place.type, event.place.first, event.place.size).type != Native.Invalid

    // Returns whether a clause `ends any` of the function covers a call with one.
    private mtd isSaidAny(event: *const MemoryEvent)->bool
    {
        for ref known in .classes
        {
            if known.count == 0 and (known.type == event.place.type or .types.endsWith(known.type, event.place.type))
            {
                return true
            }

            if known.count != 0 and
               known.type == event.place.type and
               not event.isStorage and
               event.place.first >= known.steps[0].first and
               event.place.first + event.place.size <= known.steps[0].first + known.steps[0].size
            {
                return true
            }
        }

        return false
    }

    // Returns the part of a parameter that an object was found from, for the check of the clauses.
    private mtd const originOf(root: *const MemoryRoot)->StrictOrigin
    {
        let isParam = root.flags & .Param and not (root.flags & .Global) and root.index < .info!.paramCount
        return isParam and .program!.checksClauses ? StrictOrigin{root.index + 1, {root.first, root.size}} : {}
    }

    // Returns the same for a call that ends a class of what one of its arguments leads to.
    private mtd originBefore(event: *const MemoryEvent)->StrictOrigin
    {
        let value = .originValue(event)
        if value == NoValue
        {
            return {}
        }

        var result: StrictOrigin
        let part  = event.origin.part
        let isAll = part.first == AnyOffset or part.size == WholeSize
        .climb(.regionOf[value], isAll ? .shiftOf[value] : shifted(.shiftOf[value], part.first), part.size, [], value)
        for ref root in .climbed
        {
            let origin = .originOf(root)
            if origin.param == 0 or result.param and not isSameOrigin(ref result, ref origin)
            {
                return {}
            }

            result = origin
        }

        return result
    }

    // Returns the argument of a call that alone leads to the class that it ends, or `NoValue`.
    private mtd originValue(event: *const MemoryEvent)->IrValue
    {
        if event.origin.param == 0
        {
            return NoValue
        }

        let value = .argumentOf(.argumentsOf(event.at), ref .program!.functions[event.callee], event.origin.param - 1)
        return value != NoValue and .isAddress(value) and not .isError(value) ? value : NoValue
    }

    // Returns whether what a call ends hangs from variables of the function, which nobody else can reach.
    //
    // The callee finds its objects in its arguments and in the variables of the program: a signature does not say which ones it
    // reads, so any variable that leads to the type counts.
    private mtd isOwn(event: *const MemoryEvent)->bool
    {
        let code = unwrap .code
        let goal = event.place.type
        let inst = ref code.code[event.at]
        if inst.op != .Call or event.callee == NoValue
        {
            return false
        }

        // The callee said which argument leads there.
        let origin = .originValue(event)
        for type in .signatures!.structs.globals where origin == NoValue and .types.reaches(type, goal)
        {
            return false
        }

        var one: [1] IrValue = [origin]
        let args = origin == NoValue ? rangeOf(ref code.arguments, inst.b, inst.imm) : one[0 to 0]
        .stamp += 1
        .queue.clear()
        for value in args
        {
            if .isAddress(value) and not .isError(value)
            {
                .push(.regionOf[value])
            }
        }

        // Only a part of this argument leads there.
        let part  = event.origin.part
        let start = origin != NoValue and part.size != WholeSize ? shifted(.shiftOf[origin], part.first) : AnyOffset
        var isHeld: bool
        var at    = 0_u64
        while at < .queue.count
        {
            let region  = .queue[at]
            let isStart = at == 0 and start != AnyOffset
            at     += 1
            isHeld = isHeld or .canGive(.graph.regions[region].type, goal)
            if .isOther(region, goal)
            {
                return false
            }

            var word = .graph.regions[region].firstWord
            while word != NoValue
            {
                let item = .graph.words[word]
                if item.offset != HeadOffset and (not isStart or meets(item.offset, item.size, start, part.size))
                {
                    .push(item.target)
                }

                word = item.next
            }

            // What a call put in a list is there by its links only.
            var link = .graph.regions[region].firstLink
            while link != NoValue
            {
                let item = .graph.links[link]
                if item.kind != .Shown
                {
                    .push(item.region)
                }

                link = item.next
            }
        }

        // Nothing here has one: the call ends what its caller does not see.
        if not isHeld
        {
            return false
        }

        // A call that had an object from elsewhere beside one of them can have put it there.
        for i in code.code.count where (code.code[i].op == .Call or code.code[i].op == .CallHost) and i != event.at
        {
            let given = rangeOf(ref code.arguments, code.code[i].b, code.code[i].imm)
            var hasOwn, hasOther: bool
            for value in given where .isAddress(value) and not .isError(value)
            {
                let region = .graph.find(.regionOf[value])
                hasOwn   = hasOwn or .stamps[region] == .stamp and .graph.regions[region].flags != .Fixed
                hasOther = hasOther or .isOther(region, goal)
            }

            if hasOwn and hasOther
            {
                return false
            }
        }

        return true
    }

    // Returns whether a function that has something of a type can find an object of type `goal` from it.
    private mtd canGive(type, goal: TypeId)->bool => .types.isOpaque(type) or
                                                     .program!.types.plainOf(type) == .program.types.plainOf(goal) or
                                                     .types.reaches(type, goal)

    // Returns whether a value is the place where the error of the function goes.
    private mtd isError(value: IrValue)->bool => .error != NoValue and .graph.find(.regionOf[value]) == .graph.find(.error)

    // Returns whether a region comes from elsewhere, and can lead to an object of a type.
    private mtd isOther(region: u32, goal: TypeId)->bool
    {
        let item = ref .graph.regions[region]
        return .outside[region] != OnlyLocal and .canGive(item.type, goal)
    }

    // Returns whether a value that moves had something that a view can show.
    private mtd hasOwned(place: *const MemoryPlace)->bool
    {
        var words: Array!{AddressWord}
        if place.type == Native.Invalid
        {
            return true
        }

        .listWords(place.type, 0, ref words)
        for word in words where word.use != .View
        {
            return true
        }

        return false
    }

    // Compares the views that leave with the signature.
    private mtd judgeStores()
    {
        let signature = .signatures!.of(.index)
        if signature.needsResult and not signature.isInferred and .info!.symbol != 0
        {
            let info = unwrap .info
            .reportAt(.StrictErrWrongResult, positionOf(unwrap .program, info.unit, info.node), {"sym", String.from(.program.simpleName(info.symbol))})
        }

        .judged.clear()
        .toldStores.clear()
        .farStores.clear()
        .carriedTo.clear()
        .carried.clear()
        .hasCarried = false
        .walks.clear()
        .resultShows.clear()
        .resultEscapes.clear()
        .madeAt = NoValue
        for i in .stores.count where not .graph.isOver()
        {
            if not .isJudged(cast(u32, i))
            {
                let store = .stores[i]
                .judgeStore(ref store)
                .judgeCarried(ref store)
                .judgeOtherGoals(ref store)
            }
        }

        .judgeOwnedResult()
    }

    // Finds the types of what a store gives as bytes, where a caller that looks for bytes finds none. `Invalid` is there too when it can also
    // give true bytes.
    private mtd readLost(store: *const MemoryStore)
    {
        .lost.clear()
        .lostFrom.clear()
        let source = .graph.find(store.source)

        // What a call keeps has no type here: the region has the type of the numbers whose bytes the callee keeps.
        let isTold = store.type == Native.Invalid and .graph.regions[source].isTold
        if not isTold and not isByte(store.type)
        {
            return
        }

        let bytes   = isTold ? Native.U8 : store.type
        var hasRest = .addLost(source, bytes, isTold)

        // What a field of an object shows is a region of its own, with the regions that the function stored there as its parts.
        var link = .graph.regions[source].firstLink
        while link != NoValue
        {
            let part = .graph.links[link]
            link = part.next
            if part.kind == .Inside and part.from == StoredPart
            {
                hasRest = .addLost(.graph.find(part.region), bytes, isTold) or hasRest
            }
        }

        if hasRest and not .lost.isEmpty()
        {
            .lost.add(Native.Invalid)
            .lostFrom.add(NoValue)
        }
    }

    // Adds the types of a region where one that looks for bytes finds none, only the numbers when a callee told whose bytes they are.
    // Returns whether it finds some with another type.
    private mtd addLost(region: u32, bytes: TypeId, isTold: bool)->bool
    {
        // A region that receives several addresses has the type of each one.
        let item = ref .graph.regions[region]
        if not item.isVaried
        {
            let isHidden = .hidesBytes(item.type, bytes) and (not isTold or .areNumbers(item.type))
            if isHidden
            {
                .lost.add(item.type)
                .lostFrom.add(region)
            }

            return not isHidden
        }

        var result: bool
        var at = item.firstType
        while at != NoValue
        {
            let known = .graph.regionTypes[at]
            if .hidesBytes(known.type, bytes) and (not isTold or .areNumbers(known.type))
            {
                .lost.add(known.type)
                .lostFrom.add(region)
            }
            else
            {
                result = true
            }

            at = known.next
        }

        return result
    }

    // Returns the type of the numbers whose bytes leave a function that has clauses, or `Invalid`. Its callers only tie these bytes to the
    // numbers when the signature names the view of the numbers itself.
    private mtd lostBytes(store: *const MemoryStore)->TypeId
    {
        .readLost(store)
        if .lost.isEmpty()
        {
            return Native.Invalid
        }

        for type in .lost where type != Native.Invalid and not .areNumbers(type)
        {
            // The number is a field: a caller finds an object there.
            return type
        }

        for type, i in .lost where type != Native.Invalid and not .isPartNamed(.lostFrom[i], 0)
        {
            return type
        }

        return Native.Invalid
    }

    // Returns whether the signature names an address that shows a region of numbers, or each region that it is a part of. What a call gives is a part of
    // what its clause names.
    private mtd isPartNamed(region, depth: u32)->bool
    {
        const MaxDepth = 8_u32
        if .isNamedView(region)
        {
            return true
        }

        let item = ref .graph.regions[region]
        if not item.isLoose or item.flags != .Zero or depth == MaxDepth
        {
            return false
        }

        var result: bool
        var link = item.firstLink
        while link != NoValue
        {
            let part = .graph.links[link]
            link = part.next
            if part.kind != .Inside
            {
                continue
            }

            if not .isPartNamed(.graph.find(part.region), depth + 1)
            {
                return false
            }

            result = true
        }

        return result
    }

    // Returns whether the signature names an address that shows a region of numbers, for the result or for a place.
    private mtd isNamedView(region: u32)->bool
    {
        let signature = .signatures!.of(.index)
        for ref clause in signature.clauses where clause.kind == .Result or clause.kind == .Keeps
        {
            for ref written in rangeOf(ref .program!.clausePlaces, clause.firstPlace, clause.placeCount)
            {
                let known = placeOf(.program, unwrap .info, written)
                let place = .resolveKnown(ref known)
                if .isViewOf(ref place, known.count != 0 ? known.type : Native.Invalid, region)
                {
                    return true
                }
            }
        }

        for ref place, i in .paramPlace where not signature.hasResult and i < 63 and signature.result & 1_u64 << i
        {
            if .isViewOf(place, Native.Invalid, region)
            {
                return true
            }
        }

        return false
    }

    // Adds what a function without clause gives or keeps, once for each type that the caller has to look for.
    private mtd addShown(fact: StrictFact)
    {
        if .lost.isEmpty()
        {
            .addFound(fact)
            return
        }

        for type in .lost
        {
            var item = fact
            if fact.kind == .Keeps
            {
                item.source.bytes = type
            }
            else
            {
                item.place.bytes = type
            }

            .addFound(item)
        }
    }

    // Returns whether one that looks for bytes in a value of a type does not find them, though each value has some.
    private mtd hidesBytes(type: TypeId, bytes: TypeId)->bool => type != Native.Invalid and not .types.holds(type, bytes)

    // Returns whether a place is an address that shows a region of numbers, and not an object that leads to it. `type` is that of a
    // field, or `Invalid` for a parameter, whose place is already what it shows.
    private mtd isViewOf(place: *const MemoryPlace, type: TypeId, region: u32)->bool
    {
        if place.region == NoValue
        {
            return false
        }

        let found = .graph.find(place.region)
        if found == region
        {
            return true
        }

        let kind = .program!.types.storageKind(type)
        if type == Native.Invalid or
           place.first == AnyOffset or
           not (TypeTable.isAddress(kind) or TypeTable.isPair(kind))
        {
            return false
        }

        let word = .graph.wordOf(found, place.first)
        return word != NoValue and .graph.find(.graph.words[word].target) == region
    }

    private mtd judgeStore(store: *const MemoryStore)
    {
        .storeGoal.flags = .Local
        .climbGoal       = .Outside
        .climb(store.target.region, store.target.first, store.target.size, [])
        .climbGoal = .All
        var goal: MemoryRoot
        goal.flags = .Local
        for ref root in .climbed where not (root.flags & .Local) and root.flags != .Fixed
        {
            goal = root
            break
        }

        if goal.flags == .Local or goal.flags & .Given and goal.shown == NoValue
        {
            return
        }

        .storeGoal = goal
        if .showsElementBlock(store, ref goal)
        {
            // Its callers cannot tell which element this is: a function whose body they do not read is refused.
            .blockViews |= 1_u64 << Math.min(goal.index, 63)
            let signature = .signatures!.of(.index)
            if not signature.isInferred or signature.isValue
            {
                .report(.StrictErrEscapingView, store.at)
                return
            }
        }

        .judgeStoreIn(store, ref goal)
    }

    // Returns whether a store gives an element of a parameter a view of a block that the object of this parameter owns. One object stands for
    // all the elements, so that no caller can tell from what the parameter shows that one element shows another.
    private mtd showsElementBlock(store: *const MemoryStore, goal: *const MemoryRoot)->bool
    {
        if not (goal.flags & .Param) or goal.index >= .info!.paramCount
        {
            return false
        }

        // A call that has this effect passes it on to the parameter that receives what it writes.
        if store.callee != NoValue and .signatures!.of(store.callee).blockViews != 0
        {
            return true
        }

        let words  = ref .graph.words
        let target = .graph.find(store.target.region)
        let source = .graph.find(store.source)
        let program = unwrap .program
        let types   = ref program.types
        var type    = types.plainOf(program.params[.info!.firstParam + goal.index].type)
        if types.kindOf(type) == .Pointer
        {
            type = types.plainOf(types.get(type).element)
        }

        let kind      = types.kindOf(type)
        var isElement = kind == .Slice or kind == .BlockPointer or kind == .Array
        for ref word in words where word.use == .Owned
        {
            isElement = isElement or .graph.find(word.target) == target
        }

        // The blocks that the elements own: what one of them owns is in the same region as what the others own.
        var isBlock: bool
        var at = .graph.regions[target].firstWord
        while at != NoValue
        {
            if words[at].use == .Owned
            {
                isBlock = isBlock or .graph.find(words[at].target) == source
            }

            at = words[at].next
        }

        if not isBlock or not isElement
        {
            return false
        }

        // A value that moves takes its blocks along: only a view shows one.
        at = .graph.regions[target].firstWord
        while at != NoValue
        {
            if words[at].offset == store.target.first and words[at].use == .Owned
            {
                return false
            }

            at = words[at].next
        }

        return true
    }

    // Judges a store for the other places that it can go to, when a choice, or what a call gave, can be one of several: a clause for the nearest
    // one says nothing of these.
    private mtd judgeOtherGoals(store: *const MemoryStore)
    {
        let goal = .storeGoal
        if goal.flags == .Local or goal.flags == .Result
        {
            return
        }

        if not .hasRoots
        {
            .readRoots()
        }

        let region = .graph.find(store.target.region)
        let plain  = .rootsOf[2 * region] & ~(OwnBit | MadeBit)
        let shown  = .rootsOf[2 * region + 1] & ~(OwnBit | MadeBit)
        let own    = rootBitOf(goal.flags, goal.index) & ~OwnBit
        if (plain | shown) & ~own == 0 and (goal.shown != NoValue or shown == 0)
        {
            return
        }

        let said = .findings!.count
        .climb(store.target.region, store.target.first, store.target.size, [])
        var others: Array!{MemoryRoot}
        for ref root in .climbed where not (root.flags & .Local) and
                                       root.flags != .Fixed and
                                       not (root.flags & .Given and root.shown == NoValue)
        {
            var isKnown = root.flags == goal.flags and
                          root.index == goal.index and
                          (root.shown == NoValue) == (goal.shown == NoValue)
            for ref other in others
            {
                isKnown = isKnown or root.flags == other.flags and root.index == other.index and (root.shown == NoValue) == (other.shown == NoValue)
            }

            if not isKnown
            {
                others.add(root)
            }
        }

        for ref other in others where .findings.count == said and not .graph.isOver()
        {
            .storeGoal = deref other
            .judgeStoreIn(store, other)
            .judgeCarried(store)
        }
    }

    // Judges what a store shows, once the place that it goes to is known to be outside of the function.
    private mtd judgeStoreIn(store: *const MemoryStore, goal: *const MemoryRoot)
    {
        let signature = .signatures!.of(.index)

        .showStored(store, goal)
        if .canBeOwn(store)
        {
            .climbGoal = .Own
            .climb(store.source, store.first, store.size, [], store.base)
            .climbGoal = .All
            if .hasLocal(store, goal)
            {
                .resultShows.add(.graph.find(store.source))
                return
            }
        }

        let numbers = goal.index != 1 and not signature.isInferred ? .lostBytes(store) : Native.Invalid
        if numbers != Native.Invalid
        {
            .reportAt(.StrictErrUntrustedOperation, .placeOfRead(store.at, 0), {"type", String.from(.program!.typeName(numbers))})
            .resultShows.add(.graph.find(store.source))
            return
        }

        if not signature.isInferred and
           (goal.flags != .Result or goal.index == 1) and
           not .canBeWrong(store, goal)
        {
            if goal.flags == .Result
            {
                .resultShows.add(.graph.find(store.source))
            }

            return
        }

        if signature.isInferred
        {
            .readLost(store)
        }

        if goal.flags != .Result or goal.index == 1 or signature.isInferred
        {
            .climb(store.source, store.first, store.size, [], store.base)
        }

        if goal.flags == .Result
        {
            .resultShows.add(.graph.find(store.source))
            if goal.index == 1
            {
                .judgeError(store.at)
            }
            else if signature.isInferred or not signature.needsResult
            {
                .judgeResult(store)
            }

            return
        }

        .judgeKeeps(store, goal)
    }

    // Judges the views of an object that the function made, when a store gives this object to somebody else: they go with it.
    //
    // The clause that names the place says what the object itself has, and the callers know no more: `BehindMade` tells it apart.
    private mtd judgeCarried(store: *const MemoryStore)
    {
        let start = .graph.find(store.source)
        if not .hasMade or .storeGoal.flags == .Local or not .isMade(start)
        {
            return
        }

        if .carriesNothingNew(start, store)
        {
            return
        }

        let types = ref .program!.types
        let maker = .graph.regions[start].type
        let isFar = store.behind != .Nothing or
                    maker == Native.Invalid or
                    types.plainOf(store.type) != types.plainOf(maker)
        let goal  = mixed(cast(u64, .storeGoal.index) << 32 | cast(u8, .storeGoal.flags), .storeGoal.shown == NoValue ? 0_u64 : 1)
        let place = mixed(mixed(mixed(cast(u64, .graph.find(store.target.region)), store.target.first), store.target.size), goal)
        let key   = mixed(place, cast(u64, start) << 1 | (isFar ? 1_u64 : 0))
        if .carriedTo.contains(key)
        {
            return
        }

        .carriedTo.set(key, 1)

        // A view that is judged replaces the source of this store.
        var one = deref store
        one.size   = WholeSize
        one.base   = NoValue
        one.given  = NoValue
        one.callee = NoValue
        one.maker  = maker
        .walkFrom(start, ref one, isFar)
    }

    // Judges a view that goes with an object. Returns whether nothing is wrong yet: one mistake is enough for the store.
    private mtd judgeView(one: *MemoryStore, view: *const CarriedView, isFar: bool, said: u64)->bool
    {
        let goal = .storeGoal
        one.source = view.region
        one.first  = view.first
        one.type   = .graph.regions[view.region].type
        one.behind = isFar ? BehindMade.Several : view.behind
        .judgeStoreIn(one, ref goal)
        return .findings!.count == said and not .graph.isOver()
    }

    // Finds the parameters that each object of the function carries: those that its views, and the ones of the objects that it shows, come from.
    //
    // It reads the objects again as long as one has more than before, in both orders, since an object can show one that is before it or after.
    private mtd readCarried()
    {
        .hasCarried = true
        let count = .graph.regions.count
        reset(ref .carries, 2 * count, 0_u64)
        .madeList.clear()
        for i in count where .graph.ups[i] == i and .rootsOf[2 * i] & MadeBit != 0
        {
            .madeList.add(cast(u32, i))
        }

        var isMore = true
        var isBack: bool
        while isMore and not .graph.isOver()
        {
            isMore = false
            for k in .madeList.count
            {
                let region = .madeList[isBack ? .madeList.count - 1 - k : k]
                isMore = .readCarriedOf(region) or isMore
            }

            isBack = not isBack
        }
    }

    // Adds to what an object carries what its addresses and its places carry now. Returns whether this is more than before.
    private mtd readCarriedOf(region: u32)->bool
    {
        var plain = .carries[2 * region]
        var shown = .carries[2 * region + 1]
        var word  = .graph.regions[region].firstWord
        while word != NoValue
        {
            let item = .graph.words[word]
            let next = .graph.find(item.target)
            word         = item.next
            .graph.steps += 1
            if item.use == .None or item.offset == HeadOffset
            {
                continue
            }

            if item.use != .Owned
            {
                plain |= .rootsOf[2 * next] & ~MadeBit
                shown |= .rootsOf[2 * next + 1] & ~MadeBit
            }

            if .rootsOf[2 * next] & MadeBit != 0
            {
                plain |= .carries[2 * next]
                shown |= .carries[2 * next + 1]
            }
        }

        var link = .graph.regions[region].firstLink
        while link != NoValue
        {
            let part = .graph.links[link]
            let next = .graph.find(part.region)
            link         = part.next
            .graph.steps += 1
            if part.kind == .Inside and .rootsOf[2 * next] & MadeBit != 0
            {
                plain |= .carries[2 * next]
                shown |= .carries[2 * next + 1]
            }
        }

        let isMore = plain != .carries[2 * region] or shown != .carries[2 * region + 1]
        .carries[2 * region]     = plain
        .carries[2 * region + 1] = shown
        return isMore
    }

    // Returns whether what an object carries can go in the place of a store, or was already refused for this instruction.
    private mtd carriesNothingNew(region: u32, store: *const MemoryStore)->bool
    {
        if not .hasCarried
        {
            .readCarried()
        }

        let plain = .carries[2 * region]
        let shown = .carries[2 * region + 1]
        let goal  = .storeGoal
        if plain == 0 and shown & ~OwnBit == 0
        {
            return true
        }

        if goal.flags == .Result or
           plain & OwnBit != 0 or
           .signatures!.of(.index).isInferred or
           (plain | shown) & 1_u64 << LastParam != 0
        {
            return false
        }

        var one = deref store
        one.behind = .Several
        for index in LastParam where (plain | shown) & 1_u64 << index != 0
        {
            if not .toldStores.contains(keyOfAnswer(ref one, ref goal, index, .answerOf(ref one, ref goal, index, plain & 1_u64 << index == 0)))
            {
                return false
            }
        }

        return true
    }

    // Lets a walk go through a region, when the function made it. It goes again through one that is now further than it was.
    private mtd goThrough(region: u32, level: u8, seen: *Array!{u32})
    {
        if .isMade(region) and .levelOf[region] < level
        {
            .levelOf[region] = level
            seen.add(region)
        }
    }

    // Judges the views that go with an object that the function made: its own ones, and those of the other such objects that it shows.
    private mtd walkFrom(start: u32, one: *MemoryStore, isFar: bool)
    {
        const NearLevel = 1_u8     // In the object, or in what it owns
        const FarLevel  = 2_u8
        let said = .findings!.count
        for ref walk in .walks where walk.start == start
        {
            for i in walk.first until walk.first + walk.count
            {
                let view = .carried[i]
                if not .judgeView(one, ref view, isFar, said)
                {
                    return
                }
            }

            return
        }

        if .levelOf.count != .graph.regions.count
        {
            reset(ref .levelOf, .graph.regions.count, 0_u8)
        }

        let first   = .carried.count
        var isRight = true
        var seen: Array!{u32}
        seen.add(start)
        .levelOf[start] = NearLevel
        while isRight and not seen.isEmpty()
        {
            let region = seen.popBack()
            let level  = .levelOf[region]
            var word   = .graph.regions[region].firstWord
            while isRight and word != NoValue
            {
                let item = .graph.words[word]
                let next = .graph.find(item.target)
                word         = item.next
                .graph.steps += 1
                if item.use == .None or item.offset == HeadOffset
                {
                    continue
                }

                let other = (.rootsOf[2 * next] | .rootsOf[2 * next + 1]) & ~MadeBit
                if item.use != .Owned and other != 0
                {
                    let view = CarriedView{next, item.shift, level == NearLevel ? BehindMade.One : BehindMade.Several}
                    let key  = mixed(mixed(mixed(cast(u64, start) << 32 | next, item.shift), cast(u8, view.behind)), said << 32 | one.at)
                    if not .carriedTo.contains(key)
                    {
                        .carriedTo.set(key, 1)
                        .carried.add(view)
                        isRight = .judgeView(one, ref view, isFar, said)
                    }
                }

                .goThrough(next, item.use == .Owned ? level : FarLevel, ref seen)
            }

            // What a call found is a part of these places, which have the addresses.
            var link = .graph.regions[region].firstLink
            while link != NoValue
            {
                let part = .graph.links[link]
                let next = .graph.find(part.region)
                link         = part.next
                .graph.steps += 1
                if part.kind == .Inside
                {
                    .goThrough(next, level, ref seen)
                }
            }
        }

        reset(ref .levelOf, .graph.regions.count, 0_u8)
        if isRight
        {
            .walks.add({start, first, .carried.count - first})
        }
        else
        {
            .carried.resize(first)
        }
    }

    // Judges the views of what the result owns, as an object of an `Own`: the result takes them all at once, and no store has them one by one.
    private mtd judgeOwnedResult()
    {
        if .result == NoValue or .graph.isOver()
        {
            return
        }

        let start = .graph.find(.result)
        var seen: Array!{u32}
        seen.add(start)
        var k = 0_u64
        while k < seen.count and not .graph.isOver()
        {
            var word = .graph.regions[seen[k]].firstWord
            while word != NoValue
            {
                let item = .graph.words[word]
                let next = .graph.find(item.target)
                word         = item.next
                .graph.steps += 1
                if item.use == .Owned
                {
                    if not seen.contains(next)
                    {
                        seen.add(next)
                    }
                }
                else if k != 0 and item.use == .View and not .resultShows.contains(next)
                {
                    let at = .resultWrite(start)
                    if at != NoValue
                    {
                        let store = MemoryStore{at: at, target: {region: start}, source: next, first: 0, size: WholeSize, callee: NoValue}
                        .judgeStore(ref store)
                    }
                }
            }

            k += 1
        }
    }

    // Returns the last instruction that writes the whole result, or `NoValue`.
    private mtd const resultWrite(region: u32)->u32
    {
        var at = .code!.code.count
        while at != 0
        {
            at -= 1
            let inst    = ref .code.code[at]
            let address = inst.op == .MemCopy ? inst.a : inst.op == .Call and inst.imm != 0 ? .code.arguments[inst.b] : NoValue
            if address != NoValue and
               .regionOf[address] != NoValue and
               .graph.find(.regionOf[address]) == region and
               not .isEnd[at]
            {
                return cast(u32, at)
            }
        }

        return NoValue
    }

    // Returns whether another store of the same instruction puts the same view at the same place, and remembers this one.
    private mtd isJudged(index: u32)->bool
    {
        let store = ref .stores[index]
        store.source        = .graph.find(store.source)
        store.target.region = .graph.find(store.target.region)
        var key = cast(u64, store.source) << 32 | store.target.region
        for part in [store.first, store.size, store.target.first, store.target.size, cast(u64, store.at), cast(u64, store.base)]
        {
            key = mixed(key, part)
        }

        let known = .judged.find(key)
        if known != Swag.U64.Max
        {
            let other = ref .stores[known]
            if other.at == store.at and
               other.source == store.source and
               other.first == store.first and
               other.size == store.size and
               other.base == store.base and
               other.callee == store.callee and
               other.target.region == store.target.region and
               other.target.first == store.target.first and
               other.target.size == store.target.size
            {
                return true
            }
        }

        .judged.set(key, index)
        return false
    }

    // Reports an error that shows what a parameter leads to: a call does not say what its errors show.
    private mtd judgeError(at: u32)
    {
        let info = unwrap .info
        for ref root in .climbed where root.flags & .Param
        {
            if root.index < info.paramCount
            {
                let param = ref .program!.params[info.firstParam + root.index]
                if param.isMove or param.isForward
                {
                    continue
                }
            }

            .report(.StrictErrEscapingView, at)
            return
        }
    }

    // Reports a view of a variable of the function that leaves it.
    private mtd hasLocal(store: *const MemoryStore, goal: *const MemoryRoot)->bool
    {
        let at = store.at
        for ref root in .climbed where root.shown == NoValue and (root.flags & .Local or root.flags & .Given)
        {
            let isResult = goal.flags == .Result and goal.index == 0
            if isResult and not store.isCallResult
            {
                for ref escape in .resultEscapes where escape.at == at and escape.word == store.wordFirst and
                                                     escape.flags == root.flags and escape.index == root.index and
                                                     escape.first == root.first and escape.size == root.size
                {
                    return true
                }
            }

            let firstFinding = .findings!.count
            let name = root.flags & .Local ? .slotName[root.index] : .program!.params[.info!.firstParam + root.index].name
            if root.flags & .Local and root.index == .code!.slots.count
            {
                .reportContext(at)
            }
            else if name != 0
            {
                .report(.StrictErrEscapingView, at, {"sym", String.from(.program!.names.get(name))})
            }
            else
            {
                .report(.StrictErrEscapingView, at)
            }

            if isResult and store.isCallResult and .findings.count != firstFinding
            {
                let copy = .returnedCopy(at)
                if copy != NoValue
                {
                    .resultEscapes.add({copy, root.flags, root.index, root.first, root.size, store.wordFirst})
                }
            }

            return true
        }

        return false
    }

    // Returns a copy that gives the result the same bytes after a choice saved an in-place call's result in a temporary.
    private mtd const returnedCopy(at: u32)->u32
    {
        let code = unwrap .code
        if at + 1 >= code.code.count or code.code[at + 1].op != .Jump
        {
            return NoValue
        }

        let block = ref code.blocks[code.code[at + 1].a]
        if block.count != 3
        {
            return NoValue
        }

        let slot = ref code.code[block.first]
        let save = ref code.code[block.first + 1]
        let jump = ref code.code[block.first + 2]
        let into = code.arguments[code.code[at].b]
        if slot.op != .SlotAddress or save.op != .MemCopy or save.a != slot.dst or save.b != into or jump.op != .Jump
        {
            return NoValue
        }

        let next = ref code.blocks[jump.a]
        if next.count != 2
        {
            return NoValue
        }

        let give = ref code.code[next.first]
        if give.op != .MemCopy or give.a != into or give.b != slot.dst or give.imm != save.imm or code.code[next.first + 1].op != .Return
        {
            return NoValue
        }

        return next.first
    }

    private mtd judgeResult(store: *const MemoryStore)
    {
        if .givesElement(.index)
        {
            // Its callers know that the element shows what the list had.
            return
        }

        let signature = .signatures!.of(.index)
        let info      = unwrap .info
        if signature.isInferred
        {
            if signature.makesResult and .program!.checksClauses and .isMadeAsSaid(store)
            {
                return
            }

            let isMade = store.behind != .Nothing
            let isNew  = not isMade and store.callee == NoValue and .isNewObject(store.base)
            for ref root in .climbed where root.flags & .Param or root.flags == .Global and root.index != 0
            {
                .addShown(StrictFact{kind: .Result, place: .givenBy(root), isView: root.shown != NoValue, isMade: isMade, isNew: isNew})
            }

            return
        }

        if signature.makesResult and not .followsResult(store)
        {
            return
        }

        var places: Array!{MemoryPlace}
        var said:   Array!{StrictPlace}
        if signature.hasResult
        {
            for ref clause in signature.clauses where clause.kind == .Result and not clause.isNew
            {
                for ref written in rangeOf(ref .program!.clausePlaces, clause.firstPlace, clause.placeCount)
                {
                    let known = placeOf(.program, info, written)
                    let place = .typedPlace(ref known)
                    if place.region != NoValue
                    {
                        places.add(place)
                        said.add(known)
                    }
                }
            }
        }
        else
        {
            for i in Math.min(.paramPlace.count, 63) where signature.result & 1_u64 << i
            {
                places.add(.paramPlace[i])
            }
        }

        if store.behind != .Nothing and not .isTiedByResult(store, places.toSlice())
        {
            places.clear()
        }

        .climbResult(store.source, store.first, store.size, places.toSlice(), #move said, store.base)
        for ref root in .climbed where root.flags & .Param or root.flags == .Global and root.index != 0
        {
            .reportShownResult(store.at, .shownText(root), store.behind != .Nothing)
            return
        }
    }

    // Finds a place of the signature once the first walk is done: it makes no region, since nothing else shows a new one.
    private mtd resolveKnown(place: *const StrictPlace)->MemoryPlace
    {
        if place.root == .Param and place.index >= .paramPlace.count or place.root != .Param and place.root != .Global
        {
            return {}
        }

        var result = place.root == .Param ? .paramPlace[place.index] : MemoryPlace{}
        if place.root == .Global
        {
            let known = .globals.find(place.index)
            if known == Swag.U64.Max
            {
                return {}
            }

            result.region = cast(u32, known)
            result.flags  = .Global
            result.root   = place.index
        }

        for k in place.count
        {
            if k != 0
            {
                let word = .graph.wordOf(.graph.find(result.region), result.first)
                if word == NoValue
                {
                    return {}
                }

                .goBehind(ref result, word)
            }

            result.first = shifted(result.first, place.steps[k].first)
            result.size  = place.steps[k].size
        }

        return result
    }

    // Returns the name of a parameter.
    private mtd const argumentText(index: u32)->String
    {
        let program = unwrap .program
        let param   = ref program.params[.info!.firstParam + index]
        return String.from(param.isMe ? "me" : program.names.get(param.name))
    }

    private mtd judgeKeeps(store: *const MemoryStore, goal: *const MemoryRoot)
    {
        let signature = .signatures!.of(.index)
        let info      = unwrap .info
        for ref root in .climbed where root.flags & .Param
        {
            if signature.isInferred and
               info.isClosure and
               (goal.flags & .Param and goal.index == info.paramCount or root.index == info.paramCount)
            {
                let isSame = goal.flags & .Param and goal.index == root.index
                if not isSame or goal.first != root.first or goal.first == AnyOffset
                {
                    .addShown(StrictFact{kind: .Keeps, place: .behindOf(goal), source: .behindOf(root)})
                }

                continue
            }

            if goal.flags & .Param and goal.index == root.index and root.shown != NoValue and not .bringsView(store, root.index)
            {
                continue
            }

            // An object behind a sealed interface keeps nothing of a caller: the one that holds the interface takes it to show nothing of
            // its own. What a whole object shows of itself stays its own.
            // What `showsElementBlock` found is told by the signature.
            if goal.index == root.index and .showsElementBlock(store, goal)
            {
                continue
            }

            let sealed = .breaksSeal(store, goal) ? .sealedBy(store, goal) : Native.Invalid
            if sealed != Native.Invalid and (goal.index != root.index or not .isSealedParam(goal.index))
            {
                .report(.StrictErrSealedView, store.at, {"sym", .placeText(goal)}, {"type", String.from(.program!.typeName(sealed))})
                return
            }

            let answer = .answerOf(store, goal, root.index, root.shown != NoValue)
            let key    = keyOfAnswer(store, goal, root.index, answer)
            if answer == .Right or not signature.isInferred and .toldStores.contains(key)
            {
                continue
            }

            .toldStores.set(key, 1)
            if answer == .Escapes
            {
                .report(.StrictErrEscapingView, store.at)
                return
            }

            if signature.isInferred
            {
                let source = .givenBy(root)
                let place  = .factOf(goal, false)
                if goal.shown != NoValue and not .isKnownAt(store, goal, ref place, [.typedPlace(ref source)])
                {
                    // No fact says that it goes so far.
                    .report(.StrictErrEscapingView, store.at)
                    return
                }

                let far      = .stepsOf(goal, ref place)
                let isNamed  = far.count > place.count
                let isMade   = store.behind != .Nothing
                let isBehind = goal.shown != NoValue and not isNamed
                var fact     = StrictFact{kind: .Keeps, place: far, source: .stepsOf(root, ref source), isMade: isMade, isBehind: isBehind}
                if .program!.checksClauses and not .isFound(ref fact)
                {
                    fact.isFar = .isTooFar(store, root)
                }

                .addShown(fact)
                continue
            }

            if goal.flags & .Param and goal.index == root.index
            {
                let place  = .factOf(goal, false)
                let source = .givenBy(root)
                if isMoveKnown(unwrap .program, ref .types, info, signature, ref place, ref source)
                {
                    continue
                }
            }

            let text = .keptText(store, root)
            let isSelf = goal.flags & .Param and goal.index == root.index and goal.shown == NoValue
            if text.isEmpty() and not isSelf
            {
                let name = .program!.names.get(.program.params[info.firstParam + root.index].name)
                .report(.StrictErrMissingClause, store.at, {"value", .placeText(goal)}, {"param", String.from(name)})
                return
            }

            let kept = text.isEmpty() ? .argumentText(root.index) : text
            .reportKept(store.at, goal, kept)
            return
        }

        if goal.flags & .Param and goal.index < info.paramCount
        {
            .judgeKeptGlobals(store, goal)
        }
    }

    // Returns the sealed interface that an object on the way to a place implements, or `Invalid`.
    private mtd sealedBy(store: *const MemoryStore, goal: *const MemoryRoot)->TypeId
    {
        let program = unwrap .program
        let region  = .graph.find(store.target.region)
        var found   = .sealedInterface(.graph.regions[region].type)
        if found == Native.Invalid
        {
            found = .sealedInterface(.paramObject(goal.index))
        }

        if found != Native.Invalid or goal.shown != NoValue or goal.first == AnyOffset
        {
            return found
        }

        // The fields that lead to the place, one inside the other.
        let types = ref program.types
        var type  = .paramObject(goal.index)
        var first = goal.first
        for
        {
            let here = .sealedInterface(type)
            if here != Native.Invalid
            {
                return here
            }

            let kind = types.kindOf(type)
            if kind == .Array
            {
                type = types.plainOf(types.get(type).element)
                let size = types.sizeOf(type)
                if size == 0
                {
                    return Native.Invalid
                }

                first %= size
                continue
            }

            if kind != .Struct
            {
                return Native.Invalid
            }

            let shape = types.structOf(type)
            var next  = Native.Invalid
            for i in shape.firstField until shape.firstField + shape.fieldCount
            {
                let field = types.fields.opIndexPtr(i)
                let size  = types.sizeOf(field.type)
                if first >= field.offset and first - field.offset < size
                {
                    next   = types.plainOf(field.type)
                    first -= field.offset
                    break
                }
            }

            if next == Native.Invalid
            {
                return Native.Invalid
            }

            type = next
        }
    }

    // Returns the type of the object that a parameter is, or that it shows.
    private mtd paramObject(index: u32)->TypeId
    {
        let program = unwrap .program
        let types   = ref program.types
        let type    = types.plainOf(program.params[.info!.firstParam + index].type)
        return types.kindOf(type) == .Pointer ? types.plainOf(types.get(type).element) : type
    }

    private mtd isSealedParam(index: u32)->bool => .sealedInterface(.paramObject(index)) != Native.Invalid

    // Returns an interface marked `Swag.SelfContained` that a type implements, or `Invalid`.
    private mtd sealedInterface(type: TypeId)->TypeId
    {
        if type == Native.Invalid
        {
            return Native.Invalid
        }

        return .types.sealedInterfaceOf(.program!.types.plainOf(type))
    }

    // Returns whether a store gives an object behind a sealed interface something of another parameter.
    private mtd breaksSeal(store: *const MemoryStore, goal: *const MemoryRoot)->bool
    {
        if not .types.hasSealedTypes() or not (goal.flags & .Param) or .signatures!.of(.index).isInferred or
           goal.index >= .info!.paramCount
        {
            return false
        }

        return .sealedBy(store, goal) != Native.Invalid
    }

    // Refuses a place that keeps something without a clause. A clause names an object behind an address by the fields that lead to it.
    private mtd reportKept(at: u32, goal: *const MemoryRoot, kept: string)
    {
        let info = unwrap .info
        if goal.shown != NoValue and goal.flags & .Param and goal.index < info.paramCount
        {
            let param = .program!.names.get(.program.params[info.firstParam + goal.index].name)
            .report(.StrictErrMissingClause, at, {"value", .placeText(goal)}, {"name", String.from(kept)}, {"param", String.from(param)})
            return
        }

        .report(.StrictErrMissingClause, at, {"value", .placeText(goal)}, {"what", Format.toString("% keeps %", .placeText(goal), kept)})
    }

    // Judges what a parameter keeps of the variables of the program: a caller has to know that a later call can end it.
    private mtd judgeKeptGlobals(store: *const MemoryStore, goal: *const MemoryRoot)
    {
        let signature = .signatures!.of(.index)
        for ref root in .climbed where root.flags == .Global and root.index != 0
        {
            let place = .factOf(goal, false)
            if signature.isInferred
            {
                .addShown(StrictFact{kind: .Keeps, place: place, source: .givenBy(root), isView: root.shown != NoValue, isBehind: goal.shown != NoValue})
                continue
            }

            if not .saysGlobal(goal, ref place, root.index)
            {
                let kept = String.from(.program!.simpleName(root.index))
                .reportKept(store.at, goal, kept)
                return
            }
        }
    }

    // Returns whether the signature says that a place keeps what a variable of the program shows.
    private mtd const saysGlobal(goal: *const MemoryRoot, place: *const StrictPlace, index: u32)->bool
    {
        let program = unwrap .program
        let info    = unwrap .info
        for ref clause in .signatures!.of(.index).clauses where clause.kind == .Keeps
        {
            let subject = placeOf(program, info, ref clause.subject)
            if subject.root != .Param or
               subject.index != goal.index or
               subject.count > place.count or
               not startsPlace(ref subject, place) or
               goal.shown != NoValue and
               subject.count == 0
            {
                continue
            }

            for ref written in rangeOf(ref program.clausePlaces, clause.firstPlace, clause.placeCount)
            {
                let known = placeOf(program, info, written)
                if known.root == .Global and known.index == index
                {
                    return true
                }
            }
        }

        return false
    }

    // Returns the place of something that the function keeps or gives.
    private mtd givenBy(root: *const MemoryRoot)->StrictPlace
    {
        var result: #returntype = .factOf(root, false)
        if root.flags & .Param and .isClosureParam(root.index)
        {
            // A closure goes with its code and all that it captured.
            result.count = 0
            result.type  = .paramPlace[root.index].type
        }

        return result
    }

    // Returns a place of a private function with its second step, when one view of the parameter shows it. Without it, the callers read all that the
    // parameter leads to by this view.
    private mtd stepsOf(root: *const MemoryRoot, near: *const StrictPlace)->StrictPlace
    {
        var result = deref near
        if root.shown == NoValue or
           root.hops != 0 or
           root.from == AnyOffset or
           root.length == WholeSize or
           result.root != .Param or
           result.count != 1 or
           .program!.checksClauses
        {
            return result
        }

        let shown = .graph.regions[root.shown].type
        if shown == Native.Invalid
        {
            return result
        }

        result.count    = 2
        result.steps[1] = {root.from, root.length}
        result.type     = .typeAt(shown, root.from, root.length)
        return result
    }

    // Returns a place as the callers of a closure see it: what a capture shows, and not where the closure has it.
    private mtd behindOf(root: *const MemoryRoot)->StrictPlace
    {
        let info   = unwrap .info
        var result = .factOf(root, false)
        if not info.isClosure or
           not (root.flags & .Param) or
           root.index != info.paramCount or
           root.shown == NoValue or
           result.count == 0
        {
            return result
        }

        let isKnown = root.hops == 0 and root.from != AnyOffset and root.length != WholeSize
        result.count    = 2
        result.steps[1] = {isKnown ? root.from : 0_u64, isKnown ? root.length : WholeSize}
        result.type     = isKnown ? .typeAt(.graph.regions[root.shown].type, root.from, root.length) : .graph.regions[root.shown].type
        return result
    }

    // Refuses the address of a function whose clauses a call through this address would not follow.
    mtd judgeGiven(at, function: u32)
    {
        if function == NoValue
        {
            return
        }

        let info      = ref .program!.functions[function]
        let signature = .signatures!.of(function)
        var text: String
        for ref clause in signature.clauses where clause.kind == .Keeps or clause.kind == .Apart or clause.kind == .Ends and not .isOnlyShared(at, clause)
        {
            text = String.from(clause.kind == .Ends ? "ends" : clause.kind == .Apart ? "apart from" : "keeps")
        }

        // What a closure ends of what it captured says which objects end with it: `drops` alone is no other end.
        for ref fact in signature.found where fact.kind != .Result and
                                              (fact.kind != .Drops or not info.isClosure) and
                                              (fact.kind != .Ends or fact.place.root != .Global or not .isShared(at, fact.place.index)) and
                                              (fact.place.root != .Param or fact.place.index < info.paramCount)
        {
            text = String.from(fact.kind == .Ends ? "ends" : fact.kind == .Drops ? "drops" : fact.kind == .Apart ? "apart from" : "keeps")
        }

        if not text.isEmpty()
        {
            let name = info.symbol != 0 ? .program.simpleName(info.symbol) : "function"
            .report(.StrictErrMissingClause, at, {"sym", String.from(name)}, {"tok", text})
        }
    }

    // Refuses the arguments of a call that lead to what another one of them loses.
    private mtd judgeArguments()
    {
        let code = unwrap .code
        for e in .events.count
        {
            let event = .events[e]
            if event.callee != NoValue and
               event.given == NoValue and
               not .isTrusted[event.at] and
               not .isEnd[event.at] and
               (.judgeHidden(ref event) or event.kind == .Class)
            {
                continue
            }

            if event.callee == NoValue or
               event.param == NoValue and
               event.given == NoValue and
               not event.isGlobal or
               .isTrusted[event.at] or
               .isEnd[event.at]
            {
                continue
            }

            let info  = ref .program!.functions[event.given != NoValue ? .calledAt(event.at) : event.callee]
            let param = event.given != NoValue ? event.given : event.param
            let inst  = ref code.code[event.at]
            let args  = rangeOf(ref code.arguments, inst.b, inst.imm)
            .startEnded(ref event)

            if event.closure != NoValue and
               event.kind != .Class and
               .leadsToEnded(ref event, .graph.find(event.closure), event.closureAt, ClosureCaptureSize + 8)
            {
                .canAssume = .canAssume or .hasLost
                .report(.StrictErrSharedArgument, event.at, {"value", String.from(.eventName(ref event))})
                continue
            }

            var at = returnsInMemory(.program, info.returnType) ? 1_u64 : 0
            for i in info.paramCount
            {
                if i == param and
                   event.wayFirst != AnyOffset and
                   at < args.count and
                   .isAddress(args[at]) and
                   .sharesWay(ref event, args[at], .program.params[info.firstParam + i].type)
                {
                    .canAssume = .canAssume or .hasLost
                    .report(.StrictErrSharedArgument, event.at, {"value", String.from(.eventName(ref event))})
                    break
                }

                let type   = .program.types.plainOf(.program.params[info.firstParam + i].type)
                let kind   = .program.types.storageKind(type)
                let target = TypeTable.isAggregate(kind) ? type : .types.targetOf(type)
                let isOne  = TypeTable.isAggregate(kind) or kind == .Pointer
                if (i != param or event.given != NoValue) and
                   at < args.count and
                   .isAddress(args[at]) and
                   not .isTreeOwner(info, i)
                {
                    let size = isOne and .types.sizeOf(target) != 0 ? .types.sizeOf(target) : WholeSize
                    let need = .needsApart(ref event, i)
                    if .leadsToEnded(ref event, .graph.find(.regionOf[args[at]]), .shiftOf[args[at]], size, need == .Views or need == .Address)
                    {
                        .canAssume = .canAssume or event.hasLost
                        let clause = .apartText(.graph.find(.regionOf[args[at]]), ref event)
                        if clause.isEmpty()
                        {
                            .report(.StrictErrSharedArgument, event.at, {"value", String.from(.eventName(ref event))})
                        }
                        else
                        {
                            .report(.StrictErrSharedArgument, event.at, {"value", String.from(.eventName(ref event))}, {"tok", clause})
                        }

                        break
                    }

                    if need != .None and .canLeadToEnded(ref event, .shiftOf[args[at]], size, need, i) and not .leaveToCreator(ref event, args, args[at])
                    {
                        .canAssume = true
                        let name = .program.names.get(.program.params[info.firstParam + i].name)
                        .report(.StrictErrSharedArgument, event.at, {"value", String.from(.eventName(ref event))}, {"sym", String.from(name)})
                        break
                    }
                }

                at += TypeTable.isPair(kind) ? 2_u64 : 1
            }
        }
    }

    // Refuses the arguments of a call that show what it ends where the callee cannot know it: a part of a struct that its module cannot name, and
    // the texts and the slices, which it takes as apart from what a clause `ends any` names. Returns whether there is one.
    private mtd judgeHidden(event: *const MemoryEvent)->bool
    {
        let program = unwrap .program
        let info    = ref program.functions[event.callee]
        let owner   = moduleOf(program, info.unit)
        let module  = info.slot != 0 and owner < program.modules.count ? owner | OpenModule : owner
        let args    = rangeOf(ref .code!.arguments, .code.code[event.at].b, .code.code[event.at].imm)
        let held    = event.isStorage ? event.place.type : .typeAt(event.place.type, event.place.first, event.place.size)
        let isFar   = module != moduleOf(program, .info!.unit) and held != Native.Invalid and .types.hasUnseenPart(module, held, event.isStorage)
        let isAny   = event.kind == .Class
        if not isFar and not isAny
        {
            return false
        }

        .startEnded(event)
        let isSaid = isAny and (.isInferred() and not .isHiddenAny(event) or .isSaidAny(event))

        // Without a clause, the function has another error, unless its callers have nothing to know. They have no view of hidden storage.
        let isTold = isSaid or isAny and not .isHandedOver(event.effect) and not .isOwn(event) and not .isToldByOwner()
        var at     = returnsInMemory(program, info.returnType) ? 1_u64 : 0
        for i in info.paramCount
        {
            let type   = program.types.plainOf(program.params[info.firstParam + i].type)
            let kind   = program.types.storageKind(type)
            let isPair = TypeTable.isPair(kind)
            if at < args.count and .isAddress(args[at])
            {
                let shown = .graph.find(.regionOf[args[at]])
                if isAny and isPair and .endedSeen.contains(shown) and .canBeIn(shown, held, 0) and not (isSaid and .isCallerView(shown)) or
                   isAny and .showsEndedAny(shown, .shiftOf[args[at]], .sizeShown(type), isTold) or
                   isFar and .showsHidden(event, held, module, shown, TypeTable.isAggregate(kind) ? type : .types.goalOf(type, .types.targetOf(type)))
                {
                    .canAssume = .canAssume or .hasLost
                    .report(.StrictErrSharedArgument, event.at, {"value", String.from(.eventName(event))})
                    return true
                }
            }

            at += isPair ? 2_u64 : 1
        }

        return false
    }

    // Returns whether an object that a call receives has a view of what the call ends in every object of a type. The callee answers for the object
    // itself with all that it owns, and not for what only its caller put there. The callers of the function answer for the views that came with its
    // parameters.
    private mtd showsEndedAny(start: u32, first, size: u64, isSaid: bool)->bool
    {
        // The regions that the object owns come first.
        let seen  = ref .reached
        let count = .graph.regions.count
        seen.clear()
        .shownEnded.clear()
        .reachedSeen.start(2 * count)
        discard .reachedSeen.add(start)
        discard .reachedSeen.add(cast(u32, count) + start)
        seen.add(start)
        for isOwned in [true, false]
        {
            var at = 0_u64
            while at < seen.count
            {
                let type = .graph.regions[seen[at]].type
                var word = .graph.regions[seen[at]].firstWord
                at += 1
                while word != NoValue
                {
                    let way  = .graph.words[word]
                    let next = .graph.find(way.target)
                    word          = way.next
                    .graph.steps += 1
                    if way.use == .None or
                       way.use == .Up or
                       isOwned and way.use != .Owned or
                       at == 1 and not meets(way.offset, way.size, first, size)
                    {
                        continue
                    }

                    if isOwned
                    {
                        discard .reachedSeen.add(cast(u32, count) + next)
                    }
                    else if way.use != .Owned and
                            .endedSeen.contains(next) and
                            not .reachedSeen.contains(cast(u32, count) + next) and
                            not .isTypeWord(type, way.offset)
                    {
                        .shownEnded.add(next)
                    }

                    if .reachedSeen.add(next)
                    {
                        seen.add(next)
                    }
                }
            }
        }

        for region in .shownEnded where not .cameFromCaller(region, isSaid, 0)
        {
            return true
        }

        return false
    }

    // Returns whether a region is only what the parameters show, when the callers answer for it: the function put none of its own objects, nor a part
    // of a parameter, where the call finds it. What only a variable of the function leads to is nothing that the function put there.
    private mtd cameFromCaller(region: u32, isTold: bool, depth: u32)->bool
    {
        const MaxDepth = 8_u32
        let item = ref .graph.regions[region]
        if item.firstAlias != NoValue or item.isMade or depth == MaxDepth
        {
            return false
        }

        if item.flags != .Zero and item.flags != .Param
        {
            return item.flags == .Local and (depth != 0 or not item.isMixed)
        }

        var parts, views: u32
        var at = item.firstLink
        while at != NoValue
        {
            let link   = .graph.links[at]
            let holder = .graph.find(link.region)
            at            = link.next
            .graph.steps += 1

            // A variable that the call does not reach can show it too.
            if link.kind == .Shown and .graph.regions[holder].flags == .Local and not .reachedSeen.contains(holder)
            {
                continue
            }

            if link.kind == .Inside
            {
                parts += 1
            }
            else if link.kind == .Shown
            {
                views += 1
            }
            else
            {
                return false
            }

            if item.flags == .Zero and not .cameFromCaller(holder, isTold, depth + 1)
            {
                return false
            }
        }

        return item.flags == .Param ? isTold and (parts + views == 0 or .isCallerView(region)) : parts == 0 and views != 0 or parts == 1 and views == 0
    }

    // Returns how much of an object an argument of a type leads to.
    private mtd const sizeShown(type: TypeId)->u64
    {
        let types  = ref .program!.types
        let kind   = types.storageKind(type)
        let target = TypeTable.isAggregate(kind) ? type : .types.targetOf(type)
        let isOne  = TypeTable.isAggregate(kind) or kind == .Pointer
        return isOne and target != Native.Invalid and target != Native.Void ? types.sizeOf(target) : WholeSize
    }

    // An offset can be before the value, and wraps: the comparison does not add to it.
    private mtd const isInside(type: TypeId, offset: u64)->bool
    {
        if type == Native.Invalid or offset == AnyOffset
        {
            return false
        }

        let size = .types.sizeOf(type)
        return size >= 8 and offset <= size - 8
    }

    // Returns whether a place of a type has no address. The one that has a way tells the type of the object: a cast reads it.
    private mtd isTypeWord(type: TypeId, offset: u64)->bool => .isInside(type, offset) and .types.wordAt(type, offset).use == .None

    // Returns whether a view that a call receives leads to such a part. What the function does not know of it is asked to its type.
    private mtd showsHidden(event: *const MemoryEvent, held: TypeId, module, start: u32, type: TypeId)->bool
    {
        if .endedSeen.contains(start) and .types.hidesFrom(module, held, type, event.isStorage) and .canBeIn(start, held, 0)
        {
            return true
        }

        let seen = ref .reached
        seen.clear()
        .reachedSeen.start(.graph.regions.count)
        discard .reachedSeen.add(start)
        seen.add(start)
        var types: Array!{TypeStep}
        var at = 0_u64
        while at < seen.count
        {
            let region = seen[at]
            let item   = .graph.regions[region]
            at += 1
            var word = item.firstWord
            while word != NoValue
            {
                let way  = .graph.words[word]
                let next = .graph.find(way.target)
                word          = way.next
                .graph.steps += 1
                let isIn = .isInside(item.type, way.offset)
                let fact = isIn ? .types.wordAt(item.type, way.offset) : AddressWord{}
                let goal = fact.target != Native.Invalid ? .types.goalOf(fact.type, fact.target) : .graph.regions[next].type

                // A place of the type without an address is the one that tells the type of the object: a cast reads it.
                if way.use != .Owned and
                   way.use != .None and
                   not (isIn and fact.use == .None) and
                   goal != Native.Invalid and
                   not .graph.regions[next].isEmpty and
                   .endedSeen.contains(next) and
                   .types.hidesFrom(module, held, goal, event.isStorage) and
                   .canBeIn(next, held, 0)
                {
                    return true
                }

                if .reachedSeen.add(next)
                {
                    seen.add(next)
                }
            }

            // A variable of the function has nothing in the fields that no code writes.
            if item.type != Native.Invalid and not (.graph.isOne(region) and item.flags == .Local)
            {
                .addUnread(region, {item.type, false, false}, ref types)
            }
        }

        var k = 0_u64
        while k < types.count
        {
            let known = types[k]
            k += 1
            if known.isContent and .types.hidesFrom(module, held, known.type, event.isStorage)
            {
                return true
            }

            .addUnread(NoValue, known, ref types)
        }

        return false
    }

    // Adds the types of what the addresses of an object show, except for those that the function knows, with whether they are views.
    private mtd addUnread(region: u32, from: TypeStep, types: *Array!{TypeStep})
    {
        if from.type == TextBytes
        {
            return
        }

        var words: Array!{AddressWord}
        .listWords(from.type, 0, ref words)
        for ref word in words where word.target != Native.Invalid and
                                    word.use != .None and
                                    (region == NoValue or word.offset == AnyOffset or .graph.wordOf(region, word.offset) == NoValue)
        {
            let step = TypeStep{.types.goalOf(word.type, word.target), word.use != .Owned and not from.isOwner, word.isList}
            .graph.steps += 1
            var isKnown: bool
            for ref other in types
            {
                isKnown = isKnown or other.type == step.type and other.isOwner == step.isOwner and (other.isContent or not step.isContent)
            }

            if not isKnown
            {
                types.add(step)
            }
        }
    }

    // Returns whether another field of an object than the one that shows what a call ends leads there too.
    private mtd sharesWay(event: *const MemoryEvent, object: IrValue, type: TypeId)->bool
    {
        let item  = .program!.types.plainOf(type)
        let held  = TypeTable.isAddress(.program.types.kindOf(item)) ? .types.targetOf(item) : item
        let place = .placeAt(object, 0, .types.sizeOf(held))
        return .sharedField(event, place.region, place.first == AnyOffset ? 0_u64 : place.first, place.size, 0) != NoValue
    }

    // Returns the function that an instruction calls, by its name or in a closure.
    private mtd const calledAt(at: u32)->u32
    {
        let closure = .called.tryFind(at)
        return closure != null ? closure.value : .callees[at]
    }

    // Returns whether a parameter is the object whose `Children` a call changes: its fields `Up` need it.
    private mtd const isTreeOwner(info: *const FunctionInfo, param: u32)->bool
    {
        if param != 1 or .program!.types.kindOf(info.receiver) != .Struct
        {
            return false
        }

        let symbol = .program!.types.structOf(info.receiver).symbol
        return .program.simpleName(symbol) == "Children"
    }

    // Returns the regions that an event ends.
    mtd const endedBy(event: *const MemoryEvent)->[..] const u32 => rangeOf(ref .ended, event.firstRegion, event.regionCount)

    // Returns whether a part of a region leads to what an event ends.
    //
    // A closure reads its captures again at each call: what a captured owner has can end between two calls, and what a captured view
    // shows cannot. The capture that the event itself ends does not count.
    // With `isKept`, the object that has the place does not count: it knows its storage after the end.
    private mtd leadsToEnded(event: *const MemoryEvent, start: u32, first, size: u64, isKept = false)->bool
    {
        // What ends every object of a type has no place.
        let goal = event.place.region != NoValue ? .graph.find(event.place.region) : NoValue
        let seen = ref .reached     // Regions, twice their number, with one more when a closure leads there
        seen.clear()
        .reachedSeen.start(2 * .graph.regions.count)
        discard .reachedSeen.add(2 * start)
        seen.add(2 * start)
        var at = 0_u64
        while at < seen.count
        {
            let region   = seen[at] / 2
            let isInside = seen[at] % 2 != 0
            let isOwn    = event.closure != NoValue and
                           event.capture != AnyOffset and
                           region == .graph.find(event.closure) and
                           .isCapture(event.place.first, event.closureAt)
            let isPlace = not isOwn and
                          region == goal and
                          (at != 0 or meets(first, size, event.place.first, event.place.size))
            let isOther = goal != NoValue and .canBeSame(region, goal)
            if isKept and (region == goal or isOther) and not .endedSeen.contains(region)
            {
                at += 1
                continue
            }

            if not isInside and (isPlace or isOther or .endedSeen.contains(region))
            {
                return true
            }

            var word = .graph.regions[region].firstWord
            while word != NoValue
            {
                let item   = .graph.words[word]
                let next   = .graph.find(item.target)
                let holder = .closureOf(region, item.offset)
                let isIts  = event.closure != NoValue and
                             event.capture != AnyOffset and
                             region == .graph.find(event.closure) and
                             item.offset != AnyOffset and
                             event.closureAt != AnyOffset and
                             item.offset >= event.closureAt + event.capture + 8 and
                             item.offset < event.closureAt + event.capture + 8 + event.captureSize
                if item.use != .None and
                   not isIts and
                   (at != 0 or meets(item.offset, item.size, first, size))
                {
                    let isCaptured = isInside or holder != NoValue
                    if isCaptured and item.use != .Owned and .endedSeen.contains(next)
                    {
                        return true
                    }

                    let way = 2 * next + (isCaptured ? 1_u32 : 0)
                    if .reachedSeen.add(way)
                    {
                        seen.add(way)
                    }
                }

                word = item.next
            }

            at += 1
        }

        return false
    }

    // Returns whether two regions can stand for one object: two calls gave them from one place, as two elements of a list.
    private mtd canBeSame(left, right: u32)->bool
    {
        let first  = ref .graph.regions[left]
        let second = ref .graph.regions[right]
        if left == right or
           first.flags != .Zero or
           second.flags != .Zero or
           not first.isLoose and
           not second.isLoose or
           first.type != second.type
        {
            return false
        }

        var at = first.firstLink
        while at != NoValue
        {
            let link = .graph.links[at]
            at            = link.next
            .graph.steps += 1
            var other = second.firstLink
            while link.kind == .Inside and other != NoValue
            {
                let part = .graph.links[other]
                if part.kind == .Inside and .graph.find(part.region) == .graph.find(link.region)
                {
                    return true
                }

                other = part.next
            }
        }

        return false
    }

    // Refuses to put a value in an object that can be inside this value: nobody would release them.
    private mtd judgeCircles()
    {
        for i in .circles.count
        {
            let circle = .circles[i]
            if circle.type == Native.Invalid or .isTrusted[circle.at]
            {
                continue
            }

            .climb(circle.target.region, circle.target.first, circle.target.size, [])
            for ref root in .climbed where root.shown != NoValue and not (root.flags & .Local)
            {
                let type = .graph.regions[root.shown].type
                if type != Native.Invalid and
                   .types.ownsInside(circle.type, type) and
                   not .signatures!.structs.hasUp(unwrap .program, type)
                {
                    .report(.StrictErrPossibleCircle, circle.at, {"type", String.from(.program!.typeName(type))})
                    break
                }
            }
        }
    }

    // Compares the generic values that can end with the clauses `drops`.
    private mtd judgeDrops()
    {
        let info      = unwrap .info
        let program   = unwrap .program
        let signature = .signatures!.of(.index)
        for number in [info.bindings, instanceAround(program, info)] where number != 0
        {
            let instance = ref program.instances[number - 1]
            let generic  = ref program.generics[instance.generic]
            for i in generic.paramCount
            {
                let type  = program.genericArgs[instance.firstArg + i].type
                let known = program.lifetimes.tryFind(program.types.plainOf(type))
                if type == Native.Invalid or known == null or not (known.value & .Drop)
                {
                    continue
                }

                var isSaid: bool
                for ref clause in signature.clauses where clause.kind == .Drops
                {
                    isSaid = isSaid or .types.holds(program.clausePlaces[clause.firstPlace].type, type)
                }

                for drop in .drops where not isSaid and drop.type != Native.Invalid
                {
                    if not .types.holds(drop.type, type)
                    {
                        continue
                    }

                    if signature.isInferred
                    {
                        .addFound(StrictFact{kind: .Drops, place: {root: .Class, type: type}})
                    }
                    else
                    {
                        let name = program.names.get(program.genericParams[generic.firstParam + i].name)
                        .report(.StrictErrMissingClause, drop.at, {"value", String.from("this end of a value")}, {"what", Format.toString("drops %", name)})
                    }

                    break
                }
            }
        }
    }

    private mtd const isInferred()->bool => .signatures!.of(.index).isInferred

    // Returns whether a root only tells that something ends in all that it leads to.
    private mtd isVague(root: *const MemoryRoot)->bool
    {
        let types   = ref .program!.types
        let isParam = root.flags & .Param and root.index < .info!.paramCount
        return (root.shown != NoValue ? root.length == WholeSize : root.size == WholeSize) or
               isParam and
               types.kindOf(types.plainOf(.program.params[.info!.firstParam + root.index].type)) == .Interface
    }

    // Names what an event ends by the type that has it, when the way to it is only known by an object further up: the result of a
    // function that leads to it.
    private mtd nameEnded(event: *const MemoryEvent, root: *const MemoryRoot, place: *StrictPlace)
    {
        if event.place.region == NoValue
        {
            return
        }

        // What a type of another module has inside has no type here: the place that owns it does. It also names what is no field.
        var region = .graph.find(event.place.region)
        var first  = event.place.first
        var size   = event.place.size
        for _ in 8
        {
            let shown = ref .graph.regions[region]
            if shown.type != Native.Invalid and (shown.isVaried or not .fieldText(shown.type, first, size).isEmpty())
            {
                break
            }

            var holder = NoValue
            var at     = shown.firstLink
            while at != NoValue
            {
                let link = .graph.links[at]
                at = link.next
                if link.kind != .Inside or holder != NoValue
                {
                    return
                }

                holder = .graph.find(link.region)
                first  = link.first
                size   = link.size
            }

            if holder == NoValue
            {
                return
            }

            region = holder
        }

        let shown = ref .graph.regions[region]
        if shown.isVaried or shown.type == Native.Invalid or first == AnyOffset or size == WholeSize
        {
            return
        }

        let isParam = root.shown == NoValue and root.flags & .Param and root.index < .info!.paramCount
        if isParam and .program!.types.plainOf(.paramPlace[root.index].type) == .program.types.plainOf(shown.type)
        {
            place.count = 1
            place.type  = .typeAt(shown.type, first, size)
        }
        else
        {
            deref place = StrictPlace{root: .Class, type: shown.type, count: 1}
        }

        place.steps[0] = {first, size}
    }

    // Adds something that a function without clause does, once.
    private mtd addFound(fact: StrictFact)
    {
        // Something of no known type, behind what a call through an address received: it would end all that the program has.
        if fact.kind == .Ends and fact.place.isDeep and .program!.checksClauses
        {
            return
        }

        if not .isFound(ref fact)
        {
            .facts.add(fact)
        }
    }

    // Returns whether something that a function without clause does is already there.
    private mtd const isFound(fact: *const StrictFact)->bool
    {
        for ref known in .facts where known.kind == fact.kind and
                                      known.isView == fact.isView and
                                      known.isMade == fact.isMade and
                                      known.isNew == fact.isNew and
                                      known.isBehind == fact.isBehind and
                                      known.isFar == fact.isFar and
                                      isSameOrigin(ref known.origin, ref fact.origin) and
                                      samePlace(ref known.place, ref fact.place) and
                                      samePlace(ref known.source, ref fact.source)
        {
            return true
        }

        return false
    }

    // Returns whether a place is a part of the objects of a list that a parameter owns, and in nothing else.
    private mtd isInList(root: *const MemoryRoot)->bool
    {
        if root.hops != 1 or
           not (root.flags & .Param) or
           root.index >= .info!.paramCount or
           root.size == WholeSize or
           root.first == AnyOffset or
           root.length == WholeSize or
           root.from == AnyOffset or
           not .types.wordAt(.paramPlace[root.index].type, root.first).isList
        {
            return false
        }

        let owner = .graph.find(root.region)
        var isFound: bool
        var link  = .graph.regions[.graph.find(root.shown)].firstLink
        while link != NoValue
        {
            let list = .graph.find(.graph.links[link].region)
            link = .graph.links[link].next
            var next = .graph.regions[list].firstLink
            while next != NoValue
            {
                let part = ref .graph.links[next]
                next = part.next
                if .graph.find(part.region) == owner and meets(part.first, part.size, root.first, root.size)
                {
                    if .program!.types.kindOf(.program.types.plainOf(.graph.regions[list].type)) != .Pointer
                    {
                        return false
                    }

                    isFound = true
                }
            }
        }

        return isFound
    }

    // Returns a place of the function as its callers see it.
    private mtd factOf(root: *const MemoryRoot, isEnd: bool)->StrictPlace
    {
        var result: StrictPlace
        if isEnd and root.shown != NoValue and .graph.regions[root.shown].type != Native.Invalid
        {
            // What is behind a view can be reached from elsewhere.
            if root.hops == 0 and
               (root.flags & .Param or root.flags == .Global and root.index != 0) and
               root.size != WholeSize and
               root.first != AnyOffset
            {
                // An element that is not known can be any part of the object.
                let isKnown = root.from != AnyOffset
                result.root     = root.flags == .Global ? .Global : .Param
                result.index    = root.index
                result.count    = 2
                result.steps[0] = {root.first, root.size}
                result.steps[1] = {isKnown ? root.from : 0_u64, isKnown ? root.length : WholeSize}
                result.type     = isKnown and root.length != WholeSize ? .typeAt(.graph.regions[root.shown].type, root.from, root.length) : .graph.regions[root.shown].type
                return result
            }

            if .isInList(root)
            {
                result.root     = .Param
                result.index    = root.index
                result.count    = 3
                result.steps[0] = {root.first, root.size}
                result.steps[1] = {AnyOffset, 8}
                result.steps[2] = {root.from, root.length}
                result.type     = .typeAt(.graph.regions[root.shown].type, root.from, root.length)
                return result
            }

            result.root = .Class
            result.type = .graph.regions[root.shown].type
            if root.length != WholeSize and root.from != AnyOffset
            {
                result.count    = 1
                result.steps[0] = {root.from, root.length}
            }

            return result
        }

        // The object of an interface has no type here: the caller knows which one it is.
        if isEnd and root.shown != NoValue and root.size != WholeSize and root.first != AnyOffset
        {
            result.root     = root.flags == .Global ? .Global : .Param
            result.index    = root.index
            result.isDeep   = root.hops != 0 or root.from == AnyOffset
            result.count    = result.isDeep ? 1_u32 : 2
            result.steps[0] = {root.first, root.size}
            result.steps[1] = {root.from, root.length}
            return result
        }

        result.root  = root.flags == .Global ? .Global : .Param
        result.index = root.index
        if root.size != WholeSize and root.first != AnyOffset
        {
            result.count    = 1
            result.steps[0] = {root.first, root.size}
        }

        let type = .graph.regions[root.region].type
        result.type = result.count != 0 ? .typeAt(type, root.first, root.size) : type
        return result
    }

    // ------------------------------------------------------------------------------------------------
    // Texts

    private mtd classText(place: *const StrictPlace)->String
    {
        var text = String.from(.program!.typeName(place.type))
        if place.count != 0
        {
            text += .fieldText(place.type, place.steps[0].first, place.steps[0].size)
        }

        return text
    }

    // Writes the fields that lead to a part of a type, down to the first one that hides the rest.
    //
    // The name of what another module releases stands for what this has inside. `step` receives the place that the name means.
    private mtd fieldText(type: TypeId, first, size: u64, step: maybe *StrictStep = null)->String
    {
        let types = ref .program!.types
        var text: String
        var item  = types.plainOf(type)
        var rest  = first
        while first != AnyOffset and size != WholeSize
        {
            let kind = types.kindOf(item)
            if kind != .Struct and kind != .Record or not text.isEmpty() and (types.sizeOf(item) == size and rest == 0 or .isOtherOwner(item))
            {
                if step
                {
                    deref step = {first - rest, types.sizeOf(item)}
                }

                break
            }

            let layout = types.structOf(item)
            var next   = Native.Invalid
            for i in layout.firstField until layout.firstField + layout.fieldCount
            {
                let field = ref types.fields[i]
                if field.offset <= rest and
                   rest + size <= field.offset + types.sizeOf(field.type) and
                   (text.isEmpty() or not field.isPrivate) and
                   field.name != 0
                {
                    text += "."
                    text += .program.names.get(field.name)
                    rest -= field.offset
                    next = types.plainOf(field.type)
                    break
                }
            }

            if next == Native.Invalid
            {
                break
            }

            item = next
        }

        return text
    }

    // Returns whether no clause can say what is kept.
    private mtd isTooFar(store: *const MemoryStore, root: *const MemoryRoot)->bool
    {
        if root.shown == NoValue or root.index >= .info!.paramCount
        {
            return false
        }

        let what  = mixed(cast(u64, .graph.find(store.source)) << 32 | root.index, cast(u64, store.base) << 32 | store.type)
        let key   = mixed(mixed(what, store.first), mixed(store.size, store.named))
        let known = .farStores.find(key)
        if known != Swag.U64.Max
        {
            return known != 0
        }

        let result = .keptText(store, root).isEmpty()
        .farStores.set(key, cast(u64, result))
        return result
    }

    // Writes what a clause has to name for the callers to know what is kept: the address that leads to it from its parameter. The text is empty
    // when no clause can say it.
    private mtd keptText(store: *const MemoryStore, root: *const MemoryRoot)->String
    {
        let whole = StrictPlace{root: .Param, index: root.index}
        if root.index >= .info!.paramCount
        {
            return .placeText(root)
        }

        const MaxNamed = 256
        let param = ref .program!.params[.info.firstParam + root.index]
        if root.shown == NoValue
        {
            let place = .factOf(root, false)
            return .isWhatItNames(store, ref place, false) ? .placeText(root) : String.from(param.isMe ? "me" : .program.names.get(param.name))
        }

        var ways: Array!{KeptWay}
        .visits.start(.graph.regions.count)
        discard .visits.add(.graph.find(.paramPlace[root.index].region))
        ways.add({.graph.find(.paramPlace[root.index].region), String.from(param.isMe ? "" : .program.names.get(param.name)), whole})
        var k = 0_u64
        while k < ways.count
        {
            if ways[k].isSeen or ways[k].isLast
            {
                k += 1
                continue
            }

            let region = ways[k].region
            let type   = .graph.regions[region].type
            var at     = .graph.regions[region].firstWord
            while at != NoValue and ways.count < MaxNamed
            {
                let word   = .graph.words[at]
                var place  = ways[k].place
                let target = .graph.find(word.target)
                at = word.next
                var text = ways[k].text
                if not ways[k].isClosed
                {
                    var step  = StrictStep{word.offset, word.size}
                    let field = type != Native.Invalid ? .fieldText(type, word.offset, word.size, ref step) : String{}
                    if field.isEmpty()
                    {
                        continue
                    }

                    text += field
                    if place.count == place.steps.count
                    {
                        continue
                    }

                    place.type  = .typeAt(type, step.first, step.size)
                    place.steps[place.count] = step
                    place.count += 1
                }

                if word.use != .None
                {
                    let isSeen = not .visits.add(target)
                    // What a list owns has no name of its own: the list stands for it.
                    ways.add({target, #move text, place, ways[k].isClosed or word.use == .Owned, isSeen, ways[k].isClosed and word.use != .Owned})
                }
            }

            k += 1
        }

        // What a call gave is a part of something that has a name.
        var above: Array!{u32}
        .visits.start(.graph.regions.count)
        discard .visits.add(.graph.find(store.source))
        above.add(.graph.find(store.source))
        k = 0
        while k < above.count and k < MaxNamed
        {
            for ref way in ways where way.region == above[k] and .isWhatItNames(store, ref way.place, true)
            {
                return way.text.isEmpty() ? String.from("me") : way.text
            }

            var at = .graph.regions[above[k]].firstLink
            k += 1
            while at != NoValue
            {
                let link = .graph.links[at]
                let next = .graph.find(link.region)
                at = link.next
                if link.kind == .Inside and .visits.add(next)
                {
                    above.add(next)
                }
            }
        }

        return {}
    }

    // Returns whether a type of another module releases what its values have.
    private mtd isOtherOwner(type: TypeId)->bool
    {
        let program = unwrap .program
        if program.types.kindOf(type) != .Struct
        {
            return false
        }

        let symbol = program.types.structOf(type).symbol
        return symbol != 0 and
               moduleOf(program, program.symbols[symbol].unit) != moduleOf(program, .info!.unit) and
               .types.hasRelease(type)
    }

    private mtd placeText(root: *const MemoryRoot)->String
    {
        let info = unwrap .info
        if root.shown != NoValue and .graph.regions[root.shown].type != Native.Invalid
        {
            let type = .graph.regions[root.shown].type
            var text = String.from("any ")
            text += .program!.typeName(type)
            text += .fieldText(type, root.from, root.length)
            return text
        }

        if root.flags == .Global
        {
            return String.from(root.index != 0 ? .program!.simpleName(root.index) : "tls")
        }

        if root.index >= info.paramCount
        {
            return String.from("what the closure captured")
        }

        let param = ref .program!.params[info.firstParam + root.index]
        let field = .fieldText(.paramPlace[root.index].type, root.first, root.size)
        if param.isMe and not field.isEmpty()
        {
            return field
        }

        var text = String.from(param.isMe ? "me" : .program.names.get(param.name))
        text += field
        return text
    }

    // Names what an event is for the message about it.
    mtd const eventName(event: *const MemoryEvent)->string
    {
        if event.callee != NoValue
        {
            let symbol = .program!.functions[event.callee].symbol
            if symbol != 0
            {
                return .program.simpleName(symbol)
            }
        }

        return event.name != 0 ? .program!.names.get(event.name) : "this"
    }
}

// Names a region by the fields that lead to it from a parameter.
private struct KeptWay
{
    region:   u32
    text:     String
    place:    StrictPlace
    isClosed: bool     // A list owns it, and the name is the one of the list
    isSeen:   bool     // Another name leads there too
    isLast:   bool     // An item of a list shows it: nothing further has a name
}

// Returns whether a place contains another one, whose steps are at least as many.
func startsPlace(place, inner: *const StrictPlace)->bool
{
    for i in place.count
    {
        let step  = ref place.steps[i]
        let other = ref inner.steps[i]
        if step.first == AnyOffset or other.first == AnyOffset ? step.first != other.first : other.first < step.first or other.first + other.size > step.first + step.size
        {
            return false
        }
    }

    return true
}

func samePlace(left, right: *const StrictPlace)->bool
{
    if left.root != right.root or
       left.index != right.index or
       left.type != right.type or
       left.count != right.count or
       left.isDeep != right.isDeep or
       left.bytes != right.bytes
    {
        return false
    }

    for i in left.count where left.steps[i].first != right.steps[i].first or left.steps[i].size != right.steps[i].size
    {
        return false
    }

    return true
}

// Returns whether a type is a number of one byte, as which any number can be read.
func isByte(type: TypeId)->bool => type == Native.U8 or type == Native.S8
