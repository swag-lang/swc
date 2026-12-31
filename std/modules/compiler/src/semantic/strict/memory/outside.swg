#global #[Swag.StrictSafety]
#global internal
#global namespace Semantic

using Core

// Tells who can reach a region beside the function.
const OnlyLocal = 0_u8
const OfParam   = 1_u8     // It belongs to what a parameter shows, and the caller keeps the parameters apart
const OfOthers  = 2_u8     // Something else can show it too

// Holds who can reach an object that the function made and stored elsewhere.
struct MadeOut
{
    level: u8
    at:    u32     // The first instruction that stores it
}

impl MemoryChecker
{
    // Finds who can reach each region: what belongs to it, or shows it, says so.
    //
    // A way is a region, and whether something on the way to it only shows what comes before. The search starts from the regions that
    // others reach, and goes back to what leads to them, so that each way is read once.
    private mtd readOutside()
    {
        let count = .graph.regions.count
        reset(ref .outside, count, OnlyLocal)
        reset(ref .stamps, 2 * count, 0_u32)
        .stamp = 1
        .queue.clear()
        .readLeading()
        .readHolders()
        const Levels = [OfOthers, OfParam]
        for level in Levels
        {
            for i in count where .graph.ups[i] == i
            {
                let region = cast(u32, i)
                if .outsideOf(region, false) == level
                {
                    .addWay(2 * region)
                }

                if .outsideOf(region, true) == level
                {
                    .addWay(2 * region + 1)
                }
            }

            while not .queue.isEmpty()
            {
                let way     = .queue.popBack()
                let region  = way / 2
                let isShown = way % 2 != 0
                if not isShown
                {
                    .outside[region] = level
                }

                for i in .leadingStart[region] until .leadingStart[region + 1]
                {
                    let back = .leading[i]
                    if back % 2 == 0
                    {
                        .addWay(back + (isShown ? 1_u32 : 0))
                    }
                    else if isShown and (not .isHolder(region) or not .isCaptured(back / 2))
                    {
                        .addWay(back)
                        .addWay(back - 1)
                    }
                }
            }
        }
    }

    // Finds the variables whose address the function writes where others can read, for the time that it stays there.
    private mtd readLentOut()
    {
        .lentOut.clear()
        for ref store in .stores where store.source != NoValue and store.target.region != NoValue
        {
            let source = .graph.find(store.source)
            if .graph.regions[source].flags == .Local and
               .outside[source] == OnlyLocal and
               .outside[.graph.find(store.target.region)] != OnlyLocal and
               not Slice.contains(.lentOut.toSlice(), source)
            {
                .lentOut.add(source)
            }
        }
    }

    // Finds the objects that the function made and stored where others can reach them: who finds the place finds the object, and what this one has.
    private mtd readMadeOut()
    {
        .madeOut.clear()
        var isChanged = true
        while isChanged and not .graph.isOver()
        {
            isChanged = false
            for ref link in .storedLinks
            {
                let made  = .graph.find(link.region)
                let place = .graph.find(link.next)
                let level = .madeOut.isEmpty() ? .outside[place] : Math.max(.outside[place], .madeOut[place].level)
                .graph.steps += 1
                if level > .outside[made] and (.madeOut.isEmpty() or level > .madeOut[made].level)
                {
                    .spreadMade(made, level, .firstStoreOf(made))
                    isChanged = true
                }
            }
        }

        if .madeOut.isEmpty()
        {
            return
        }

        .readLoops()
        .sharing.clear()
        for ref inst, i in .code!.code where isCall(inst.op)
        {
            if .canShare(cast(u32, i), inst)
            {
                .sharing.add(cast(u32, i))
            }
        }
    }

    // Returns whether a call can run code of the module that finds an object and writes its address somewhere.
    private mtd canShare(at: u32, inst: *const IrInst)->bool
    {
        let callee = .callees[at]
        if callee == NoValue or .isEnd[at]
        {
            return .runsModule(at, inst)
        }

        let info = ref .program!.functions[callee]
        let kind = info.kind
        let isIn = kind != .Host and kind != .Foreign and .program.units[info.unit].isOfModule()
        return isIn and not (.signatures!.of(callee).never & .Writes) or .runsModule(at, inst)
    }

    // Returns the first instruction that stores an object, other than in a variable that only the function has.
    private mtd firstStoreOf(made: u32)->u32
    {
        var result = NoValue
        for ref store in .stores where store.source != NoValue and store.at < result and .graph.find(store.source) == made
        {
            let place = store.target.region != NoValue ? .graph.find(store.target.region) : NoValue
            let isOwn = place != NoValue and
                        .graph.regions[place].flags == .Local and
                        .outside[place] == OnlyLocal and
                        not Slice.contains(.lentOut.toSlice(), place)
            if not isOwn
            {
                result = store.at
            }
        }

        return result != NoValue ? result : 0
    }

    // Gives a level to an object, and to all that leads to it.
    private mtd spreadMade(made: u32, level: u8, at: u32)
    {
        if .madeOut.isEmpty()
        {
            reset(ref .madeOut, .graph.regions.count, MadeOut{OnlyLocal, NoValue})
        }

        .stamp += 1
        .queue.clear()
        .addWay(2 * made)
        while not .queue.isEmpty()
        {
            let way     = .queue.popBack()
            let region  = way / 2
            let isShown = way % 2 != 0
            .graph.steps += 1
            if not isShown
            {
                let known = ref .madeOut[region]
                known.level = Math.max(known.level, level)
                known.at    = Math.min(known.at, at)
            }

            for i in .leadingStart[region] until .leadingStart[region + 1]
            {
                let back = .leading[i]
                if back % 2 == 0
                {
                    .addWay(back + (isShown ? 1_u32 : 0))
                }
                else if isShown
                {
                    .addWay(back)
                    .addWay(back - 1)
                }
            }
        }
    }

    // Returns whether an instruction can run after another one, which is no part of it.
    private mtd const canFollow(first, at: u32)->bool => first < at or first < .codeSearch.loops[at]

    // A prior store into reachable storage may publish an object indirectly, through a copied view or a callee.
    private mtd hasEarlierPublication(at: u32)->bool
    {
        for ref store in .stores where store.at == at or .canFollow(store.at, at)
        {
            .graph.steps += 1
            if store.target.region == NoValue
            {
                return true
            }

            let target = .graph.find(store.target.region)
            if .outside[target] != OnlyLocal or .madeOut[target].level != OnlyLocal or .graph.regions[target].isLost
            {
                return true
            }
        }

        return false
    }

    // Returns whether the region is local until an instruction that cannot run before this call.
    private mtd const isPublishedAfter(region, at: u32)->bool
    {
        if .madeOut.isEmpty() or .outside[region] != OnlyLocal or .graph.regions[region].isLost
        {
            return false
        }

        let published = .madeOut[region]
        return published.level != OnlyLocal and published.at > at and not .canFollow(published.at, at)
    }

    // Returns who can reach a region when a call of the module runs, an object that the function stored before included.
    private mtd reachAtCall(region, at: u32)->u8
    {
        let known = .outside[region]
        return .madeOut.isEmpty() or
               .madeOut[region].level <= known or
               not .canFollow(.madeOut[region].at, at) ? known : .madeOut[region].level
    }

    // Returns who can reach a region when something ends in the function: an object that this one stored is only elsewhere once a call of the module
    // could find it.
    private mtd reachAt(region: u32, event: *const MemoryEvent)->u8
    {
        let known = .outside[region]
        if .madeOut.isEmpty() or .madeOut[region].level <= known
        {
            return known
        }

        for call in .sharing where .canFollow(.madeOut[region].at, call)
        {
            if .canFollow(call, event.at) or call == event.at and event.param != NoValue
            {
                return .madeOut[region].level
            }
        }

        return known
    }

    // Finds the closures that belong to the function: itself, and those that it received. What they captured is apart from the rest, since
    // who made them, or gave them, shows it.
    private mtd readHolders()
    {
        .holders.clear()
        if .captures != NoValue
        {
            .holders.add(.graph.find(.captures))
        }

        for ref place, i in .paramPlace where place.region != NoValue and .isClosureParam(cast(u32, i))
        {
            let region = .graph.find(place.region)
            if not .graph.isOne(region)
            {
                continue
            }

            .holders.add(region)
            for word in .graph.wordsOf(region) where .graph.words[word].use != .None
            {
                .captured.add(.graph.words[word].target)
            }
        }
    }

    private mtd const isHolder(region: u32)->bool => Slice.contains(.holders.toSlice(), region)

    // Lists the regions that lead to each one, twice their number, with one more when they are only shown there.
    private mtd readLeading()
    {
        .hasLeading = true
        .storedLinks.clear()
        let count = .graph.regions.count
        reset(ref .leadingStart, count + 1, 0_u32)
        for ref region, i in .graph.regions where .graph.ups[i] == i
        {
            for at in .graph.linksFrom(region.firstLink)
            {
                var link = .graph.links[at]
                .leadingStart[.graph.find(link.region) + 1] += 1
                if link.kind == .Inside and
                   link.from == StoredPart and
                   .graph.regions[.graph.find(link.region)].flags == .Zero
                {
                    link.next = cast(u32, i)
                    .storedLinks.add(link)
                }
            }
        }

        for i in count
        {
            .leadingStart[i + 1] += .leadingStart[i]
        }

        let next = ref .nextOf
        next.opSet(.leadingStart.toSlice())
        .leading.resize(.leadingStart[count])
        for ref region, i in .graph.regions where .graph.ups[i] == i
        {
            for at in .graph.linksFrom(region.firstLink)
            {
                let link = deref ref .graph.links[at]
                let goal = .graph.find(link.region)
                .leading[next[goal]] = 2 * cast(u32, i) + (link.kind == .Shown ? 1_u32 : 0)
                next[goal] += 1
            }
        }
    }

    private mtd addWay(way: u32)
    {
        if .stamps[way] != .stamp
        {
            .stamps[way] = .stamp
            .queue.add(way)
        }
    }

    // Returns who can reach the variables and the parameters that a region stands for.
    private mtd outsideOf(region: u32, isShown: bool)->u8
    {
        let item   = ref .graph.regions[region]
        var result = outsideBy(item.flags, isShown)
        for other in chainOf(ref .graph.aliases, item.firstAlias)
        {
            result = Math.max(result, outsideBy(.graph.aliases[other].flags, isShown))
        }

        return .isCaptured(region) ? Math.max(result, isShown ? OfOthers : OfParam) : result
    }

    // Returns whether a capture of this closure shows a region. The caller keeps the captures apart, as the parameters.
    private mtd isCaptured(region: u32)->bool
    {
        for shown in .captured where .graph.find(shown) == region
        {
            return true
        }

        return false
    }
}

private func outsideBy(flags: RegionFlags, isShown: bool)->u8
{
    if flags == .Zero or flags == .Local or flags == .Fixed or flags == .Result
    {
        return OnlyLocal
    }

    return flags == .Global or isShown ? OfOthers : flags & .Given ? OnlyLocal : OfParam
}
